# Changelog

All notable changes to `flux-conformance`. This project follows a plain
newest-first log; version numbers are SemVer.

## 0.1.2

### Fixed

- **The `flux-asm-0.1.0` adapter called APIs that version does not have**, and the
  resulting `ArgumentError` / `NoMethodError` were recorded as if they were the
  target's own behaviour. A verdict must never be about the adapter, so the adapter
  now branches on `Flux::ISA_PROFILES` (0.2.0 takes `isa:`, the published 0.1.0 takes
  no arguments) and reads only the state fields a version actually exposes.

  With the adapter fixed, the evidence for flux-asm 0.1.0 changed and got **worse for
  the target**, which is the point of shipping the correction:

  - `refusal`: was `ArgumentError` noise; is now **16 of 16 unimplemented Format G
    slots (`0xD0-0xDF`) execute without any error** - silent acceptance, the exact
    failure mode the ruling forbids.
  - `fixtures`: was FAIL with an adapter error; is now **PASS** - its own VM computes
    `gp[0] = 10` for the harm bytes, witnessing the dialect split.
  - `decode`: now runs, and reports **40 of 40** canonical instructions decoding to a
    different opcode (`00` HALT -> NOP, `01` NOP -> IAdd, ...).

  Receipts regenerated at 0.1.2; verdict for the target is unchanged (`FAIL`) but its
  evidence is now about the target. 0.1.0 and 0.1.1 are not yanked.

## 0.1.1

### Fixed

- `flux-conformance verdicts --verify` reported `DIFFERS` for **every deviating
  target even when the verdict and the deviation counts were identical**: committed
  receipts are JSON (string keys) while a live `Report` returns symbol keys, so the
  comparison never matched. `Verdicts.normalize_deviations` normalizes both sides and
  a regression test pins it. 0.1.0 is not yanked; this is a fix-forward.

  Scope of the 0.1.0 defect: `verdicts --verify` only. The verdicts themselves,
  `check`, the tiers, the committed receipts and the test suite were unaffected -
  0.1.0's matrix reproduces byte-for-byte under 0.1.1.

## 0.1.0

First release. The FLUX ISA dialect mess now has a neutral third implementation that
can say which artifact conforms and which does not, with byte-level evidence.

### Added

- **Pinned tables as data.** `data/tables/system_b.json` (canonical, 256 entries),
  `data/tables/system_a.json` (legacy, 131 entries), `data/tables/v3_legacy.json`
  (the non-canonical dialect flux-asm 0.1.0 published, 36 entries). Every data file
  is sha256-pinned in `data/manifest.json` and re-hashed at the start of every run.
- **The arbiter's own encoder, decoder and VM.** Opcode bytes are resolved by
  mnemonic from the pinned tables; there is not one opcode literal in the VM. Format
  classes (A=1 B=2 C=2 D=3 E=4 F=4 G=5 bytes), big-endian imm16 for canonical
  Formats F/G, and little-endian for the legacy subset are all derived from the data.
- **16 probe programs** (12 canonical System B, 4 legacy System A) with committed
  goldens: `data/goldens/*_probes.json`. Expectations were cross-validated against
  the flux-runtime Python oracle at BUILD time and are recomputed by the arbiter's own
  VM at check time; `data/receipts/golden_cross_validation.json` records that the two
  agree (12/12 and 4/4).
- **Seven check tiers:** `data-integrity`, `arbiter-self`, `tables`, `formats`,
  `decode`, `behavior`, `refusal`, `fixtures`. Tiers that cannot run on this box are
  reported as `not_run` with the reason - never as a pass.
- **Committed verdict receipts** for the four known implementations
  (`data/receipts/verdicts.json`), including the flagship witnessed negative on
  superinstance-flux-runtime 1.0.0 and the harm fixture for flux-asm 0.1.0's bytes.
- **CLI:** `check [--target NAME | --all] [--tier T] [--json]`, `targets`, `verdicts
  [--verify]`, `tables`, `decode`, `selftest`, `version`. `--all` isolates each target
  in its own process, because two versions of one gem cannot both be active.
- **Regeneration path:** `scripts/regenerate_all.sh`, `scripts/determinism_check.sh`
  (two-run byte-stability plus agreement with the committed artifact), the three table
  dump scripts, `scripts/capture_targets.rb`, `scripts/make_goldens.py`,
  `scripts/make_fixture.rb`, `scripts/make_verdicts.rb`.
- **Test suite:** 70 tests / 572 assertions, zero runtime dependencies,
  `required_ruby_version >= 3.0`.

### Rulings encoded

- Canonical = **System B** per flux-runtime `docs/RECONCILIATION.md` (PR #28,
  COMPLETE): HALT `0x00`, NOP `0x01`, MOVI `0x18`, ADD `0x20`, MOVI16 `0x40`,
  DMA_CPY `0xD0`.
- `0xD0-0xDF` is Format G extended memory / MMIO / GPU: table-defined,
  interpreter-unimplemented. Executing one must REFUSE and the refusal must NAME the
  table entry. Silent acceptance is a conformance failure.
- System A is preserved legacy numbering, not a dialect bug: a target that DECLARES
  it is graded on fidelity to it, and its divergence from canonical is recorded as
  by design (still enumerated).
