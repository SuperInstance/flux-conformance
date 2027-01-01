#!/usr/bin/env python3
"""Build-time goldens: run the arbiter's own canonical bytes on the Python oracle.

This is the ONLY place Python is used, and it runs at build time (or on demand via
`rake goldens`), never at check time. The flow:

  1. ruby scripts/emit_probe_bytes.rb      - arbiter encodes every probe program
                                             from its pinned tables (its own encoder)
  2. this script                           - the flux-runtime Interpreter executes
                                             exactly those bytes, in the matching ISA
                                             mode, and its final state is recorded
  3. ruby scripts/emit_arbiter_states.rb   - the arbiter VM runs the same bytes
  4. agreement is asserted HERE and committed inside the goldens file

If step 2 and step 3 disagree, this script fails and NO goldens are written: the
arbiter does not get to ship a table it cannot itself execute.

Usage:
    python3 scripts/make_goldens.py $FLUXRT        # FLUXRT = flux-runtime checkout
"""
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FLUXRT = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT.parent / "flux-runtime").resolve()
TOL = 1e-9


def run(cmd, env=None):
    p = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, env=env)
    if p.returncode != 0:
        sys.exit(f"FAILED ({p.returncode}): {' '.join(cmd)}\n{p.stderr[-1500:]}")
    return p.stdout


def oracle_state(hex_bytes: str, isa: str) -> dict:
    """Run bytes on flux-runtime's Interpreter and dump its final state."""
    import importlib
    sys.path.insert(0, str(FLUXRT / "src"))
    from flux.vm.interpreter import Interpreter  # noqa: E402

    data = bytes.fromhex(hex_bytes.replace(" ", ""))
    vm = Interpreter(data, isa=isa)
    err = None
    try:
        cycles = vm.execute()
    except Exception as exc:  # noqa: BLE001 - the refusal IS a result
        err = f"{type(exc).__name__}: {exc}"
        cycles = vm.cycle_count
    return {
        "gp": [int(x) for x in vm.regs._gp],
        "fp": [float(x) for x in vm.regs._fp],
        "flags": {
            "zero": bool(vm._flag_zero),
            "sign": bool(vm._flag_sign),
            "carry": bool(vm._flag_carry),
            "overflow": bool(vm._flag_overflow),
        },
        "halted": bool(vm.halted),
        "pc": int(vm.pc),
        "sp": int(vm.regs.sp),
        "cycles": cycles,
        "error": err,
    }


def compare(a: dict, b: dict, assert_sp: bool) -> list[str]:
    issues = []
    for i, want in enumerate(a["gp"]):
        if b["gp"][i] != want:
            issues.append(f"gp[{i}] oracle={want} arbiter={b['gp'][i]}")
    for i, want in enumerate(a["fp"]):
        if abs(b["fp"][i] - want) > TOL:
            issues.append(f"fp[{i}] oracle={want} arbiter={b['fp'][i]}")
    for k, want in a["flags"].items():
        if b["flags"].get(k) != want:
            issues.append(f"flag {k} oracle={want} arbiter={b['flags'].get(k)}")
    if b["halted"] != a["halted"]:
        issues.append(f"halted oracle={a['halted']} arbiter={b['halted']}")
    if b["error"] != a["error"]:
        issues.append(f"error oracle={a['error']} arbiter={b['error']}")
    if assert_sp and b["sp"] != a["sp"]:
        issues.append(f"sp oracle={a['sp']} arbiter={b['sp']}")
    return issues


def git(*args):
    p = subprocess.run(["git", "-C", str(FLUXRT), *args], capture_output=True, text=True)
    return p.stdout.strip()


def main() -> None:
    probe_bytes = json.loads(run(["ruby", "-Ilib", "scripts/emit_probe_bytes.rb"]))
    tmp = ROOT / "tmp" / "probe_bytes.json"
    tmp.parent.mkdir(parents=True, exist_ok=True)
    tmp.write_text(json.dumps(probe_bytes, indent=2, sort_keys=True))
    arbiter = json.loads(run(["ruby", "-Ilib", "scripts/emit_arbiter_states.rb", str(tmp)]))

    isa_of = {"system_b": "unified", "system_a": "system_a"}
    written = []
    for profile, probes in sorted(probe_bytes["profiles"].items()):
        recs = []
        arb = {r["id"]: r["state"] for r in arbiter["profiles"][profile]}
        for p in probes:
            oracle = oracle_state(p["bytes_hex"], isa_of[profile])
            issues = compare(oracle, arb[p["id"]], assert_sp=bool(p["assert_sp"]))
            if issues:
                sys.exit(
                    f"SELF_DISAGREEMENT in probe {p['id']} ({profile}): "
                    + "; ".join(issues[:6])
                    + "\nGoldens NOT written. The arbiter must reproduce the oracle's "
                      "result on its own bytes before anything can be shipped."
                )
            recs.append({
                "id": p["id"],
                "title": p["title"],
                "intent": p["intent"],
                "assert_sp": bool(p["assert_sp"]),
                "bytes_hex": p["bytes_hex"],
                "bytes_len": p["bytes_len"],
                # The committed expectation both implementations agreed on.
                "expectation": oracle,
                "oracle": oracle,
                "arbiter": arb[p["id"]],
            })
        out = {
            "profile": profile,
            "isa_selector": isa_of[profile],
            "kind": "build-time conformance goldens",
            "provenance": {
                "bytes_encoder": "FluxConformance::Encoder over data/tables (the arbiter's own)",
                "expectation_source": "flux-runtime Interpreter, cross-validated against the arbiter VM",
                "oracle_repo": git("config", "--get", "remote.origin.url"),
                "oracle_commit": git("rev-parse", "HEAD"),
                "oracle_file": "src/flux/vm/interpreter.py",
                "arbiter_gem_version": arbiter["gem_version"],
                "note": (
                    "Python ran at BUILD time only, to cross-validate these expectations. "
                    "flux-conformance check never invokes Python: it recomputes "
                    "expectations from its pinned tables and compares them with this file."
                ),
            },
            "probe_count": len(recs),
            "agreement": "oracle and arbiter VM agree on every probe (enforced by scripts/make_goldens.py)",
            "probes": recs,
        }
        path = ROOT / "data" / "goldens" / f"{profile}_probes.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(out, indent=2, sort_keys=True, ensure_ascii=True) + "\n")
        written.append((str(path), len(recs)))

    for path, n in written:
        print(f"wrote {path} ({n} probes)")


if __name__ == "__main__":
    main()
