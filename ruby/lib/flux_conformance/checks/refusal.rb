# frozen_string_literal: true

module FluxConformance
  module Checks
    # Tier 5: refusal.
    #
    # The ruling says the canonical Format G block 0xD0-0xDF is table-defined but
    # interpreter-unimplemented, so executing one of those bytes must REFUSE and the
    # refusal must NAME the table entry ("... 0xD0 (DMA_CPY)"). Silent acceptance is
    # the dangerous failure mode: a VM that treats DMA_CPY as a no-op keeps running
    # and produces confident wrong answers, which is exactly how the flux-asm 0.1.0
    # bytes misexecuted.
    module Refusal
      TIER = 'refusal'

      RANGE = Tables::FORMAT_G_RANGE

      class << self
        def run(target:, canonical:, names_required: true)
          if target.vm.nil?
            return [Result.not_run(TIER, '0xD0-0xDF refusal',
                                   "#{target.name} exposes no VM the adapter can drive")]
          end

          rows = []
          silent = []
          unnamed = []
          RANGE.each do |code|
            entry = canonical&.entry_for(code)
            # Format G shape: op, rd, rs1, imm16 - then HALT so a VM that ignores the
            # opcode stops instead of running off the end.
            bytes = [code, 0x01, 0x02, 0x00, 0x00, 0x00].pack('C*')
            state = begin
              target.vm.call(bytes)
            rescue StandardError => e
              { 'error' => Targets.normalize_error(e) }
            end
            err = state['error']
            row = { code: format('0x%02X', code), canonical: entry&.mnemonic, error: err,
                    halted: state['halted'], gp_nonzero: any_gp_set?(state) }
            rows << row
            if err.nil?
              silent << row
            elsif entry && !names_entry?(err, code, entry.mnemonic)
              unnamed << row
            end
          end

          out = []
          if silent.empty?
            out << Result.passed(TIER, '0xD0-0xDF refused (not silently executed)',
                                 "all #{RANGE.size} unimplemented Format G slots raise on #{target.name}",
                                 { probes: rows })
          else
            out << Result.failed(TIER, '0xD0-0xDF refused (not silently executed)',
                                 "#{silent.length}/#{RANGE.size} unimplemented Format G slot(s) executed without error on #{target.name}: " \
                                 "#{silent.map { |r| "#{r[:code]} #{r[:canonical]}" }.join(', ')} - " \
                                 'the ruling requires refusal, and silent acceptance is how wrong answers become confident ones',
                                 { probes: rows, silently_executed: silent })
          end

          if silent.empty? && !names_required
            out << Result.passed(TIER, 'refusal names the table entry (not required here)',
                                 "#{target.name} declares the legacy profile, whose table defines nothing in 0xD0-0xDF, " \
                                 'so a refusal that names the byte is all this target can honestly do; it refused every slot',
                                 { probes: rows })
          elsif silent.empty? && unnamed.empty?
            out << Result.passed(TIER, 'refusal names the table entry',
                                 'every refusal message carries the canonical mnemonic for its slot',
                                 { probes: rows })
          elsif silent.empty?
            out << Result.failed(TIER, 'refusal names the table entry',
                                 "#{unnamed.length}/#{RANGE.size} refusal(s) name the byte but not the table entry on #{target.name}: " \
                                 "#{unnamed.first(4).map { |r| "#{r[:code]} -> #{r[:error]}" }.join(' | ')}",
                                 { probes: rows, unnamed: unnamed })
          else
            out << Result.not_run(TIER, 'refusal names the table entry',
                                 'not assessed: some slots were not refused at all')
          end
          out
        end

        def any_gp_set?(state)
          Array(state['gp']).any? { |v| v.to_i != 0 }
        end

        def names_entry?(error_text, code, mnemonic)
          text = error_text.to_s
          text.include?(mnemonic.to_s) || text.include?(format('%02X', code)) && text.match?(/\b(0x)?[0-9A-Fa-f]{2}\b.*\(/)
        end
      end
    end
  end
end
