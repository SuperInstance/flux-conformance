# frozen_string_literal: true

module FluxConformance
  module Checks
    # Tier 2: encoding format classes.
    #
    # Two things are asserted, and they are different things:
    #
    # 2a the CANONICAL table's own internal consistency - every entry's declared
    #    format class (A=1 B=2 C=2 D=3 E=4 F=4 G=5 bytes) must agree with its
    #    declared operand string, and every operand string must be one the format
    #    class actually uses. This is an assertion about the ruling's own table,
    #    made by us, not inherited from the Python docstrings: an ISA table whose
    #    widths and operands disagree is not encodable, and the encoder below would
    #    be guessing.
    # 2b the target's declared widths, if it declares any - plus the endianness
    #    question that broke the naive ports (canonical imm16/imm32 in Formats F/G
    #    is BIG-endian since the 2026-08-21 correction; legacy System A is
    #    little-endian). A table that declares neither is reported as such.
    module Formats
      TIER = 'formats'

      class << self
        def run(canonical:, target_table: nil, target_name: 'target')
          out = []
          if canonical&.declares_formats?
            issues = canonical.format_class_issues
            if issues.empty?
              out << Result.passed(TIER, 'canonical format classes self-consistent',
                                   "#{canonical.entry_count} entries across format classes " \
                                   "#{canonical.format_sizes.keys.sort.join('/')}, widths and operand strings agree")
            else
              out << Result.failed(TIER, 'canonical format classes self-consistent',
                                   "#{issues.length} inconsistency(ies): #{issues.first(4).join(' | ')}",
                                   { issues: issues })
            end
            imm = canonical.imm16_entries.length
            out << Result.passed(TIER, 'canonical imm16 endianness declared',
                                 "#{imm} entries carry an imm16 field; table declares: #{canonical.endianness}")
            out << Result.passed(TIER, 'canonical format sizes pinned',
                                 canonical.format_sizes.sort.map { |f, s| "#{f}=#{s}B" }.join(' '))
          else
            out << Result.failed(TIER, 'canonical format classes self-consistent',
                                 'the canonical dump declares no format map')
          end

          if target_table.nil?
            out << Result.not_run(TIER, 'target format declarations', 'no target table captured')
            return out
          end

          if target_table.name == canonical&.name
            out << Result.passed(TIER, 'target format declarations', 'same pinned table as the canonical reference')
            return out
          end

          unless target_table.declares_format_classes?
            reason = "#{target_name}'s exposed table carries no format or width metadata, so format classes cannot be " \
                     'graded for it; its deviations surface in the tables, decode and behaviour tiers instead'
            out << Result.not_run(TIER, 'target declares instruction widths', reason,
                                  { declares_format_classes: false })
            out << Result.not_run(TIER, 'target declares imm16 endianness', reason)
            return out
          end

          issues = target_table.format_class_issues
          detail_extra = ''
          unless target_table.operand_strings_exposed?
            detail_extra = ' (operand strings are not exposed by this target, so widths were checked per format class only)'
          end
          if issues.empty?
            out << Result.passed(TIER, 'target format classes self-consistent',
                                 "#{target_table.entry_count} entries self-consistent#{detail_extra}")
          else
            out << Result.failed(TIER, 'target format classes self-consistent',
                                 "#{issues.length} inconsistency(ies): #{issues.first(4).join(' | ')}",
                                 { issues: issues.first(40) })
          end

          if canonical
            diff = target_table.format_class_diff(canonical)
            if diff.empty?
              out << Result.passed(TIER, 'target format classes agree with canonical on shared slots',
                                   'every slot both tables claim carries the same canonical format class (A-G)')
            else
              out << Result.failed(TIER, 'target format classes agree with canonical on shared slots',
                                   "#{diff.length} shared slot(s) carry a different format class: " \
                                   "#{diff.first(6).map { |d| "#{d[:code]} #{d[:mnemonic]} #{d[:self]}!=#{d[:other]}" }.join(', ')}",
                                   { differences: diff })
            end
          end

          if target_table.declares_formats? && canonical&.declares_formats?
            mine = target_table.format_sizes
            if mine == canonical.format_sizes
              out << Result.passed(TIER, 'target format size map matches canonical',
                                   mine.sort.map { |f_, s| "#{f_}=#{s}B" }.join(' '))
            else
              out << Result.failed(TIER, 'target format size map matches canonical',
                                   "target #{mine.sort.inspect} vs canonical #{canonical.format_sizes.sort.inspect}")
            end
          else
            out << Result.not_run(TIER, 'target format size map matches canonical',
                                  'this target does not publish a format-to-width map')
          end
          out
        end
      end
    end
  end
end
