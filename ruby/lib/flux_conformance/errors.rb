# frozen_string_literal: true

module FluxConformance
  class Error < StandardError; end

  # data/manifest.json is missing, unreadable, or a pinned file no longer hashes
  # to its pin. Raised before any verdict is computed: a table we cannot trust
  # cannot arbitrate anything.
  class ManifestError < Error; end

  # The arbiter's own encoder refuses to emit bytes it cannot justify from the
  # pinned table (unknown mnemonic, operand layout the table does not declare,
  # immediate out of range for its format).
  class EncodeError < Error; end

  class VMError < Error; end

  # Mirrors the ruling on Format G 0xD0-0xDF and every other table-defined but
  # interpreter-unimplemented entry: refusal MUST name the table entry.
  class InvalidOpcodeError < VMError
    attr_reader :opcode, :pc, :mnemonic, :defined_by_table

    def initialize(message, opcode: nil, pc: nil, mnemonic: nil, defined_by_table: nil)
      super(message)
      @opcode = opcode
      @pc = pc
      @mnemonic = mnemonic
      @defined_by_table = defined_by_table
    end
  end

  class DivisionByZeroError < VMError; end
  class MemoryAccessError < VMError; end

  # A target is installed but cannot be exercised for a tier (no VM, no
  # disassembler, wrong version). Recorded as not_run with a reason, never as a
  # silent pass and never as a conformance failure.
  class TargetUnavailable < Error; end
end
