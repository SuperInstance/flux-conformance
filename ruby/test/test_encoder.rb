# frozen_string_literal: true

require_relative 'test_helper'

# The encoder is the arbiter's own: widths come from the pinned table's format
# classes, operand layouts from the pinned operand strings, branch targets from the
# documented interpreter semantics. These tests pin the bytes a reviewer can check
# by hand against the ruling.
class TestEncoder < Minitest::Test
  def setup
    @enc = FluxConformance.encoder('system_b')
    @a = FluxConformance.encoder('system_a')
  end

  def hex(bytes)
    bytes.bytes.map { |b| format('%02X', b) }.join(' ')
  end

  def test_canonical_single_op_encodings
    assert_equal '00', hex(@enc.encode([%w[HALT]]))
    assert_equal '01', hex(@enc.encode([%w[NOP]]))
    assert_equal '08 03', hex(@enc.encode([%w[INC R3]]))
    assert_equal '18 01 03', hex(@enc.encode([%w[MOVI R1 3]]))
    assert_equal '20 03 01 02', hex(@enc.encode([%w[ADD R3 R1 R2]]))
    assert_equal '40 03 10 00', hex(@enc.encode([%w[MOVI16 R3 4096]]))
  end

  def test_imm16_is_big_endian_and_signed
    assert_equal '40 04 75 30', hex(@enc.encode([%w[MOVI16 R4 30000]]))
    assert_equal '40 05 F0 00', hex(@enc.encode([%w[MOVI16 R5 -4096]]))
    assert_equal '18 02 FC', hex(@enc.encode([%w[MOVI R2 -4]]))
  end

  def test_system_a_movi_is_little_endian
    # Legacy MOVI is 0x2B with an i16 LITTLE-endian immediate - the mirror image of
    # canonical MOVI16, and the reason the two modes cannot share bytes.
    assert_equal '2B 01 2C 01', hex(@a.encode([%w[MOVI R1 300]]))
    assert_equal '80', hex(@a.encode([%w[HALT]]))
    assert_equal '00', hex(@a.encode([%w[NOP]]))
  end

  def test_loop_target_is_a_backward_distance
    # MOVI R1,5 (0-2) / MOVI R2,0 (3-5) / [loop] ADD R2,R2,R1 (6-9) / LOOP R1,@loop (10-13)
    bytes = @enc.encode([%w[MOVI R1 5], %w[MOVI R2 0], [:LABEL, 'loop'], %w[ADD R2 R2 R1], %w[LOOP R1 @loop]])
    assert_equal '18 01 05 18 02 00 20 02 02 01 46 01 00 08', hex(bytes)
  end

  def test_call_target_is_absolute_from_base_register
    # CALL R15,@sub with gp[15]=0 means imm16 is the absolute target (17 here).
    bytes = @enc.encode([%w[MOVI R15 0], %w[MOVI R1 20], %w[MOVI R2 22], %w[CALL R15 @sub],
                         %w[MOVI R4 1], %w[HALT], [:LABEL, 'sub'], %w[ADD R3 R1 R2], %w[RET]])
    assert_equal '18 0F 00 18 01 14 18 02 16 45 0F 00 11 18 04 01 00 20 03 01 02 02', hex(bytes)
  end

  def test_refuses_unknown_mnemonic
    err = assert_raises(FluxConformance::EncodeError) { @enc.encode([%w[DOES_NOT_EXIST R1]]) }
    assert_match(/no mnemonic DOES_NOT_EXIST/, err.message)
  end

  def test_refuses_out_of_range_immediates
    assert_raises(FluxConformance::EncodeError) { @enc.encode([%w[MOVI R1 200]]) }
    assert_raises(FluxConformance::EncodeError) { @enc.encode([%w[MOVI16 R1 40000]]) }
  end

  def test_refuses_operand_count_mismatch
    assert_raises(FluxConformance::EncodeError) { @enc.encode([%w[ADD R1 R2]]) }
  end

  def test_refuses_undefined_label
    err = assert_raises(FluxConformance::EncodeError) { @enc.encode([%w[JMP R1 @nowhere]]) }
    assert_match(/undefined label/, err.message)
  end

  def test_system_a_refuses_ops_outside_the_verified_subset
    err = assert_raises(FluxConformance::EncodeError) { @a.encode([%w[DMA_CPY R1 R2 0]]) }
    assert_match(/interpreter-verified subset/, err.message)
  end

  def test_register_bank_ranges
    assert_equal '36 06 05 00', hex(@enc.encode([%w[FTOI R6 F5]]))
    assert_raises(FluxConformance::EncodeError) { @enc.encode([%w[ADD R16 R1 R2]]) }
    assert_raises(FluxConformance::EncodeError) { @enc.encode([%w[FADD F32 F0 F1]]) }
  end
end
