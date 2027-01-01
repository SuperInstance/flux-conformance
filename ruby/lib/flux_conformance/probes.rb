# frozen_string_literal: true

module FluxConformance
  # Canonical probe programs.
  #
  # These are the assertions the arbiter makes of any target VM. They are written
  # against the CANONICAL System B table by mnemonic, with branch targets as
  # labels, and encoded by FluxConformance::Encoder (the gem's own encoder) into
  # the committed byte fixtures. Targets never supply these bytes.
  #
  # Coverage rule for a probe: it must be executable by the interpreter-verified
  # subset (see lib/flux_conformance/vm.rb IMPLEMENTED_BY_ORACLE), and its
  # expected result must be reproducible by the arbiter's own VM and by the
  # Python oracle (see data/goldens/*_probes.json and
  # data/receipts/golden_cross_validation.json).
  module Probes
  Probe = Struct.new(:id, :profile, :title, :intent, :assert_sp, :program, keyword_init: true)

  PROFILES_OF_INTEREST = %w[system_b system_a].freeze

  SYSTEM_B_PROBES = [
    Probe.new(
      id: 'sb_core_arith', profile: 'system_b', title: 'Integer arithmetic core',
      intent: 'ADD/SUB/MUL/DIV/MOD on Format E; DIV truncates toward zero, MOD follows truncation',
      assert_sp: true,
      program: [%w[MOVI R1 3], %w[MOVI R2 4], %w[ADD R3 R1 R2], %w[SUB R4 R1 R2],
                %w[MUL R5 R1 R2], %w[DIV R6 R1 R2], %w[MOD R7 R5 R2], %w[HALT]]
    ),
    Probe.new(
      id: 'sb_immediates', profile: 'system_b', title: 'Immediate widths and endianness',
      intent: 'MOVI i8 (Format D) and MOVI16 i16 BIG-endian (Format F); 30000 encodes as 75 30, so a little-endian decoder reads 12405 and fails here, and -4096 encodes as F0 00',
      assert_sp: true,
      program: [%w[MOVI R1 5], %w[MOVI R2 -4], %w[MOVI16 R3 4096], %w[MOVI16 R4 30000],
                %w[MOVI16 R5 -4096], %w[ADD R6 R3 R4], %w[SUB R7 R5 R2], %w[HALT]]
    ),
    Probe.new(
      id: 'sb_logic_shift', profile: 'system_b', title: 'Bitwise, shifts, min/max',
      intent: 'AND/OR/XOR/SHL/SHR (shift count masked to 5 bits) and MIN/MAX (which do not set flags)',
      assert_sp: true,
      program: [%w[MOVI R1 12], %w[MOVI R2 10], %w[AND R3 R1 R2], %w[OR R4 R1 R2],
                %w[XOR R5 R1 R2], %w[SHL R6 R1 R2], %w[SHR R7 R1 R2], %w[MIN R8 R1 R2],
                %w[MAX R9 R1 R2], %w[HALT]]
    ),
    Probe.new(
      id: 'sb_cmp_flags', profile: 'system_b', title: 'Compare results and condition flags',
      intent: 'CMP_EQ/LT/GT/NE write 0/1 to rd and set zero/sign/carry/overflow; flags are asserted as a tuple, not just halt-or-not',
      assert_sp: true,
      program: [%w[MOVI R1 7], %w[MOVI R2 7], %w[CMP_EQ R3 R1 R2], %w[CMP_LT R4 R1 R2],
                %w[CMP_GT R5 R1 R2], %w[CMP_NE R6 R1 R2], %w[MOVI R7 -3],
                %w[CMP_LT R8 R7 R1], %w[CMP_GT R9 R7 R1], %w[HALT]]
    ),
    Probe.new(
      id: 'sb_branch_loop', profile: 'system_b', title: 'Backward branch (LOOP)',
      intent: 'LOOP decrements rd and jumps backward by imm16 while positive: 5+4+3+2+1 = 15; catches any target that decodes Format F immediates as unsigned or in the wrong byte order',
      assert_sp: true,
      program: [%w[MOVI R1 5], %w[MOVI R2 0], [:LABEL, 'loop'], %w[ADD R2 R2 R1],
                %w[LOOP R1 @loop], %w[HALT]]
    ),
    Probe.new(
      id: 'sb_branches', profile: 'system_b', title: 'Conditional branches, taken and not taken',
      intent: 'JZ taken / JNZ taken / JLT not taken / JGT taken; both directions of every condition so a target that inverts a predicate cannot pass',
      assert_sp: true,
      program: [%w[MOVI R1 0], %w[JZ R1 @skip], %w[MOVI R2 99], [:LABEL, 'skip'],
                %w[MOVI R4 1], %w[JNZ R4 @over], %w[MOVI R5 99], [:LABEL, 'over'],
                %w[MOVI R6 -5], %w[JLT R6 @far], %w[MOVI R7 7], [:LABEL, 'far'],
                %w[JGT R7 @end], %w[MOVI R8 99], [:LABEL, 'end'], %w[HALT]]
    ),
    Probe.new(
      id: 'sb_call_ret', profile: 'system_b', title: 'CALL/RET with absolute-base target',
      intent: 'CALL R15,@sub uses pc = gp[rd] + imm16 (R15 is preset to 0 so imm16 is the absolute target); RET returns via the stack. Asserts SP returns to its base - a VM that forgets to pop is caught here',
      assert_sp: true,
      program: [%w[MOVI R15 0], %w[MOVI R1 20], %w[MOVI R2 22], %w[CALL R15 @sub],
                %w[MOVI R4 1], %w[HALT], [:LABEL, 'sub'], %w[ADD R3 R1 R2], %w[RET]]
    ),
    Probe.new(
      id: 'sb_stack', profile: 'system_b', title: 'PUSH/POP ordering and stack discipline',
      intent: 'LIFO order across a positive and a negative i32, and SP parity back to the base address',
      assert_sp: true,
      program: [%w[MOVI16 R1 12345], %w[MOVI16 R2 -9876], %w[PUSH R1], %w[PUSH R2],
                %w[POP R3], %w[POP R4], %w[HALT]]
    ),
    Probe.new(
      id: 'sb_memory', profile: 'system_b', title: 'STORE/LOAD with register+register addressing',
      intent: 'Format E STORE/LOAD compute addr = gp[rs1] + gp[rs2] and move i32 little-endian through the stack region; a negative i32 round-trip catches zero/sign extension bugs',
      assert_sp: true,
      program: [%w[MOVI16 R1 1024], %w[MOVI R2 0], %w[MOVI16 R3 -30000], %w[STORE R3 R1 R2],
                %w[LOAD R4 R1 R2], %w[MOVI16 R5 4096], %w[ADD R6 R1 R5], %w[STORE R3 R6 R2],
                %w[LOAD R7 R6 R2], %w[HALT]]
    ),
    Probe.new(
      id: 'sb_float', profile: 'system_b', title: 'Float bank and conversions',
      intent: 'ITOF/FTOI cross banks (rd indexes fp for ITOF, gp for FTOI) and FADD/FMUL/FSUB/FDIV; values chosen to be exactly representable so parity is exact, not tolerance-bound',
      assert_sp: true,
      program: [%w[MOVI R1 3], %w[ITOF F0 R1], %w[MOVI R2 4], %w[ITOF F1 R2],
                %w[FADD F2 F0 F1], %w[FMUL F3 F0 F1], %w[FSUB F4 F1 F0], %w[FDIV F5 F0 F1],
                %w[FTOI R6 F5], %w[HALT]]
    ),
    Probe.new(
      id: 'sb_unary_swap', profile: 'system_b', title: 'Single-register ops, MOV, SWP',
      intent: 'INC/DEC/NEG/NOT (Format B, flag-setting), MOV and SWP (Format E with an ignored third field)',
      assert_sp: true,
      program: [%w[MOVI R1 5], %w[INC R1], %w[MOVI R2 3], %w[NEG R2], %w[NOT R2],
                %w[MOVI R5 7], %w[MOVI R6 9], %w[SWP R5 R6], %w[DEC R5], %w[MOV R7 R6], %w[HALT]]
    ),
    Probe.new(
      id: 'sb_halt_only', profile: 'system_b', title: 'Canonical HALT is byte 0x00',
      intent: 'The single most load-bearing byte in the dialect mess: 0x00 must halt a canonical VM. flux-asm 0.1.0 reads 0x00 as NOP and superinstance-flux-runtime reads it as Halt, so this probe separates the dialects immediately',
      assert_sp: true,
      program: [%w[HALT]]
    )
  ].freeze

  SYSTEM_A_PROBES = [
    Probe.new(
      id: 'sa_arith_flags', profile: 'system_a', title: 'System A arithmetic and MOVI i16 little-endian',
      intent: 'Legacy 0x2B MOVI is reg + i16 LITTLE-endian (canonical System B has 0x2B = MAX and MOVI16 at 0x40 big-endian) - the two modes cannot execute each other\'s bytes',
      assert_sp: true,
      program: [%w[MOVI R1 300], %w[MOVI R2 400], %w[IADD R3 R1 R2], %w[ISUB R4 R1 R2], %w[HALT]]
    ),
    Probe.new(
      id: 'sa_branch', profile: 'system_a', title: 'System A JNZ loop',
      intent: 'Legacy JNZ is Format D (rs1, i16 LE offset, relative); loop sums 3+2+1',
      assert_sp: true,
      program: [%w[MOVI R1 3], %w[MOVI R2 0], [:LABEL, 'loop'], %w[IADD R2 R2 R1],
                %w[MOVI R3 1], %w[ISUB R1 R1 R3], %w[JNZ R1 @loop], %w[HALT]]
    ),
    Probe.new(
      id: 'sa_call_ret', profile: 'system_a', title: 'System A CALL/RET (relative target)',
      intent: 'Legacy CALL takes a relative i16 offset (canonical CALL is absolute base+imm) - one more reason the modes are not interchangeable',
      assert_sp: true,
      program: [%w[CALL @sub], %w[MOVI R4 1], %w[HALT], [:LABEL, 'sub'], %w[MOVI R5 7], %w[RET]]
    ),
    Probe.new(
      id: 'sa_move_nop', profile: 'system_a', title: 'System A NOP is 0x00, MOV is 0x01',
      intent: 'The legacy mirror image of sb_halt_only: 0x00 must NOT halt a System A VM and 0x80 must',
      assert_sp: true,
      program: [%w[NOP], %w[MOVI R1 9], %w[MOV R2 R1], %w[NOP], %w[HALT]]
    )
  ].freeze

  class << self
    def all
      (SYSTEM_B_PROBES + SYSTEM_A_PROBES).freeze
    end

    def by_profile(profile)
      all.select { |p| p.profile == profile }
    end

    def find(id)
      all.find { |p| p.id == id }
    end
  end
  end
end
