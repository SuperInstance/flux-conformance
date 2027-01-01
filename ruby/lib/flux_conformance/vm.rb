# frozen_string_literal: true

module FluxConformance
  # The arbiter's own reference VM for the interpreter-verified subset of a
  # pinned table.
  #
  # Two properties make this an arbiter and not a mirror:
  #
  # 1. Byte codes are resolved BY MNEMONIC from the pinned table. There is not a
  #    single opcode literal in this file. Change the pinned table and the VM
  #    follows the data; a target that numbers differently cannot drag the
  #    expectations along with it.
  # 2. Expectations are computed here, in Ruby, and then compared against the
  #    goldens that the Python oracle produced at build time
  #    (data/receipts/golden_cross_validation.json). Two independent
  #    implementations must agree before any target is judged; if they disagree,
  #    the run reports SELF_DISAGREEMENT and refuses to blame the target.
  #
  # Semantics modelled (documented, cited to flux-runtime src/flux/vm/interpreter.py):
  #   * register banks: gp[0..15] unbounded Ruby Integers (the oracle stores
  #     Python ints with no mask), fp[0..32) Floats, gp[11] IS the stack pointer
  #     (oracle: RegisterFile.sp aliases R11, initial = memory_size)
  #   * flags: zero = (r == 0); sign = (r < 0); carry = (r < 0) (the oracle's
  #     documented simplified carry model); overflow = false for arithmetic, and
  #     for compares the oracle's signed-overflow expression
  #   * DIV/MOD truncate toward zero, mirroring the oracle's int(a/b) model
  #   * stack grows downward by 4-byte i32 little-endian slots
  #   * table-defined but unimplemented entries REFUSE, naming the entry; unknown
  #     bytes refuse too. This is the 0xD0-0xDF ruling applied generically.
  class VM
    MEMORY_SIZE = 65_536
    MAX_CYCLES = 10_000_000

    # Subset the arbiter implements per profile. Anything else in the table is
    # refused by name, exactly as the oracle refuses it.
    IMPLEMENTED = {
      'system_b' => %w[HALT NOP RET INC DEC NOT NEG PUSH POP MOVI MOVI16
                       ADD SUB MUL DIV MOD AND OR XOR SHL SHR MIN MAX
                       CMP_EQ CMP_LT CMP_GT CMP_NE
                       FADD FSUB FMUL FDIV FTOI ITOF
                       LOAD STORE MOV SWP JZ JNZ JLT JGT JMP CALL LOOP].freeze,
      'system_a' => %w[NOP HALT RET MOV MOVI IADD ISUB JNZ CALL].freeze
    }.freeze

    attr_reader :profile, :table, :cycles, :pc

    def initialize(table, profile: nil, memory_size: MEMORY_SIZE)
      @table = table
      @profile = profile || table.profile
      @memory_size = memory_size
      @implemented = handlers_for(@profile)
      @ops = build_ops
      reset
    end

    def reset
      @gp = Array.new(16, 0)
      @fp = Array.new(32, 0.0)
      @memory = Array.new(@memory_size, 0)
      @pc = 0
      @initial_sp = @memory_size
      @gp[11] = @memory_size
      @cycles = 0
      @halted = false
      @running = true
      @flag_zero = false
      @flag_sign = false
      @flag_carry = false
      @flag_overflow = false
      self
    end

    # Loading a program starts a fresh run: registers, flags, memory and the halt
    # state are reset, the way the oracle builds a new Interpreter per program.
    # Reusing one VM for two programs would silently carry state across them.
    def load(bytecode)
      @code = bytecode.dup.force_encoding(Encoding::BINARY)
      raise VMError, 'bytecode is empty' if @code.empty?

      reset
      self
    end

    def run(max_cycles: MAX_CYCLES)
      raise VMError, 'no bytecode loaded' unless @code

      @running = true
      step while @running && !@halted && @cycles < max_cycles
      @running = false
      @cycles
    end

    def halted?
      @halted
    end

    def sp
      @gp[11]
    end

    def flags
      { 'zero' => @flag_zero, 'sign' => @flag_sign, 'carry' => @flag_carry, 'overflow' => @flag_overflow }
    end

    # Comparable snapshot. `state_hash` is what goldens and target comparisons
    # use; error carries the refusal's normalized shape when one happened.
    def state_hash(error: nil)
      { 'gp' => @gp.dup,
        'fp' => @fp.map { |f| f.to_f },
        'flags' => flags,
        'halted' => @halted,
        'pc' => @pc,
        'sp' => sp,
        'cycles' => @cycles,
        'error' => error }
    end

    def step
      start_pc = @pc
      byte = fetch_u8
      handler = @ops[byte]
      if handler.nil?
        entry = @table.entry_for(byte)
        if entry.nil?
          raise InvalidOpcodeError.new(
            "unknown opcode 0x#{hh(byte)} - not defined by the #{@profile} table",
            opcode: byte, pc: start_pc, mnemonic: nil, defined_by_table: false
          )
        end

        raise InvalidOpcodeError.new(
          "table-defined but interpreter-unimplemented: 0x#{hh(byte)} (#{entry.mnemonic})",
          opcode: byte, pc: start_pc, mnemonic: entry.mnemonic, defined_by_table: true
        )
      end

      instance_exec(&handler)
      @cycles += 1
      self
    end

    private

    def handlers_for(profile)
      IMPLEMENTED[profile] || raise(TargetUnavailable, "the arbiter VM implements no model for profile #{profile.inspect}")
    end

    # Bind mnemonic -> code from the pinned table. A mnemonic the table does not
    # have is skipped (the profile simply does not own it) rather than assumed.
    def build_ops
      @implemented.each_with_object({}) do |mnem, h|
        code = @table.code_for(mnem)
        next if code.nil?

        m = method_for(mnem)
        raise Error, "arbiter VM bug: no handler #{m} for #{mnem}" unless respond_to?(m, true)

        h[code] = method(m).to_proc
      end
    end

    # Profile-specific handler names where two profiles share a mnemonic but not
    # a layout: legacy System A MOVI is reg + i16 little-endian and leaves the
    # flags alone, unlike canonical Format D MOVI (op, rd, imm8, sets flags).
    OVERRIDES = { 'system_a' => { 'MOVI' => :op_movi_a } }.freeze
    private_constant :OVERRIDES

    def method_for(mnem)
      (OVERRIDES[@profile] || {})[mnem] || :"op_#{mnem.downcase}"
    end

    # ── fetch / memory ──────────────────────────────────────────────────────────

    def fetch_u8
      raise VMError, format('pc %d ran past the end of bytecode (%d bytes)', @pc, @code.bytesize) if @pc >= @code.bytesize

      b = @code.getbyte(@pc)
      @pc += 1
      b
    end

    def fetch_i8
      b = fetch_u8
      b < 128 ? b : b - 256
    end

    def fetch_i16_be
      hi = fetch_u8
      lo = fetch_u8
      v = (hi << 8) | lo
      v < 0x8000 ? v : v - 0x10_000
    end

    def fetch_i16_le
      lo = fetch_u8
      hi = fetch_u8
      v = lo | (hi << 8)
      v < 0x8000 ? v : v - 0x10_000
    end

    def read_i32(addr)
      raise MemoryAccessError, format('address %d is negative', addr) if addr.negative? || addr + 3 >= @memory_size

      v = @memory[addr] | (@memory[addr + 1] << 8) | (@memory[addr + 2] << 16) | (@memory[addr + 3] << 24)
      v >= 0x8000_0000 ? v - 0x1_0000_0000 : v
    end

    def write_i32(addr, value)
      raise MemoryAccessError, format('address %d is out of range', addr) if addr.negative? || addr + 3 >= @memory_size

      u = value & 0xFFFF_FFFF
      @memory[addr] = u & 0xFF
      @memory[addr + 1] = (u >> 8) & 0xFF
      @memory[addr + 2] = (u >> 16) & 0xFF
      @memory[addr + 3] = (u >> 24) & 0xFF
    end

    def stack_push(v)
      new_sp = sp - 4
      raise MemoryAccessError, 'stack overflow' if new_sp.negative?

      write_i32(new_sp, v)
      @gp[11] = new_sp
    end

    def stack_pop
      new_sp = sp + 4
      raise MemoryAccessError, 'stack underflow' if new_sp > @memory_size

      v = read_i32(sp)
      @gp[11] = new_sp
      v
    end

    def gp(i)
      check_bank!(i, 16, 'gp')
      @gp[i]
    end

    def set_gp(i, v)
      check_bank!(i, 16, 'gp')
      @gp[i] = Integer(v)
    end

    def fp(i)
      check_bank!(i, 32, 'fp')
      @fp[i]
    end

    def set_fp(i, v)
      check_bank!(i, 32, 'fp')
      @fp[i] = Float(v)
    end

    def check_bank!(i, size, bank)
      return if i >= 0 && i < size

      raise VMError, "#{bank} register index #{i} out of range (0-#{size - 1})"
    end

    def set_flags(result)
      @flag_zero = result.zero?
      @flag_sign = result.negative?
      @flag_carry = result.negative? # oracle's simplified carry model
      @flag_overflow = false
    end

    def set_cmp_flags(a, b)
      r = a - b
      @flag_zero = a == b
      @flag_sign = a < b
      @flag_carry = a < b
      @flag_overflow = (a.positive? && b.negative? && r.negative?) || (a.negative? && b.positive? && r.positive?)
    end

    def trunc_div(a, b)
      raise DivisionByZeroError, 'integer division by zero' if b.zero?

      # Mirrors the oracle's documented int(a/b) truncation model (toward zero).
      q = a.abs.div(b.abs)
      (a.negative? ^ b.negative?) ? -q : q
    end

    def trunc_mod(a, b)
      raise DivisionByZeroError, 'integer modulo by zero' if b.zero?

      a - trunc_div(a, b) * b
    end

    def decode_e
      rd = fetch_u8
      rs1 = fetch_u8
      rs2 = fetch_u8
      [rd, rs1, rs2]
    end

    def hh(b)
      format('%02X', b)
    end

    # ── system_b + system_a handlers (codes come from the pinned table) ───────

    def op_halt
      @running = false
      @halted = true
    end

    def op_nop; end

    def op_ret
      if sp >= @initial_sp
        @halted = true
        return
      end

      @pc = stack_pop
    end

    def op_inc
      r = fetch_u8
      v = gp(r) + 1
      set_gp(r, v)
      set_flags(v)
    end

    def op_dec
      r = fetch_u8
      v = gp(r) - 1
      set_gp(r, v)
      set_flags(v)
    end

    def op_not
      r = fetch_u8
      v = ~gp(r)
      set_gp(r, v)
      set_flags(v)
    end

    def op_neg
      r = fetch_u8
      v = -gp(r)
      set_gp(r, v)
      set_flags(v)
    end

    def op_push
      stack_push(gp(fetch_u8))
    end

    def op_pop
      set_gp(fetch_u8, stack_pop)
    end

    # Format D in System B (op, rd, imm8 signed). System A has no MOVI in this
    # profile's Format D - see op_movi_a.
    def op_movi
      r = fetch_u8
      imm = fetch_i8
      set_gp(r, imm)
      set_flags(imm)
    end

    # System A MOVI: reg + i16 LITTLE-endian, and it does NOT set flags.
    def op_movi_a
      r = fetch_u8
      set_gp(r, fetch_i16_le)
    end

    def op_movi16
      r = fetch_u8
      imm = fetch_i16_be
      set_gp(r, imm)
      set_flags(imm)
    end

    %w[ADD SUB MUL AND OR XOR].each do |mnem|
      define_method(:"op_#{mnem.downcase}") do
        rd, rs1, rs2 = decode_e
        a = gp(rs1)
        b = gp(rs2)
        v = case mnem
            when 'ADD' then a + b
            when 'SUB' then a - b
            when 'MUL' then a * b
            when 'AND' then a & b
            when 'OR' then a | b
            else a ^ b
            end
        set_gp(rd, v)
        set_flags(v)
      end
    end

    %w[SHL SHR].each do |mnem|
      define_method(:"op_#{mnem.downcase}") do
        rd, rs1, rs2 = decode_e
        v = mnem == 'SHL' ? gp(rs1) << (gp(rs2) & 0x1F) : gp(rs1) >> (gp(rs2) & 0x1F)
        set_gp(rd, v)
        set_flags(v)
      end
    end

    %w[MIN MAX].each do |mnem|
      define_method(:"op_#{mnem.downcase}") do
        rd, rs1, rs2 = decode_e
        set_gp(rd, mnem == 'MIN' ? [gp(rs1), gp(rs2)].min : [gp(rs1), gp(rs2)].max)
        # MIN/MAX do not touch the condition flags in the oracle.
      end
    end

    %w[DIV MOD].each do |mnem|
      define_method(:"op_#{mnem.downcase}") do
        rd, rs1, rs2 = decode_e
        v = mnem == 'DIV' ? trunc_div(gp(rs1), gp(rs2)) : trunc_mod(gp(rs1), gp(rs2))
        set_gp(rd, v)
        set_flags(v)
      end
    end

    %w[CMP_EQ CMP_LT CMP_GT CMP_NE].each do |mnem|
      define_method(:"op_#{mnem.downcase}") do
        rd, rs1, rs2 = decode_e
        a = gp(rs1)
        b = gp(rs2)
        v = case mnem
            when 'CMP_EQ' then a == b ? 1 : 0
            when 'CMP_LT' then a < b ? 1 : 0
            when 'CMP_GT' then a > b ? 1 : 0
            else a != b ? 1 : 0
            end
        set_gp(rd, v)
        set_cmp_flags(a, b)
      end
    end

    %w[FADD FSUB FMUL FDIV].each do |mnem|
      define_method(:"op_#{mnem.downcase}") do
        rd, rs1, rs2 = decode_e
        a = fp(rs1)
        b = fp(rs2)
        raise DivisionByZeroError, 'float division by zero' if mnem == 'FDIV' && b.zero?

        v = case mnem
            when 'FADD' then a + b
            when 'FSUB' then a - b
            when 'FMUL' then a * b
            else a / b
            end
        set_fp(rd, v)
      end
    end

    def op_ftoi
      rd, rs1, = decode_e
      set_gp(rd, fp(rs1).truncate)
    end

    def op_itof
      rd, rs1, = decode_e
      set_fp(rd, gp(rs1).to_f)
    end

    def op_load
      rd, rs1, rs2 = decode_e
      set_gp(rd, read_i32(gp(rs1) + gp(rs2)))
    end

    def op_store
      rd, rs1, rs2 = decode_e
      write_i32(gp(rs1) + gp(rs2), gp(rd))
    end

    def op_mov
      rd, rs1, = decode_e
      set_gp(rd, gp(rs1))
    end

    def op_swp
      rd, rs1, = decode_e
      a = gp(rd)
      b = gp(rs1)
      set_gp(rd, b)
      set_gp(rs1, a)
    end

    %w[JZ JNZ JLT JGT].each do |mnem|
      define_method(:"op_#{mnem.downcase}") do
        rd = fetch_u8
        imm = fetch_target_immediate
        taken = case mnem
                when 'JZ' then gp(rd).zero?
                when 'JNZ' then !gp(rd).zero?
                when 'JLT' then gp(rd).negative?
                else gp(rd).positive?
                end
        @pc += imm if taken
      end
    end

    def op_jmp
      fetch_u8 # rd is fetched and ignored, as in the oracle
      @pc += fetch_target_immediate
    end

    def op_call
      rd = fetch_u8
      imm = fetch_target_immediate
      if @profile == 'system_a'
        stack_push(@pc)
        @pc += imm
      else
        stack_push(@pc)
        @pc = gp(rd) + imm
      end
    end

    def op_loop
      rd = fetch_u8
      imm = fetch_target_immediate
      v = gp(rd) - 1
      set_gp(rd, v)
      @pc -= imm if v.positive?
    end

    # System A uses little-endian immediates for its branch/call formats.
    def fetch_target_immediate
      @profile == 'system_a' ? fetch_i16_le : fetch_i16_be
    end

    # System A names its arithmetic ops IADD/ISUB; bind them to the same models.
    def op_iadd
      rd, rs1, rs2 = decode_e
      v = gp(rs1) + gp(rs2)
      set_gp(rd, v)
      set_flags(v)
    end

    def op_isub
      rd, rs1, rs2 = decode_e
      v = gp(rs1) - gp(rs2)
      set_gp(rd, v)
      set_flags(v)
    end
  end
end
