# frozen_string_literal: true

module FluxConformance
  module Checks
    # Tier 1: the tables.
    #
    #   1a internal integrity - name/byte bijectivity, code collisions, mnemonic
    #      collisions, gap accounting, entries outside one byte.
    #   1b declared-profile fidelity - if the target claims to implement a pinned
    #      profile (canonical System B, legacy System A, non-canonical v3), its
    #      table must match that profile exactly.
    #   1c canonical relation - the diff against System B, which is what the
    #      dialect mess is about: every slot where the target's name and the
    #      canonical name disagree is a silent-misexecution candidate.
    #   1d the ruling's KAT slots and the 0xD0-0xDF Format G ownership claim.
    module Tables
      TIER = 'tables'

      # The ruling's load-bearing slots (docs/RECONCILIATION.md PR #28 plus
      # isa_unified.py build_unified_isa).
      CANONICAL_KAT = {
        0x00 => 'HALT', 0x01 => 'NOP', 0x18 => 'MOVI', 0x20 => 'ADD',
        0x40 => 'MOVI16', 0xD0 => 'DMA_CPY'
      }.freeze

      # Format G extended memory / MMIO / GPU block: table-defined in canonical
      # System B and interpreter-unimplemented, so a target must either own these
      # slots with the canonical names or say plainly that it does not.
      FORMAT_G_RANGE = (0xD0..0xDF).freeze

      class << self
        def run(target_table:, canonical:, declared: nil, target_name: 'target', legacy_declared: false)
          if target_table.nil?
            return [Result.not_run(TIER, 'target table available',
                                   'no pinned or live table captured for this target')]
          end

          out = []
          out.concat(internal_integrity(target_table))
          out.concat(declared_fidelity(target_table, declared)) if declared
          out.concat(canonical_relation(target_table, canonical, target_name, legacy_declared))
          out.concat(kat_slots(target_table, target_name, legacy_declared))
          out.concat(range_ownership(target_table, canonical, target_name, legacy_declared))
          out
        end

        private

        def internal_integrity(t)
          out = []
          cc = t.code_collisions
          if cc.empty?
            out << Result.passed(TIER, 'no code collisions', "#{t.entry_count} entries")
          else
            first = cc.first(6).map { |c, m| format('0x%02X(%s)', c, m.join('/')) }.join(' ')
            out << Result.failed(TIER, 'no code collisions', "#{cc.length} code(s) claimed twice: #{first}",
                                 { code_collisions: cc })
          end

          mc = t.mnemonic_collisions
          if mc.empty?
            out << Result.passed(TIER, 'name vs byte bijection',
                                 'every mnemonic owns exactly one byte and vice versa')
          else
            first = mc.first(6).map { |m, c| "#{m}(#{c.map { |x| format('0x%02X', x) }.join(',')})" }.join(' ')
            out << Result.failed(TIER, 'name vs byte bijection',
                                 "#{mc.length} mnemonic(s) claim more than one byte: #{first}",
                                 { mnemonic_collisions: mc })
          end

          bad = t.entries.reject { |e| (0..255).cover?(e.code) }
          if bad.empty?
            out << Result.passed(TIER, 'codes fit one byte', '0x00-0xFF range respected')
          else
            out << Result.failed(TIER, 'codes fit one byte', "#{bad.length} entries outside 0x00-0xFF")
          end

          top = t.entries.map(&:code).max || 0
          out << Result.passed(TIER, 'gap accounting',
                               "#{t.gaps.length} gap range(s), #{t.gap_count} unclaimed slot(s) up to #{hex(top)}",
                               { gaps: t.gaps.map { |a, b| [hex(a), hex(b)] } })
          out
        end

        def declared_fidelity(t, declared)
          d = ddiff(t, declared)
          if d[:renamed].empty? && d[:only_self].empty? && d[:only_other].empty?
            [Result.passed(TIER, "declared profile #{declared.profile} fidelity",
                           "#{d[:shared]} entries identical to the pinned #{declared.profile} table")]
          else
            [Result.failed(TIER, "declared profile #{declared.profile} fidelity",
                           "vs the #{declared.profile} table it claims: #{d[:renamed].length} renamed, " \
                           "#{d[:only_self].length} extra, #{d[:only_other].length} missing", evidence(d))]
          end
        end

        def canonical_relation(t, canonical, target_name, legacy_declared = false)
          if canonical.nil?
            return [Result.not_run(TIER, 'canonical System B relation', 'no canonical table loaded')]
          end

          d = ddiff(t, canonical)

          # A target that DECLARES the legacy profile is not being graded against
          # System B for naming: RECONCILIATION.md (PR #28) preserves System A
          # byte-for-byte behind isa="system_a". Divergence there is the ruling,
          # so it is recorded as by-design and asserted where it belongs - fidelity
          # to the pinned System A table. It is still enumerated, never hidden.
          if legacy_declared
            return [Result.passed(TIER, 'canonical System B relation (legacy mode, by design)',
                                  "#{target_name} declares the preserved legacy profile and differs from canonical " \
                                  "System B on #{d[:renamed].length} slot(s) with #{d[:only_other].length} canonical slot(s) absent - " \
                                  'by design per RECONCILIATION.md (PR #28); fidelity to the pinned legacy table is asserted separately',
                                  evidence(d))]
          end
          if d[:renamed].empty? && d[:only_other].empty?
            [Result.passed(TIER, 'canonical System B relation',
                           "claims #{d[:shared]} of the canonical #{canonical.entry_count} slots with canonical names")]
          else
            sample = d[:renamed].first(12).map do |r|
              { code: hex(r[:code]), target: r[:self], canonical: r[:other] }
            end
            detail = "#{target_name} disagrees with canonical System B on #{d[:renamed].length} slot(s) " \
                     "and is missing #{d[:only_other].length} canonical slot(s); first: " \
                     "#{sample.map { |s| "#{s[:code]} #{s[:target]}!=#{s[:canonical]}" }.join(', ')}"
            [Result.failed(TIER, 'canonical System B relation', detail,
                           evidence(d).merge(sample: sample))]
          end
        end

        def kat_slots(t, target_name, legacy_declared = false)
          bad = CANONICAL_KAT.reject { |code, mnem| t.entry_for(code)&.mnemonic == mnem }
          # The KAT slots are the canonical slots; a target that declares the
          # preserved legacy profile differs on all of them by design, and that is
          # recorded as such (with the byte-level detail) rather than as a failure.
          if legacy_declared && t.equal_table?(FluxConformance.tables['system_a'])
            return [Result.passed(TIER, 'canonical KAT slots (legacy mode, by design)',
                                  "the legacy table differs from the canonical KAT slots at #{bad.length}/6: " \
                                  "#{bad.map { |c, m| format('%s %s (canonical %s)', hex(c), t.entry_for(c)&.mnemonic || 'unclaimed', m) }.join('; ')} " \
                                  '- preserved legacy numbering per RECONCILIATION.md (PR #28)',
                                  { differences: bad.map { |c, m| { code: hex(c), legacy: t.entry_for(c)&.mnemonic, canonical: m } } })]
          end
          kat_text = 'HALT 0x00, NOP 0x01, MOVI 0x18, ADD 0x20, MOVI16 0x40, DMA_CPY 0xD0'
          if t.canonical? && bad.empty?
            [Result.passed(TIER, 'canonical KAT slots', "reference table asserts #{kat_text}")]
          elsif t.canonical?
            [Result.failed(TIER, 'canonical KAT slots', "the canonical table itself does not assert #{kat_text}")]
          else
            detail = bad.map { |code, mnem| "#{hex(code)} is #{t.entry_for(code)&.mnemonic || 'unclaimed'} in #{target_name}, canonical says #{mnem}" }.join('; ')
            [Result.failed(TIER, 'canonical KAT slots', detail,
                           { expected: CANONICAL_KAT.map { |c, m| [hex(c), m] },
                             actual: CANONICAL_KAT.map { |c, _| [hex(c), t.entry_for(c)&.mnemonic || 'unclaimed'] } })]
          end
        end

        def range_ownership(t, canonical, target_name, legacy_declared = false)
          claimed = FORMAT_G_RANGE.select { |c| t.entry_for(c) }
          canon = FORMAT_G_RANGE.to_h { |c| [c, canonical&.entry_for(c)&.mnemonic] }

          # The ruling records that System A defines NOTHING in 0xD0-0xDF (its table
          # tops out at 0xB8), and asserts it. For a legacy-declared target that is a
          # pass with a note, not a missing-range finding.
          if legacy_declared && claimed.empty?
            return [Result.passed(TIER, '0xD0-0xDF Format G ownership (legacy mode, by design)',
                                  'the legacy System A table defines nothing in 0xD0-0xDF, exactly as the ruling records ' \
                                  '(its table tops out at 0xB8); the canonical block is asserted on canonical targets',
                                  { claimed: [], canonical: canon.transform_keys { |k| hex(k) } })]
          end

          if claimed.empty?
            [Result.failed(TIER, '0xD0-0xDF Format G ownership',
                           "#{target_name} defines none of the 16 canonical Format G extended memory/MMIO/GPU slots " \
                           '(canonical: DMA_CPY 0xD0 .. GPU_SYNC 0xDE, RESERVED_DF 0xDF), so bytes in that range ' \
                           'cannot be named by this table',
                           { claimed: [], canonical: canon.transform_keys { |k| hex(k) } })]
          else
            mism = claimed.reject { |c| t.entry_for(c).mnemonic == canon[c] }
            if mism.empty? && claimed.length == FORMAT_G_RANGE.size
              [Result.passed(TIER, '0xD0-0xDF Format G ownership',
                             'all 16 slots claimed with canonical names',
                             { claimed: claimed.map { |c| hex(c) } })]
            else
              detail = "claims #{claimed.length}/16, #{mism.length} renamed: " \
                       "#{mism.first(6).map { |c| format('%s %s!=%s', hex(c), t.entry_for(c).mnemonic, canon[c]) }.join(', ')}"
              [Result.failed(TIER, '0xD0-0xDF Format G ownership', detail,
                             { claimed: claimed.map { |c| hex(c) }, canonical: canon.transform_keys { |k| hex(k) } })]
            end
          end
        end

        def ddiff(a, b)
          a.equal_table?(b) ? { shared: b.entry_count, only_self: [], only_other: [], renamed: [] } : a.diff(b)
        end

        def evidence(d)
          {
            shared: d[:shared],
            only_target: d[:only_self].map { |c| hex(c) },
            only_canonical: d[:only_other].map { |c| hex(c) },
            renamed: d[:renamed].map { |r| { code: hex(r[:code]), target: r[:self], canonical: r[:other] } }
          }
        end

        def hex(c)
          format('0x%02X', c)
        end
      end
    end
  end
end
