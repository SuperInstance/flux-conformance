# flux-conformance

**The neutral Ruby arbiter for FLUX ISA dialect conformance.**

Four implementations of "the FLUX ISA" are published, and they do not agree with each
other. This gem pins the canonical tables as data and checks any implementation against
them with its own encoder, its own decoder and its own VM - a third opinion in a
language that is neither of the runtimes under dispute.

```bash
gem install flux-conformance
flux-conformance check --target superinstance-flux-runtime-1.0.0
```

No runtime dependencies. No Python at check time. Ruby >= 3.0.

---

## Why an arbiter, and why Ruby

The FLUX ecosystem shipped four mutually incompatible opcode numberings:

| Implementation | What it calls `0x00` | What it calls `0x20` | Entries | Status |
|---|---|---|---|---|
| flux-runtime `Interpreter(isa="unified")` | **HALT** | **ADD** | 256 | CANONICAL (System B) |
| flux-runtime `Interpreter(isa="system_a")` | NOP | PUSH | 131 | legacy, preserved |
| flux-asm 0.1.0 ("v3") | NOP | ICmp | 36 | third dialect, published |
| superinstance-flux-runtime 1.0.0 | Halt | IMov | 103 | fourth dialect, published |

Canonical is System B: flux-runtime `docs/RECONCILIATION.md` (PR #28, COMPLETE) records
"System B (unified) is now the default; System A preserved", and
`build_unified_isa()` is the executable ground truth (HALT `0x00`, NOP `0x01`,
MOVI `0x18`, ADD `0x20`, MOVI16 `0x40`, DMA_CPY `0xD0`).

An arbiter has to be a **neutral third implementation**. If it were written in Python it
would be the oracle grading itself; if it were written in Rust it would share a
toolchain with part of the fleet. Ruby is the language an auditor reaches for when they
do not want to install a build system: one `gem install`, tables readable in a diff,
`minitest` output a reviewer can skim.

It also has to *assert*, not restate. So this gem never derives an expectation by asking
the implementation it is judging:

- probe bytes come from **this gem's encoder**, over **this gem's pinned tables**;
- expectations come from **this gem's VM**, and are cross-checked against goldens the
  Python oracle recorded **at build time** (`scripts/make_goldens.py` refuses to write
  goldens if the two disagree);
- the arbiter checks **itself first** (`arbiter-self` tier). If it disagrees with its
  own committed goldens the run reports `SELF_DISAGREEMENT` and hands out no verdicts.

Python runs at build time only. `flux-conformance check` shells out to nothing.

---

## Verdict matrix (committed receipts)

`data/receipts/verdicts.json` ships the results of the build-box run; print them with
`flux-conformance verdicts`:

| Target | Verdict | Deviations vs canonical System B | Why |
|---|---|---|---|
| `arbiter-self` | **PASS** | none | this gem's own tables/VM reproduce every committed golden |
| `flux-runtime` | **PASS-PARTIAL** | none | the oracle agrees with the arbiter on all 12 probes; `decode` is `not_run` (no disassembler adapter). Cross-validation, not proof |
| `flux-runtime-system-a` | **PASS-PARTIAL** | 131 slots differ *by design* | graded on fidelity to the preserved legacy table; `decode`/`formats` `not_run` |
| `flux-asm-0.2.0` | **PASS-PARTIAL** | none | canonical profile, table byte-identical to the pin, 12/12 probes, refusal names the entry; `formats` size map `not_run` (not published) |
| `flux-asm-0.1.0` | **FAIL** | 36 renamed, 220 missing | the published third dialect; harm fixture attached |
| `superinstance-flux-runtime-1.0.0` | **FAIL** | 103 renamed, 153 missing | the fourth dialect - see below |

`PASS-PARTIAL` means: nothing failed, but some tiers could not run on this box. It is
never silently upgraded to `PASS`.

### The flagship witnessed negative

`superinstance-flux-runtime` 1.0.0 (published 2026-05-04) is not System B, not System A
and not flux-asm's v3. Byte-level evidence, from `data/targets/superinstance_flux_runtime_1_0_0.json`:

| Slot | Canonical System B | 1.0.0 |
|---|---|---|
| `0x00` | HALT | `Halt` (same intent, different spelling) |
| `0x02` | RET | `Ret` |
| `0x20` | **ADD** | **`IMov`** |
| `0x21` | SUB | `IAdd` |
| `0x2B` | MAX | `IMax` |
| `0x31` | FSUB | `INot` |
| `0x40` | **MOVI16** | **`FMov`** |
| `0x45` | CALL | `FMod` |
| `0x46` | LOOP | `FNeg` |
| `0x80` | SENSE | `ASend` |
| `0x18` | MOVI | *(absent)* |
| `0x38`/`0x39` | LOAD / STORE | *(absent)* |
| `0xD0-0xDF` | DMA_CPY .. RESERVED_DF | *(absent - none of the 16 Format G slots)* |

- **103 of 103** slots it does define are renamed relative to canonical; **153**
  canonical slots are absent.
- **37 of 37** canonical single-instruction streams decode to a different name on its
  disassembler.
- **12 of 12** canonical probe programs misexecute on its VM (`sb_branch_loop` raises
  `UnknownOpcodeError: Unknown opcode: 0x18` - it does not even own MOVI's byte).
- It **does** refuse `0xD0-0xDF`, but names only the byte (`Unknown opcode: 0xD0`),
  never a table entry, because its table defines nothing there. The ruling requires a
  named refusal; recorded as a failure with that distinction spelled out.
- Its repo gemspec says `1.0.1`; only `1.0.0` is published, so the repo and the
  artifact disagree about which table is current.

### The harm fixture (flux-asm 0.1.0)

`data/fixtures/v3_harm.json` carries the twelve bytes flux-asm 0.1.0 emitted for
`MOVI R0,5 / IAdd R0,R0,R0 / RET`:

```
31 00 05 00 01 00 00 00 51 00 00 00
```

- On **its own** VM: `gp[0] = 10`. The program did what its author intended.
- On a **canonical** VM: `0x31` is FSUB, then `0x01` NOP, then `0x00` HALT. Three
  cycles, `pc = 6`, every register zero (except R11, the stack-pointer alias at its
  65536 base), **and no error raised**.

That is the failure mode this gem exists to make visible: not a crash, a confident
wrong answer. The arbiter re-witnesses it on its own VM and against the oracle at build
time; `flux-conformance check --tier fixtures` re-witnesses it on any target with a VM.

---

## What the CLI does

```bash
flux-conformance check                     # arbiter-self by default
flux-conformance check --all               # every target, each in its own process
flux-conformance check --target flux-asm-0.2.0 --tier behavior --json
flux-conformance targets                   # what is reachable here, table-only vs live
flux-conformance verdicts                  # committed receipts
flux-conformance verdicts --verify         # recompute what this box can, diff the verdicts
flux-conformance tables --code 0xD0        # DMA_CPY  format G  operands rd, rs1, imm16
flux-conformance decode "18 01 03 20 03 01 02 00" --profile system_b
flux-conformance selftest                  # arbiter vs its own committed goldens
```

Exit status: `0` nothing failed, `1` a conformance assertion failed (or the arbiter
disagrees with itself), `2` usage error.

Tiers, in order:

| Tier | What it asserts |
|---|---|
| `data-integrity` | every committed data file still hashes to its manifest pin; nothing unpinned |
| `arbiter-self` | this gem's encoder reproduces the committed probe bytes and this gem's VM reproduces the committed goldens |
| `tables` | name/byte bijection, collisions, gaps, declared-profile fidelity, canonical relation, KAT slots, `0xD0-0xDF` ownership |
| `formats` | canonical format classes are self-consistent (widths vs operand strings), target's format classes agree where it publishes any |
| `decode` | the target's disassembler names canonical bytes with the canonical mnemonic |
| `behavior` | canonical probe bytes run on the target VM: gp/fp parity, flags, halt, "no error where the golden expects none", SP where the target declares that contract |
| `refusal` | `0xD0-0xDF` must refuse, and the refusal must name the table entry |
| `fixtures` | the committed harm fixture, re-witnessed |

## Library API

```ruby
require 'flux_conformance'

FluxConformance.check(target: 'flux-asm-0.2.0')          # => Report
report.verdict                                           # => "PASS-PARTIAL"
report.failures.map(&:detail)

FluxConformance.canonical_table.entry_for(0xD0).mnemonic  # => "DMA_CPY"
FluxConformance.encoder.encode([['MOVI', 'R1', 3], ['HALT']])  # => "\x18\x01\x03\x00"
FluxConformance::Manifest.instance.verify!                # raises on any pin mismatch
FluxConformance::Verdicts.matrix_text                     # committed matrix
```

## Adding a target

1. Write an adapter in `lib/flux_conformance/targets/` and register it:
   `Targets.register('my-impl-1.2.3', MyImpl)`. `build(opts)` returns a
   `Targets::Target` with whatever capabilities the implementation exposes:
   `table` (a `Table`, live or captured), `vm` (callable: bytes -> state hash with
   `gp`/`fp`/`flags`/`halted`/`sp`/`error`), `disassembler` (callable: bytes ->
   `{mnemonic:}`), `assembler` (optional). Declare `profile` and `declared_profile`
   honestly - `declared_profile` decides which pinned table fidelity is graded against,
   and `sp_contract` decides whether stack-pointer parity is asserted.
2. Capture its table: add a spec to `scripts/capture_targets.rb`, run it, and commit the
   JSON under `data/targets/` so the table tiers work on machines without the artifact.
3. Add it to `CLI::ALL_TARGETS`, then `ruby scripts/make_verdicts.rb` and
   `ruby scripts/make_manifest.rb`.
4. Missing capabilities become `not_run` with your reason. Do not fake one.

## What a verdict does and does not mean

**A `PASS` means:** this implementation's opcode table matches the pinned canonical
table on names and bytes, its published format classes agree, its disassembler names
our canonical bytes correctly, it executes 12 canonical probe programs to the exact
register/flag/halt state the arbiter and the oracle independently agreed on, and it
refuses the unimplemented Format G block by name.

**A `PASS` does not mean "conforms to the FLUX ISA".** The uncovered surface, honestly:

- **Probe coverage is the interpreter-verified subset**: 42 of ~200 defined System B
  opscodes are executed by the arbiter's VM, and 9 of 131 System A entries have verified
  layouts. Everything else is compared as table data and, where it is table-defined but
  unimplemented upstream, refusal-checked - not executed.
- **Untested blocks:** A2A (`0x50-0x5F`), confidence variants (`0x60-0x6F`), viewpoint
  ops (`0x70-0x7F`), biology/sensor (`0x80-0x8F`), extended math/crypto
  (`0x90-0x9F`), string/collection (`0xA0-0xAF`), vector/SIMD (`0xB0-0xBF`), tensor
  (`0xC0-0xCF`), long jumps (`0xE0-0xEF`), extended system/debug (`0xF0-0xFF`). The
  arbiter asserts they are *named* correctly and *refused* if unimplemented; it does not
  assert their semantics.
- **No integer-width conformance.** Both the oracle and this VM use unbounded
  integers, so wrap-around at 32 bits is untested. A hardware-accurate target that wraps
  would be flagged as a deviation on some probes and missed on others.
- **No float edge cases.** Probe values are chosen to be exactly representable; NaN,
  infinities, denormals and rounding modes are untested.
- **No memory-model conformance** beyond a 64 KiB stack region with little-endian i32
  slots: no regions, allocators, protection or cache semantics.
- **No cycle/timing conformance.** Cycle counts are recorded as diagnostics (and
  asserted only inside the harm fixture, where 3 cycles is the evidence).
- **No target-native assembly round-trip.** Targets have incompatible source syntaxes,
  so the `decode` tier checks naming on arbiter-encoded bytes rather than asking each
  target to assemble our programs. Assemblers are reachable through the adapter API for
  future tiers.
- **No multi-instruction stream fuzzing.** Linear decode of long streams is exposed via
  `flux-conformance decode`, but not asserted as a tier.
- **Verdicts are pinned to commits.** The tables come from flux-runtime
  `01a2963e35c4...` and flux-asm `93e6c8b...`. Upstream drift is a finding to review
  (`rake regenerate` then `scripts/determinism_check.sh`), not something this gem
  silently absorbs.
- **The arbiter is itself an implementation.** Agreement with the oracle on 16 probes is
  strong evidence and it is committed, but two implementations agreeing on 16 programs
  is not equivalence over 256 opcodes. That is why `arbiter-self` is a target you can
  run, and why a self-disagreement blocks every other verdict.

## Data provenance

| File | Source | Regenerate with |
|---|---|---|
| `data/tables/system_b.json` | flux-runtime `isa_unified.build_unified_isa()` @ `01a2963e` | `scripts/dump_system_b.py` |
| `data/tables/system_a.json` | flux-runtime `opcodes.Op` @ `01a2963e` | `scripts/dump_system_a.py` |
| `data/tables/v3_legacy.json` | flux-asm `lib/flux-asm/opcodes.rb` @ `93e6c8b` (the 0.1.0 tree) | `scripts/dump_v3_legacy.rb` |
| `data/targets/*.json` | live reads of the installed artifacts | `scripts/capture_targets.rb` |
| `data/goldens/*.json` | arbiter bytes -> Python oracle -> arbiter VM agreement | `scripts/make_goldens.py` |
| `data/fixtures/v3_harm.json` | arbiter VM + oracle + flux-asm's v3 VM | `scripts/make_fixture.rb` |
| `data/receipts/*.json` | live runs, cross-validation | `make_verdicts.rb`, `cross_validate_goldens.rb` |

sha256 pins (same values the flux-asm 0.2.0 lane carries, so the ecosystem regenerates
from one definition of the truth):

```
feb79ef587df7ace38c4d2d754d22168c57b53846f39739ccfeeeff5ca3ed790  data/tables/system_b.json
54c305bf7973588356f318e4ef9a6729fa1aa9270b9a0f0806614e4f20d1de90  data/tables/system_a.json
41327b637f6c81678a5283bf128e38036cd71717fa42a8eeee42142d8032025b  data/tables/v3_legacy.json
```

Reproduce everything, including the two-run byte-stability receipt:

```bash
FLUXRT=/path/to/flux-runtime FLUXASM=/path/to/flux-asm-ruby \
  GEM_PATH=... scripts/regenerate_all.sh
scripts/determinism_check.sh    # PASS: two runs byte-identical AND identical to committed
rake test                       # 70 runs, 572 assertions
```

## Ecosystem

- **flux-runtime** (Python) - the canonical oracle; System B default, System A preserved.
- **flux-asm** (Ruby) - assembler/disassembler/reference VM; 0.2.0 is canonical,
  0.1.0 is the third dialect and is still published (not yanked).
- **superinstance-flux-runtime** (Ruby) - fuller VM with loader and runtime opcode
  registration; its published 1.0.0 table is the fourth dialect.
- **flux-conformance** (this gem, RubyGems) - no VM of its own to ship, no assembler
  to sell: pinned tables, probes, and verdicts.

### Name collision, stated plainly

`SuperInstance/flux-conformance` on GitHub already held a **Python** conformance suite
before this gem existed: T-002, published as the PyPI package `flux-conformance` 0.1.0
(`pytest`-based, Python + C runtime adapters, 161 vectors in `conformance-vectors.json`
and 68 in `conformance-vectors-v3.json`, last pushed 2026-05-13). Two things worth
knowing:

- Its 2.1 vectors agree with the canonical ruling on the load-bearing bytes
  (`00` = HALT, `01 00` = NOP), so it is not a fifth dialect.
- Its "ISA v3" vectors are an **escape-prefix** scheme (`FF 00 00` = EXT_NOP, from
  `flux-spec/ISA-v3.md`) - which is *not* the table flux-asm 0.1.0 shipped under the
  name "FLUX ISA v3.0". That gem borrowed the version label, not the numbering.

This gem is the Ruby arbiter and lives on **RubyGems**; the T-002 suite is Python and
lives on **PyPI**. They do not conflict as artifacts, but they do share a name and a
repository path, so the Ruby work is delivered on a branch with a pull request rather
than overwriting that suite's `main`.

## License

MIT. See [LICENSE](LICENSE).
