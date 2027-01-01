# frozen_string_literal: true

module FluxConformance
  # The arbiter's own canonical byte encoder.
  #
  # It is not a wrapper around any target's assembler: instruction widths come
  # from the pinned table's format class, operand layouts come from the pinned
  # table's operand strings, and branch/call target semantics come from the
  # layout map below (each entry cites the interpreter behaviour it models).
  # Nothing here imports flux-asm or flux-runtime.
  #
  # Immediates: imm8 is signed one byte; imm16 is two bytes, BIG-endian for
  # canonical Format F/G (the corrected 2026-08-21 convention: high byte first),
  # little-endian for legacy System A.
  class Encoder
    # Branch/call target semantics per profile+mnemonic, as the interpreter
      # applies them (citations in the comments):
      #   :rel_after  pc += imm16        (imm measured from the byte after the
      #                                  instruction: fetch happens first)
      #   :rel_before pc -= imm16        (System B LOOP)
      #   :abs_base   pc = gp[rd] + imm16 (System B CALL)
      TARGET_MODES = {
        'system_b' => {
          'JMP' => :rel_after, 'JZ' => :rel_after, 'JNZ' => :rel_after,
          'JLT' => :rel_after, 'JGT' => :rel_after, 'JAL' => :rel_after,
          'LOOP' => :rel_before,
          'CALL' => :abs_base
          # flux-runtime interpreter.py _step_unified:
          #   JZ/JNZ/JLT/JGT/JMP: self.pc += imm16  (after fetch)
          #   LOOP:             self.pc -= imm16    (backward distance)
          #   CALL:             self.pc = gp[rd] + imm16
        },
        'system_a' => {
          'JMP' => :rel_after, 'JNZ' => :rel_after, 'JE' => :rel_after,
          'JNE' => :rel_after, 'CALL' => :rel_after
          # flux-runtime interpreter.py _step (System A):
          #   JNZ: self.pc += offset ; CALL: self.pc += offset (both after fetch)
        }
      }.freeze

      # Legacy System A operand layouts for the interpreter-verified subset.
      # System A's dump carries names and bytes only (opcodes.py is an IntEnum
      # with no layout data), so the layouts are curated here, each cited to the
      # dispatch in flux-runtime src/flux/vm/interpreter.py that decodes it:
      #   NOP/HALT/RET   1 byte   (_step: no operand fetch)
      #   MOV            3 bytes  (_decode_operands_C: rd, rs1)
      #   MOVI           4 bytes  (_decode_operands_MOVI: rd, imm16 LE)
      #   IADD/ISUB      4 bytes  (_decode_operands_E: rd, rs1, rs2)
      #   JNZ            3 bytes  (_decode_operands_D: rs1, offset LE)
      #   CALL           3 bytes  (_decode_operands_D: ignored, offset LE)
      SYSTEM_A_LAYOUTS = {
        'NOP' => { size: 1, fields: [] },
        'HALT' => { size: 1, fields: [] },
        'RET' => { size: 1, fields: [] },
        'MOV' => { size: 3, fields: %w[rd rs1] },
        'MOVI' => { size: 4, fields: %w[rd imm16le] },
        'IADD' => { size: 4, fields: %w[rd rs1 rs2] },
        'ISUB' => { size: 4, fields: %w[rd rs1 rs2] },
        'JNZ' => { size: 4, fields: %w[rs1 imm16le] },
        'CALL' => { size: 4, fields: %w[pad imm16le] }
      }.freeze

    REG_BANKS = { 'R' => 16, 'F' => 32 }.freeze

    attr_reader :table, :profile

    def initialize(table)
      @table = table
      @profile = table.profile
      @modes = TARGET_MODES.fetch(@profile, {})
      @layouts = @profile == 'system_a' ? SYSTEM_A_LAYOUTS : nil
    end

    # program: Array of instructions. An instruction is either
    #   [:LABEL, name]                       (defines a label, zero bytes)
    #   [mnemonic, arg, ...]                 (arg = "R0".."R15", "F0".."F31",
    #                                         Integer, or "@label")
    # Returns a binary String of canonical bytes.
    def encode(program)
      instrs = program.reject { |i| i[0] == :LABEL }
      labels = {}
      offset = 0
      program.each do |ins|
        if ins[0] == :LABEL
          labels[ins[1].to_s] = offset
        else
          offset += width(ins)
        end
      end
      bytes = String.new(encoding: Encoding::BINARY)
      pc = 0
      instrs.each do |ins|
        size = width(ins)
        bytes << encode_one(ins, pc, size, labels)
        pc += size
      end
      bytes
    end

    def encode_hex(program)
      encode(program).bytes.map { |b| format('%02X', b) }.join(' ')
    end

    # Instruction width in bytes, from the pinned table (canonical) or the
    # curated System A layout map (legacy).
    def width(ins)
      mnem = ins[0].to_s
      if @layouts
        lay = @layouts[mnem] or raise EncodeError, "system_a layout unknown for #{mnem} (only the interpreter-verified subset is encodable)"
        lay[:size]
      else
        e = table.entry_for_code_or_raise(mnem)
        fmt = e.format.to_s
        size = (table.format_sizes || Table::FORMAT_SIZES)[fmt] or
          raise EncodeError, "#{mnem}: format #{fmt} has no declared width"

        size
      end
    end

    private

    def encode_one(ins, pc, size, labels)
      mnem = ins[0].to_s
      args = ins[1..] || []
      code = mnemonic_code(mnem)
      out = [code]
      fields = if @layouts
                 @layouts[mnem][:fields]
               else
                 e = table.entry_for_code_or_raise(mnem)
                 Table::OPERAND_CLASSES[e.operands.to_s] ||
                   raise(EncodeError, "#{mnem}: operand string #{e.operands.inspect} is not an encodable class")
               end
      arity = fields.count { |f, _| f != 'pad' }
      raise EncodeError, "#{mnem} takes #{arity} operand(s), got #{args.length} (#{args.inspect})" if args.length != arity

      ai = 0
      fields.each do |field, _w|
        if field == 'pad'
          out << 0
          next
        end
        arg = args[ai]
        ai += 1
        case field
        when 'rd', 'rs1', 'rs2'
          out << reg_index(arg, mnem, field)
        when 'imm8'
          out << imm8(arg, mnem)
        when 'imm16'
          out.concat(imm16(arg, mnem, pc, size, labels, big_endian: true))
        when 'imm16le'
          out.concat(imm16(arg, mnem, pc, size, labels, big_endian: false))
        else
          raise EncodeError, "#{mnem}: unhandled field #{field}"
        end
      end
      raise EncodeError, "#{mnem}: encoded #{out.length} bytes, table declares #{size}" if out.length != size

      out.pack('C*')
    end

    def mnemonic_code(mnem)
      code = table.code_for(mnem)
      raise EncodeError, "#{table.name} table has no mnemonic #{mnem}" if code.nil?

      code
    end

    def reg_index(arg, mnem, field)
      s = arg.to_s.upcase
      m = /\A([RF])(\d+)\z/.match(s)
      idx = if m
              bank, n = m[1], m[2].to_i
              max = REG_BANKS[bank]
              raise EncodeError, "#{mnem}: #{field} register #{s} out of bank range (#{bank}0-#{bank}#{max - 1})" if n >= max

              n
            elsif /\A\d+\z/.match?(s)
              s.to_i
            else
              raise EncodeError, "#{mnem}: #{field} expects a register (R0-R15 / F0-F31), got #{arg.inspect}"
            end
      raise EncodeError, "#{mnem}: #{field} register index #{idx} does not fit one byte" if idx > 255

      idx
    end

    def imm8(arg, mnem)
      v = int_arg(arg, mnem, 'imm8')
      raise EncodeError, "#{mnem}: imm8 #{v} outside -128..127" unless (-128..127).cover?(v)

      v & 0xFF
    end

    def imm16(arg, mnem, pc, size, labels, big_endian:)
      v = if arg.is_a?(String) && arg.start_with?('@')
            resolve_target(arg[1..], mnem, pc, size, labels)
          else
            int_arg(arg, mnem, 'imm16')
          end
      raise EncodeError, "#{mnem}: imm16 #{v} outside -32768..32767" unless (-32_768..32_767).cover?(v)

      u = v & 0xFFFF
      big_endian ? [(u >> 8) & 0xFF, u & 0xFF] : [u & 0xFF, (u >> 8) & 0xFF]
    end

    def resolve_target(label, mnem, pc, size, labels)
      target = labels[label] or raise EncodeError, "#{mnem}: undefined label @#{label}"
      after = pc + size
      case @modes[mnem]
      when :rel_after then target - after
      when :rel_before then after - target
      when :abs_base then target # base register must hold 0; documented per probe
      else
        raise EncodeError, "#{mnem}: no target semantics registered for profile #{profile} " \
                           '(refusing to guess whether a label is relative or absolute)'
      end
    end

    def int_arg(arg, mnem, field)
      Integer(arg.to_s, 10)
    rescue ArgumentError, TypeError
      raise EncodeError, "#{mnem}: #{field} expects an integer or @label, got #{arg.inspect}"
    end
  end
end
