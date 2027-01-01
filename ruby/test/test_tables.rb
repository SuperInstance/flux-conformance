# frozen_string_literal: true

require_relative 'test_helper'

# The tables tier: bijections, collisions, gaps, the ruling's KAT slots, Format G
# range ownership, and the diffs that make the dialect mess concrete.
class TestTables < Minitest::Test
  def test_canonical_table_covers_0x00_to_0xFF_exactly_once
    codes = canonical.entries.map(&:code)
    assert_equal (0..255).to_a, codes.sort.uniq
    assert_empty canonical.code_collisions
    assert_empty canonical.mnemonic_collisions
    assert canonical.bijective?
    assert_empty canonical.gaps
  end

  def test_ruling_kat_slots
    assert_equal 'HALT', canonical.entry_for(0x00).mnemonic
    assert_equal 'NOP', canonical.entry_for(0x01).mnemonic
    assert_equal 'MOVI', canonical.entry_for(0x18).mnemonic
    assert_equal 'ADD', canonical.entry_for(0x20).mnemonic
    assert_equal 'MOVI16', canonical.entry_for(0x40).mnemonic
    assert_equal 'DMA_CPY', canonical.entry_for(0xD0).mnemonic
  end

  def test_format_g_block_is_table_defined
    (0xD0..0xDF).each do |code|
      e = canonical.entry_for(code)
      refute_nil e, format('0x%02X must be table-defined per the ruling', code)
      assert_equal 'G', e.format
    end
    assert_equal 'RESERVED_DF', canonical.entry_for(0xDF).mnemonic
    assert canonical.entry_for(0xDF).reserved?
  end

  def test_canonical_format_classes_are_self_consistent
    assert_empty canonical.format_class_issues
    assert canonical.operand_strings_exposed?
  end

  def test_legacy_system_a_table
    a = FluxConformance.tables['system_a']
    assert_equal 'NOP', a.entry_for(0x00).mnemonic
    assert_equal 'MOV', a.entry_for(0x01).mnemonic
    assert_equal 'MOVI', a.entry_for(0x2B).mnemonic
    assert_equal 'HALT', a.entry_for(0x80).mnemonic
    assert_equal 131, a.entry_count
    assert_empty (0xD0..0xDF).select { |c| a.entry_for(c) }, 'System A defines nothing in 0xD0-0xDF'
    assert a.provenance, 'the pinned table records where it came from'
    assert_equal 'flux.bytecode.opcodes.Op', a.provenance['symbol']
  end

  def test_v3_table_is_the_third_dialect
    v3 = FluxConformance.tables['v3_legacy']
    assert_equal 'NOP', v3.entry_for(0x00).mnemonic
    assert_equal 'IAdd', v3.entry_for(0x01).mnemonic
    assert_equal 'MOVI', v3.entry_for(0x31).mnemonic
    assert_equal 36, v3.entry_count
    refute v3.canonical?
  end

  def test_fourth_dialect_capture_deviations
    s = sifrt_capture
    diff = s.diff(canonical)
    assert_equal 103, diff[:shared]
    assert_equal 103, diff[:renamed].length, 'every slot the fourth dialect shares with canonical is renamed'
    assert_equal 153, diff[:only_other].length
    assert_empty diff[:only_self], 'the fourth dialect claims no slot outside 0x00-0xFF'
    assert_equal 'Halt', s.entry_for(0x00).mnemonic
    assert_equal 'IMov', s.entry_for(0x20).mnemonic
    assert_equal 'FMov', s.entry_for(0x40).mnemonic
    assert_empty (0xD0..0xDF).select { |c| s.entry_for(c) }, 'it defines nothing in the Format G block'
  end

  def test_flux_asm_010_capture_deviations
    v = flux_asm_010_capture
    diff = v.diff(canonical)
    assert_equal 36, diff[:shared]
    assert_equal 36, diff[:renamed].length
    assert_equal 220, diff[:only_other].length
    assert_equal 'NOP', v.entry_for(0x00).mnemonic
    assert_equal 'IAdd', v.entry_for(0x01).mnemonic
  end

  def test_published_flux_asm_020_capture_equals_canonical_names
    c = capture('targets/flux_asm_0_2_0_system_b.json')
    assert c.equal_table?(canonical), 'flux-asm 0.2.0 must carry the canonical table byte-for-byte'
  end

  def test_gap_accounting_for_sparse_tables
    v3 = FluxConformance.tables['v3_legacy']
    top = v3.entries.map(&:code).max
    assert_equal top - v3.entry_count + 1, v3.gap_count(top),
                 'gap accounting must equal (address space) - (claimed slots)'
    assert_equal v3.gaps.sum { |a, b| b - a + 1 }, v3.gap_count(top)
    assert_operator v3.gap_count(top), :>, 0, 'a 36-entry table must have gaps'
    assert_equal 0, canonical.gap_count(255)
  end

  def test_format_class_diff_against_non_canonical_dialects
    s = sifrt_capture
    refute s.declares_format_classes?, 'the fourth dialect publishes no format metadata at all'
    v3 = flux_asm_010_capture
    assert v3.declares_format_classes?, 'v3 publishes its own (non-canonical) format classes'
    diff = v3.format_class_diff(canonical)
    refute_empty diff
    assert diff.all? { |d| %w[A B C D E F G].include?(d[:other]) }
  end
end
