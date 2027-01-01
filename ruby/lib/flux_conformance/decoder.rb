# frozen_string_literal: true

module FluxConformance
  # The arbiter's own instruction decoder: first instruction of a byte string,
  # named from the pinned table.
  #
  # It exists so the decode tier can be applied to the arbiter itself (a target's
  # decoder is asked to name canonical bytes; so is ours), and so
  # `flux-conformance decode` works with nothing else installed.
  class Decoder
    Result = Struct.new(:code, :mnemonic, :format, :operands, :size, :defined, :reserved,
                        keyword_init: true)

    def initialize(table)
      @table = table
    end

    # Decode the first instruction. Width comes from the entry's format class
    # (canonical tables) or the encoder's curated layout map (legacy System A).
    def decode_first(bytes)
      bytes = bytes.dup.force_encoding(Encoding::BINARY)
      raise Error, 'cannot decode an empty byte string' if bytes.empty?

      code = bytes.getbyte(0)
      entry = @table.entry_for(code)
      return Result.new(code: code, mnemonic: nil, format: nil, operands: nil,
                        size: 1, defined: false, reserved: false) if entry.nil?

      size = instruction_size(entry)
      Result.new(code: code, mnemonic: entry.mnemonic, format: entry.format,
                 operands: entry.operands, size: size, defined: true, reserved: entry.reserved?)
    end

    # Full linear walk (opcodes only, no operand semantics) - used by `decode`.
    def decode_stream(bytes)
      bytes = bytes.dup.force_encoding(Encoding::BINARY)
      out = []
      pos = 0
      while pos < bytes.bytesize
        r = decode_first(bytes[pos..])
        out << { offset: pos }.merge(r.to_h)
        break if r.size.zero? || r.size.nil?

        pos += r.size
      end
      out
    end

    private

    def instruction_size(entry)
      if @table.profile == 'system_a'
        Encoder::SYSTEM_A_LAYOUTS[entry.mnemonic]&.fetch(:size) || 1
      else
        @table.size_for(entry.format) || 1
      end
    end
  end
end
