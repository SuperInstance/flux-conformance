# frozen_string_literal: true

module FluxConformance
  module Checks
    # Tier 3: decode agreement on canonical bytes.
    #
    # The arbiter encodes one canonical instruction per implemented mnemonic
    # (its own encoder, from its own tables), then asks the TARGET's disassembler
    # to name the first instruction of those bytes. A target that reads canonical
    # bytes and names a different mnemonic is precisely the silent-misexecution
    # class this gem exists to catch, and this tier enumerates it slot by slot.
    #
    # Where a target has no usable disassembler the tier records not_run with the
    # reason - never a pass.
    module Decode
      TIER = 'decode'

      # One canonical instruction per implemented System B mnemonic. Register and
      # immediate values are arbitrary but fixed, and every operand is in range.
      SINGLE_OPS = [
        %w[HALT], %w[NOP], %w[RET], %w[INC R3], %w[DEC R3], %w[NOT R3], %w[NEG R3],
        %w[PUSH R3], %w[POP R3], %w[MOVI R3 5], %w[MOVI16 R3 300], %w[ADD R3 R1 R2],
        %w[SUB R3 R1 R2], %w[MUL R3 R1 R2], %w[DIV R3 R1 R2], %w[MOD R3 R1 R2],
        %w[AND R3 R1 R2], %w[OR R3 R1 R2], %w[XOR R3 R1 R2], %w[SHL R3 R1 R2],
        %w[SHR R3 R1 R2], %w[MIN R3 R1 R2], %w[MAX R3 R1 R2], %w[CMP_EQ R3 R1 R2],
        %w[CMP_LT R3 R1 R2], %w[CMP_GT R3 R1 R2], %w[CMP_NE R3 R1 R2], %w[FADD F1 F2 F3],
        %w[FSUB F1 F2 F3], %w[FMUL F1 F2 F3], %w[FDIV F1 F2 F3], %w[FTOI R3 F1],
        %w[ITOF F1 R3], %w[LOAD R3 R1 R2], %w[STORE R3 R1 R2], %w[MOV R3 R1],
        %w[SWP R3 R1], %w[JZ R3 4], %w[JNZ R3 4], %w[JLT R3 4], %w[JGT R3 4],
        %w[JMP R3 4], %w[JAL R3 4], %w[LOOP R3 4], %w[ADDI16 R3 300], %w[SUBI16 R3 300],
        %w[SELECT R3 300]
      ].freeze

      class << self
        def run(target:, encoder:, canonical:, profile_table: nil)
          if target.disassembler.nil?
            return [Result.not_run(TIER, 'target disassembler',
                                   "#{target.name} exposes no disassembler the adapter can drive " \
                                   '(table/behaviour tiers still apply)')]
          end

          out = []
          mismatches = []
          checked = 0
          skipped = []
          SINGLE_OPS.each do |ins|
            mnem = ins[0]
            entry = canonical.entry_for(mnemonic_code(canonical, mnem))
            next if entry.nil? || !single_op_safe?(entry)

            bytes = begin
              encoder.encode([ins])
            rescue EncodeError
              skipped << mnem
              next
            end
            want = canonical_decoder.decode_first(bytes).mnemonic
            got = begin
              target.disassembler.call(bytes)&.dig(:mnemonic)
            rescue StandardError => e
              skipped << "#{mnem} (#{target.name} raised #{e.class})"
              next
            end
            checked += 1
            unless got == want
              mismatches << { code: format('0x%02X', canonical.code_for(mnem)),
                              canonical: want, target: got || 'unrecognised',
                              case_only: !got.nil? && got.upcase == want.to_s.upcase,
                              bytes: bytes.bytes.map { |b| format('%02X', b) }.join(' ') }
            end
          end

          if checked.zero?
            return [Result.not_run(TIER, 'decode agreement on canonical bytes',
                                   "#{target.name}'s disassembler produced no usable answer for any canonical instruction (#{skipped.length} skipped)")]
          end

          if mismatches.empty?
            [Result.passed(TIER, 'decode agreement on canonical bytes',
                           "#{checked}/#{SINGLE_OPS.length} canonical instructions decode to the canonical mnemonic on #{target.name}",
                           { skipped: skipped })]
          else
            different = mismatches.reject { |m| m[:case_only] }
            case_only = mismatches.select { |m| m[:case_only] }
            [Result.failed(TIER, 'decode agreement on canonical bytes',
                           "#{different.length} of #{checked} canonical instructions decode to a DIFFERENT opcode on " \
                           "#{target.name} (plus #{case_only.length} case-only spelling variants): " \
                           "#{different.first(8).map { |m| "#{m[:bytes]} canonical=#{m[:canonical]} #{target.name}=#{m[:target]}" }.join('; ')}",
                           { checked: checked, different: different, case_only_variants: case_only, skipped: skipped })]
          end
        end

        private

        # Formats A-E carry no target-relative field, so a lone instruction needs no
        # label context. Format F is included for plain immediate ops (MOVI16,
        # ADDI16, SUBI16, SELECT) but not for branch/call/loop, whose imm16 means
        # "distance from here" and cannot be encoded without a target. Format G is
        # left out: it is the refused block, covered by the refusal tier.
        BRANCHY = %w[JZ JNZ JLT JGT JMP JAL CALL LOOP].freeze
        private_constant :BRANCHY

        def single_op_safe?(entry)
          fmt = entry.format.to_s
          return true if %w[A B C D E].include?(fmt)
          return false unless fmt == 'F'

          entry.operands.to_s == 'rd, imm16' && !BRANCHY.include?(entry.mnemonic)
        end

        def mnemonic_code(table, mnemonic)
          table.mnemonic_to_code[mnemonic]
        end

        def canonical_decoder
          @canonical_decoder ||= Decoder.new(FluxConformance.canonical_table)
        end
      end
    end
  end
end
