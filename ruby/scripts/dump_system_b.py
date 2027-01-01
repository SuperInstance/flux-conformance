#!/usr/bin/env python3
"""Deterministic dump of FLUX System B (unified, CANONICAL) opcode table.

Runs flux-runtime's own ``build_unified_isa()`` — the source of truth named
by ``docs/RECONCILIATION.md`` (PR #28, COMPLETE): \"System B (unified) is
now the default; System A preserved.\" Emits stable JSON: sorted keys, fixed
indent, NO timestamps, so two consecutive runs are byte-identical. That
byte-stability is the kill criterion for regenerating flux-asm's Ruby opcode
table from this dump (if it ever fails, the generated table must not ship).

Usage (from the repo root, FLUXRT=../flux-runtime (a flux-runtime checkout)):
    PYTHONPATH=$FLUXRT/src python3 scripts/dump_system_b.py > data/system_b.json
"""
import json
import subprocess
import sys
from pathlib import Path

FLUXRT = Path(sys.argv[1] if len(sys.argv) > 1 else "../flux-runtime").resolve()
SRC_FILE = "src/flux/bytecode/isa_unified.py"


def provenance() -> dict:
    commit = subprocess.run(
        ["git", "rev-parse", "HEAD"], cwd=FLUXRT, capture_output=True, text=True, check=True
    ).stdout.strip()
    blob = subprocess.run(
        ["git", "hash-object", SRC_FILE], cwd=FLUXRT, capture_output=True, text=True, check=True
    ).stdout.strip()
    url = subprocess.run(
        ["git", "config", "--get", "remote.origin.url"], cwd=FLUXRT, capture_output=True, text=True, check=True
    ).stdout.strip()
    return {
        "repo": url,
        "commit": commit,
        "file": SRC_FILE,
        "file_blob_sha1": blob,
        "symbol": "flux.bytecode.isa_unified.build_unified_isa()",
    }


def main() -> None:
    sys.path.insert(0, str(FLUXRT / "src"))
    from flux.bytecode.isa_unified import build_unified_isa  # noqa: E402  (path set above)

    prov = provenance()
    defs = build_unified_isa()
    ops = []
    for d in defs:
        ops.append({
            "code": int(d.opcode),
            "mnemonic": d.mnemonic,
            "format": str(d.format),
            "operands": d.operands,
            "category": d.category,
            "source": d.source,
            "reserved": bool(d.reserved),
            "confidence": bool(getattr(d, "confidence", False)),
            "desc": d.description,
        })
    ops.sort(key=lambda o: o["code"])
    codes = [o["code"] for o in ops]
    assert codes == sorted(set(range(256))), "System B table must cover 0x00-0xFF exactly once"
    out = {
        "profile": "system_b",
        "canonical": True,
        "status": (
            "CANONICAL — flux-runtime docs/RECONCILIATION.md (PR #28, COMPLETE): "
            "'System B (unified) is now the default; System A preserved'. "
            "Interpreter(isa=\"unified\") executes this table."
        ),
        "provenance": prov,
        "formats": {"A": 1, "B": 2, "C": 2, "D": 3, "E": 4, "F": 4, "G": 5},
        "endianness": "imm16/imm32 in Formats F/G are big-endian (corrected 2026-08-21)",
        "entry_count": len(ops),
        "ops": ops,
    }
    json.dump(out, sys.stdout, indent=2, sort_keys=True, ensure_ascii=True)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
