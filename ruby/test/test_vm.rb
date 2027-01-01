# frozen_string_literal: true

require_relative 'test_helper'

# The arbiter's own VM: data-driven (no opcode literals anywhere in it), and the
# refusal behaviour the ruling requires.
class TestVM < Minitest::Test
  def setup
    @vm = FluxConformance::VM.new(canonical)
  end

  def run_bytes(bytes, vm: @vm)
    vm.load(bytes)
    vm.run
    vm
  rescue FluxConformance::VMError => e
    raise unless e.is_a?(FluxConformance::InvalidOpcodeError) ||
                 e.is_a?(FluxConformance::DivisionByZeroError) ||
                 e.is_a?(FluxConformance::MemoryAccessError)

    e
  end

  def enc(program)
    FluxConformance.encoder('system_b').encode(program)
  end

  def test_arithmetic_and_flags
    vm = run_bytes(enc([%w[MOVI R1 3], %w[MOVI R2 4], %w[ADD R3 R1 R2], %w[HALT]]))
    assert_equal 7, vm.state_hash['gp'][3]
    assert_equal 65_536, vm.sp, 'R11 is the stack pointer alias'
    assert vm.halted?
    refute vm.flags['zero']
    refute vm.flags['sign']
  end

  def test_zero_and_sign_flags
    vm = run_bytes(enc([%w[MOVI R1 5], %w[MOVI R2 5], %w[SUB R3 R1 R2], %w[HALT]]))
    assert vm.flags['zero']
    refute vm.flags['sign']
    vm2 = run_bytes(enc([%w[MOVI R1 1], %w[MOVI R2 5], %w[SUB R3 R1 R2], %w[HALT]]))
    assert vm2.flags['sign']
    assert vm2.flags['carry'], 'the oracle models carry as sign for arithmetic results'
    refute vm2.flags['overflow']
  end

  def test_imm16_big_endian_decoding
    # 30000 fits in i16 and encodes big-endian as 75 30; a little-endian decoder
    # would read 0x3075 = 12405 instead. That is the endianness probe.
    vm = run_bytes(enc([%w[MOVI16 R1 30000], %w[HALT]]))
    assert_equal 30_000, vm.state_hash['gp'][1]
    assert_equal '40 01 75 30', enc([%w[MOVI16 R1 30000]]).bytes.map { |b| format('%02X', b) }.join(' ')

    # Above 32767 the encoder refuses (i16 range), so the sign wrap is exercised on
    # hand-built bytes: 0x9C40 big-endian is -25536 signed.
    vm2 = FluxConformance::VM.new(canonical)
    vm2.load([0x40, 0x01, 0x9C, 0x40, 0x00].pack('C*'))
    vm2.run
    assert_equal(-25_536, vm2.state_hash['gp'][1], 'imm16 is signed and big-endian')

    vm3 = run_bytes(enc([%w[MOVI16 R1 4096], %w[HALT]]))
    assert_equal 4096, vm3.state_hash['gp'][1]
  end

  def test_division_truncates_toward_zero_and_div_by_zero_refuses
    vm = run_bytes(enc([%w[MOVI R1 7], %w[MOVI R2 -2], %w[DIV R3 R1 R2], %w[HALT]]))
    assert_equal(-3, vm.state_hash['gp'][3], 'int(7/-2) truncates toward zero')
    err = run_bytes(enc([%w[MOVI R2 0], %w[DIV R3 R1 R2], %w[HALT]]))
    assert_kind_of FluxConformance::DivisionByZeroError, err
  end

  def test_format_g_block_refuses_naming_the_entry
    (0xD0..0xDF).each do |code|
      entry = canonical.entry_for(code)
      vm = FluxConformance::VM.new(canonical)
      err = assert_raises(FluxConformance::InvalidOpcodeError) do
        vm.load([code, 0x01, 0x02, 0x00, 0x00].pack('C*'))
        vm.run
      end
      assert_match(/#{entry.mnemonic}/, err.message,
                   "refusal for 0x#{format('%02X', code)} must name the table entry #{entry.mnemonic}")
      assert err.defined_by_table, 'these slots ARE table-defined (the ruling), so the refusal says so'
      assert_equal code, err.opcode
    end
  end

  def test_undefined_byte_refuses_without_a_name
    # System A defines nothing at 0xD0; refusing there must not invent a name.
    a = FluxConformance::VM.new(FluxConformance.tables['system_a'])
    err = assert_raises(FluxConformance::InvalidOpcodeError) do
      a.load([0xD0, 0x01, 0x02].pack('C*'))
      a.run
    end
    refute err.defined_by_table
    assert_match(/not defined by the system_a table/, err.message)
  end

  def test_table_defined_but_unimplemented_canonical_ops_refuse
    # A2A and vector blocks are table-defined and interpreter-unimplemented.
    [0x50, 0xB0, 0xC0].each do |code|
      vm = FluxConformance::VM.new(canonical)
      err = assert_raises(FluxConformance::InvalidOpcodeError) do
        vm.load([code, 0, 0, 0].pack('C*'))
        vm.run
      end
      assert err.defined_by_table
      assert_match(/#{canonical.entry_for(code).mnemonic}/, err.message)
    end
  end

  def test_stack_discipline
    vm = run_bytes(enc([%w[MOVI16 R1 12345], %w[PUSH R1], %w[POP R2], %w[HALT]]))
    assert_equal 12_345, vm.state_hash['gp'][2]
    assert_equal 65_536, vm.sp, 'push then pop returns SP to its base'
  end

  def test_call_ret_and_empty_stack_ret_halts
    vm = run_bytes(enc([%w[MOVI R15 0], %w[CALL R15 @sub], %w[MOVI R4 1], %w[HALT],
                        [:LABEL, 'sub'], %w[ADD R3 R1 R2], %w[RET]]))
    assert_equal 1, vm.state_hash['gp'][4]
    assert vm.halted?
    # RET on an empty stack halts instead of running off the end (oracle behaviour).
    vm2 = FluxConformance::VM.new(canonical)
    vm2.load(enc([%w[RET]]))
    vm2.run
    assert vm2.halted?
  end

  def test_memory_store_load_round_trip_negative_i32
    vm = run_bytes(enc([%w[MOVI16 R1 1024], %w[MOVI R2 0], %w[MOVI16 R3 -30000],
                        %w[STORE R3 R1 R2], %w[LOAD R4 R1 R2], %w[HALT]]))
    assert_equal(-30_000, vm.state_hash['gp'][4])
  end

  def test_out_of_range_memory_refuses
    vm = FluxConformance::VM.new(canonical)
    err = assert_raises(FluxConformance::MemoryAccessError) do
      vm.load(enc([%w[MOVI R1 0], %w[MOVI16 R2 -1024], %w[STORE R3 R1 R2], %w[HALT]]))
      vm.run
    end
    assert_match(/out of range|negative/, err.message)
  end

  def test_system_a_mode_uses_its_own_numbering
    a = FluxConformance::VM.new(FluxConformance.tables['system_a'])
    a.load(FluxConformance.encoder('system_a').encode([%w[MOVI R1 300], %w[MOVI R2 400], %w[IADD R3 R1 R2], %w[HALT]]))
    a.run
    assert_equal 700, a.state_hash['gp'][3]
    assert a.halted?
    # 0x00 is NOP in System A (HALT is 0x80), so a System A VM must not halt on it.
    a2 = FluxConformance::VM.new(FluxConformance.tables['system_a'])
    a2.load([0x00, 0x80].pack('C*'))
    a2.run
    assert a2.halted?
    assert_equal 2, a2.state_hash['cycles'], 'NOP then HALT'
  end

  def test_float_bank_is_separate_from_gp
    vm = run_bytes(enc([%w[MOVI R1 3], %w[ITOF F0 R1], %w[MOVI R2 4], %w[ITOF F1 R2],
                        %w[FADD F2 F0 F1], %w[FDIV F3 F0 F1], %w[FTOI R5 F3], %w[HALT]]))
    assert_equal 7.0, vm.state_hash['fp'][2]
    assert_equal 0.75, vm.state_hash['fp'][3]
    assert_equal 0, vm.state_hash['gp'][5], 'FTOI truncates toward zero'
  end
end
