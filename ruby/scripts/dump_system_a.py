#!/usr/bin/env python3
"""Deterministic dump of FLUX System A (legacy) opcode table.

Reads flux-runtime's own ``Op`` IntEnum — ``src/flux/bytecode/opcodes.py`` —
the table docs/RECONCILIATION.md declares preserved byte-for-byte (System A,
selectable via ``Interpreter(isa=\"system_a\")``). Emits stable JSON: sorted
keys, fixed indent, NO timestamps, so two consecutive runs are
byte-identical.

Usage (from the repo root, FLUXRT=../flux-runtime (a flux-runtime checkout)):
    PYTHONPATH=$FLUXRT/src python3 scripts/dump_system_a.py > data/system_a.json
"""
import json
import subprocess
import sys
from pathlib import Path

FLUXRT = Path(sys.argv[1] if len(sys.argv) > 1 else "../flux-runtime").resolve()
SRC_FILE = "src/flux/bytecode/opcodes.py"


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
        "symbol": "flux.bytecode.opcodes.Op",
    }


def main() -> None:
    sys.path.insert(0, str(FLUXRT / "src"))
    from flux.bytecode.opcodes import Op  # noqa: E402  (path set above)

    prov = provenance()
    ops = []
    for name, member in Op.__members__.items():
        ops.append({
            "code": int(member),
            "mnemonic": name,
        })
    ops.sort(key=lambda o: (o["code"], o["mnemonic"]))
    codes = [o["code"] for o in ops]
    out = {
        "profile": "system_a",
        "canonical": False,
        "status": (
            "legacy — preserved byte-for-byte per flux-runtime "
            "docs/RECONCILIATION.md (PR #28); Interpreter(isa=\"system_a\")"
        ),
        "provenance": prov,
        "entry_count": len(ops),
        "distinct_codes": len(set(codes)),
        "ops": ops,
    }
    json.dump(out, sys.stdout, indent=2, sort_keys=True, ensure_ascii=True)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
