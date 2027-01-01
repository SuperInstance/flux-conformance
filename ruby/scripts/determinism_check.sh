#!/usr/bin/env bash
# Determinism receipt: every generator in this gem must be byte-reproducible.
#
# The kill criterion for this gem was "if the tables cannot be pinned to committed
# goldens (dump drifts), kill". So the check is: run each generator twice in a row
# and compare. Two-run stability alone is not enough - a generator could be stable
# at the WRONG bytes - so for generators that write to stdout the output is also
# compared with the committed file, and for generators that write in place the file
# is snapshotted before and compared with the regenerated copy.
#
# Usage: FLUXRT=... FLUXASM=... scripts/determinism_check.sh [FLUXRT] [FLUXASM]
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
FLUXRT="${1:-${FLUXRT:-$ROOT/../flux-runtime}}"
FLUXASM="${2:-${FLUXASM:-$ROOT/../flux-asm}}"
TMP="${TMPDIR:-/tmp}/flux-conformance-determinism.$$"
mkdir -p "$TMP"
fail=0

# stdout generators: run twice, cmp runs, cmp against the committed artifact
check() {
  local label="$1"
  local committed="$2"
  local a="$TMP/$label.a"
  local b="$TMP/$label.b"
  shift 2
  if ! "$@" > "$a" 2>"$TMP/$label.err"; then
    echo "FAIL $label: generator exited $?"; tail -3 "$TMP/$label.err"; fail=1; return
  fi
  if ! "$@" > "$b" 2>/dev/null; then echo "FAIL $label: second run exited $?"; fail=1; return; fi
  if ! cmp -s "$a" "$b"; then
    echo "FAIL $label: two consecutive runs differ"; diff "$a" "$b" | head -6; fail=1; return
  fi
  if [ -n "$committed" ] && ! cmp -s "$a" "$committed"; then
    echo "FAIL $label: regenerated output does not match committed $committed"
    diff "$a" "$committed" | head -6; fail=1; return
  fi
  local sha; sha=$(sha256sum "$a" | cut -d' ' -f1)
  echo "PASS $label: two runs byte-identical$( [ -n "$committed" ] && printf ', identical to committed %s' "$(basename "$committed")" )  sha256=${sha:0:16}..."
}

# in-place generators: snapshot the target file, run twice, compare all three
check_inplace() {
  local label="$1"
  local target="$2"
  local before="$TMP/$label.before"
  local run1="$TMP/$label.run1"
  shift 2
  cp "$target" "$before" || { echo "FAIL $label: no committed $target"; fail=1; return; }
  if ! "$@" >"$TMP/$label.err" 2>&1; then echo "FAIL $label: generator exited $?"; tail -3 "$TMP/$label.err"; fail=1; return; fi
  cp "$target" "$run1"
  if ! "$@" >>"$TMP/$label.err" 2>&1; then echo "FAIL $label: second run exited $?"; fail=1; return; fi
  if ! cmp -s "$run1" "$target"; then echo "FAIL $label: two consecutive runs differ"; diff "$run1" "$target" | head -6; fail=1; return; fi
  if ! cmp -s "$before" "$target"; then
    echo "NOTE $label: regenerated file differs from the committed copy (commit the new one)"
    diff "$before" "$target" | head -6; fail=1; return
  fi
  local sha; sha=$(sha256sum "$target" | cut -d' ' -f1)
  echo "PASS $label: two runs byte-identical, identical to committed $(basename "$target")  sha256=${sha:0:16}..."
}

echo "== flux-conformance determinism receipt"
echo "   FLUXRT=$FLUXRT"
echo "   FLUXASM=$FLUXASM"

if [ -d "$FLUXRT/src/flux" ]; then
  check system_b  data/tables/system_b.json  env PYTHONPATH="$FLUXRT/src" python3 scripts/dump_system_b.py "$FLUXRT"
  check system_a  data/tables/system_a.json  env PYTHONPATH="$FLUXRT/src" python3 scripts/dump_system_a.py "$FLUXRT"
else
  echo "SKIP system_b/system_a: no flux-runtime checkout at $FLUXRT"
fi
if [ -d "$FLUXASM/.git" ]; then
  check v3_legacy data/tables/v3_legacy.json ruby scripts/dump_v3_legacy.rb "$FLUXASM"
else
  echo "SKIP v3_legacy: no flux-asm checkout at $FLUXASM"
fi

check probe_bytes "" ruby -Ilib scripts/emit_probe_bytes.rb
check arbiter_states "" ruby -Ilib scripts/emit_arbiter_states.rb "$TMP/probe_bytes.a"
[ -f data/goldens/system_b_probes.json ] && check_inplace cross_validation data/receipts/golden_cross_validation.json ruby -Ilib scripts/cross_validate_goldens.rb
check_inplace manifest data/manifest.json ruby scripts/make_manifest.rb

rm -rf "$TMP"
if [ "$fail" -eq 0 ]; then
  echo "DETERMINISM: all generators byte-stable and consistent with committed data"
else
  echo "DETERMINISM: FAILED (see above)"
fi
exit $fail
