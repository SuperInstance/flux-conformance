# frozen_string_literal: true

require_relative 'test_helper'

# The four known implementations, their committed verdicts, and the flagship
# witnessed negative: superinstance-flux-runtime 1.0.0's dialect deviations,
# enumerated with byte-level detail.
#
# These tests run with nothing but Ruby installed - they assert against the
# committed captures and receipts, which is the whole point of shipping them as data.
class TestTargetsAndVerdicts < Minitest::Test
  FOUR = %w[
    flux-runtime
    flux-runtime-system-a
    flux-asm-0.2.0
    flux-asm-0.1.0
    superinstance-flux-runtime-1.0.0
  ].freeze

  def verdicts
    @verdicts ||= JSON.parse(File.read(File.join(DATA_DIR, 'receipts', 'verdicts.json')))
  end

  def target_row(name)
    verdicts['targets'].find { |t| t['name'] == name } || flunk("no committed verdict for #{name}")
  end

  def test_registry_covers_every_known_implementation
    assert_equal (FOUR + ['arbiter-self']).sort, FluxConformance::Targets::REGISTRY.keys.sort
  end

  def test_committed_verdict_matrix
    assert_equal 'PASS', target_row('arbiter-self')['verdict']
    assert_includes %w[PASS PASS-PARTIAL], target_row('flux-runtime')['verdict']
    assert_includes %w[PASS PASS-PARTIAL], target_row('flux-runtime-system-a')['verdict']
    assert_includes %w[PASS PASS-PARTIAL], target_row('flux-asm-0.2.0')['verdict']
    assert_equal 'FAIL', target_row('flux-asm-0.1.0')['verdict']
    assert_equal 'FAIL', target_row('superinstance-flux-runtime-1.0.0')['verdict']
  end

  def test_oracle_cross_validation_is_labelled_as_such
    row = target_row('flux-runtime')
    assert_match(/cross-validation/i, row['targets_note'] || row['summary'] + (row['notes'] || ''))
  end

  def test_committed_receipts_record_what_was_actually_available
    verdicts['targets'].each do |t|
      refute_nil t['verdict']
      assert t['counts']['pass'].positive?, "#{t['name']} recorded no passing assertions"
      assert_kind_of Hash, t['tiers']
      t['not_run'].each { |n| refute_nil n['reason'], "#{t['name']}: not_run without a reason" }
    end
  end

  # ── the flagship witnessed negative ───────────────────────────────────────────

  def test_fourth_dialect_deviation_counts
    row = target_row('superinstance-flux-runtime-1.0.0')
    assert_equal 103, row['canonical_deviations']['renamed']
    assert_equal 153, row['canonical_deviations']['missing']
    assert_equal 0, row['canonical_deviations']['extra']
    assert_equal 103, row['table_entries']
  end

  def test_fourth_dialect_slot_by_slot_evidence
    s = sifrt_capture
    canonical_pairs = {
      0x00 => %w[HALT Halt],
      0x01 => %w[NOP Nop],
      0x02 => %w[RET Ret],
      0x20 => %w[ADD IMov],
      0x21 => %w[SUB IAdd],
      0x2B => %w[MAX IMax],
      0x31 => %w[FSUB INot],
      0x40 => %w[MOVI16 FMov],
      0x80 => %w[SENSE ASend]
    }
    canonical_pairs.each do |code, (canon, theirs)|
      assert_equal canon, canonical.entry_for(code).mnemonic, "canonical 0x#{format('%02X', code)}"
      assert_equal theirs, s.entry_for(code).mnemonic, "fourth dialect 0x#{format('%02X', code)}"
    end
    # Slots the canonical table needs and this one does not define at all.
    { 0x18 => 'MOVI', 0x38 => 'LOAD', 0x39 => 'STORE' }.each do |code, canon|
      assert_nil s.entry_for(code), format('0x%02X must be absent from the fourth dialect', code)
      assert_equal canon, canonical.entry_for(code).mnemonic
    end
    # And slots both define, where the names have nothing to do with each other.
    assert_equal 'FMod', s.entry_for(0x45).mnemonic
    assert_equal 'CALL', canonical.entry_for(0x45).mnemonic
    assert_equal 'FNeg', s.entry_for(0x46).mnemonic
    assert_equal 'LOOP', canonical.entry_for(0x46).mnemonic
  end

  def test_fourth_dialect_owns_no_format_g_slots
    s = sifrt_capture
    assert_empty (0xD0..0xDF).select { |c| s.entry_for(c) }
    row = target_row('superinstance-flux-runtime-1.0.0')
    names = row['failures'].map { |f| f['name'] }
    assert_includes names, '0xD0-0xDF Format G ownership'
    assert_includes names, 'canonical System B relation'
    assert_includes names, 'canonical KAT slots'
    assert(names.any? { |n| n.start_with?('probe ') }, 'behaviour probes must be recorded as failing')
    assert_includes names, 'refusal names the table entry'
  end

  def test_fourth_dialect_silently_executes_nothing_but_refuses_unnamed
    # It refuses (UnknownOpcodeError) but names only the byte, never a table entry,
    # because its table defines nothing there. That distinction is recorded.
    row = target_row('superinstance-flux-runtime-1.0.0')
    refusal = row['failures'].find { |f| f['name'] == 'refusal names the table entry' }
    assert_match(/Unknown opcode: 0xD0/, refusal['detail'])
  end

  def test_v3_dialect_harm_evidence_is_committed
    doc = JSON.parse(File.read(File.join(DATA_DIR, 'fixtures', 'v3_harm.json')))
    assert_equal '31 00 05 00 01 00 00 00 51 00 00 00', doc['bytes_hex']
    assert_equal %w[FSUB NOP HALT], doc['decoding']['canonical_system_b']
    assert_equal %w[MOVI IAdd RET], doc['decoding']['v3_legacy']
    assert_equal true, doc['expectations']['system_b']['halted']
    assert_nil doc['expectations']['system_b']['error'], 'no error raised: the harm is that it is silent'
    assert_equal 10, doc['expectations']['v3_legacy']['gp']['0']
    assert_equal 3, doc['arbiter_observation']['system_b']['cycles']
    assert_equal 6, doc['arbiter_observation']['system_b']['pc']
    refute_nil doc['oracle_observation'], 'the oracle was consulted at build time'
    assert_equal 0, doc['oracle_observation']['gp'][0]
  end

  def test_flux_asm_010_is_still_the_third_dialect
    row = target_row('flux-asm-0.1.0')
    assert_equal 36, row['canonical_deviations']['renamed']
    assert_equal 220, row['canonical_deviations']['missing']
    v = flux_asm_010_capture
    assert_equal 'NOP', v.entry_for(0x00).mnemonic
    assert_equal 'IAdd', v.entry_for(0x01).mnemonic
    assert_equal 'MOVI', v.entry_for(0x31).mnemonic
  end

  def test_flux_asm_020_capture_is_canonical
    row = target_row('flux-asm-0.2.0')
    assert_nil row['canonical_deviations'], 'no canonical deviations recorded'
    assert_equal 256, row['table_entries']
    assert capture('targets/flux_asm_0_2_0_system_b.json').equal_table?(canonical)
  end

  def test_captured_table_targets_work_without_the_gem_installed
    t = FluxConformance::Targets::CapturedTable.build(
      name: 'superinstance-flux-runtime-1.0.0',
      capture: 'targets/superinstance_flux_runtime_1_0_0.json',
      summary: 'capture', dialect: 'fourth dialect', profile: 'system_b', version: '1.0.0'
    )
    refute t.live?
    assert_equal 103, t.table.entry_count
    assert_nil t.vm
    rep = FluxConformance::Report.run(target: 'arbiter-self')
    assert_equal 'PASS', rep.verdict
  end

  def test_verify_normalizes_deviation_key_types
    # 0.1.0 compared symbol-keyed live counts against string-keyed JSON and reported
    # DIFFERS for every deviating target. Pin the normalization so it cannot regress.
    live = { renamed: 103, missing: 153, extra: 0 }
    committed = { 'renamed' => 103, 'missing' => 153, 'extra' => 0 }
    assert_equal committed, FluxConformance::Verdicts.normalize_deviations(live)
    assert_equal committed, FluxConformance::Verdicts.normalize_deviations(committed)
    assert_nil FluxConformance::Verdicts.normalize_deviations(nil)
  end

  def test_committed_receipt_matches_this_gem_version
    assert_equal FluxConformance::VERSION, verdicts['gem_version'],
                 'committed receipts are regenerated with every release'
  end

  def test_live_arbiter_report_is_deterministic_in_shape
    a = FluxConformance::Report.run(target: 'arbiter-self').to_h(include_results: false)
    b = FluxConformance::Report.run(target: 'arbiter-self').to_h(include_results: false)
    assert_equal a, b, 'two runs of the same target must agree exactly'
  end
end
