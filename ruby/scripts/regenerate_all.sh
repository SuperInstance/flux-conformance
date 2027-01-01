#!/usr/bin/env bash
# Re-derive every committed data file from its pinned upstream source.
#
# Nothing here is hand-written: tables come from the implementations' own sources,
# goldens come from the arbiter's encoder plus the Python oracle, fixtures come from
# the arbiter VM, verdicts come from live runs. After regenerating, run
# scripts/determinism_check.sh to prove the output is byte-stable, then commit.
#
# Usage: FLUXRT=... FLUXASM=... GEM_PATH=... scripts/regenerate_all.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
FLUXRT="${FLUXRT:-$ROOT/../flux-runtime}"
FLUXASM="${FLUXASM:-$ROOT/../flux-asm}"

echo "[1/6] tables"
PYTHONPATH="$FLUXRT/src" python3 scripts/dump_system_b.py "$FLUXRT" > data/tables/system_b.json
PYTHONPATH="$FLUXRT/src" python3 scripts/dump_system_a.py "$FLUXRT" > data/tables/system_a.json
ruby scripts/dump_v3_legacy.rb "$FLUXASM" > data/tables/v3_legacy.json

echo "[2/6] target captures (needs the target gems on GEM_PATH)"
ruby scripts/capture_targets.rb

echo "[3/6] manifest (so later steps can read pinned data)"
ruby scripts/make_manifest.rb

echo "[4/6] goldens (oracle cross-validation; fails loudly on disagreement)"
python3 scripts/make_goldens.py "$FLUXRT"

echo "[5/6] cross-validation receipt + harm fixture"
ruby -Ilib scripts/cross_validate_goldens.rb
ruby -Ilib scripts/make_fixture.rb "$FLUXRT"

echo "[6/6] manifest + verdicts"
ruby scripts/make_manifest.rb
ruby scripts/make_verdicts.rb
ruby scripts/make_manifest.rb

echo "done - run scripts/determinism_check.sh before committing"
