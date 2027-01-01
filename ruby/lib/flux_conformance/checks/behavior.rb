# frozen_string_literal: true

module FluxConformance
  module Checks
    # Tier 4: behaviour. Canonical bytes (encoded by the arbiter, never by the
    # target) go into the target's VM; the resulting register bank, flags and halt
    # must match the expectation the arbiter computed from its own tables and
    # cross-validated against the oracle at build time.
    #
    # What is asserted: gp/fp parity over the banks the target exposes, every named
    # condition flag the target exposes, halt parity, and "no error where the golden
    # expects none". SP parity is asserted only for targets whose model declares SP
    # parity as part of its contract (see Target#sp_contract). Coverage is recorded
    # in the evidence so a VM with a 16-wide float bank is visibly checking less
    # than one with 32.
    module Behavior
      TIER = 'behavior'

      class << self
        def run(target:, profile:, goldens:, encoder: nil)
          probes = Probes.by_profile(profile)
          if goldens.nil?
            return [Result.not_run(TIER, 'goldens available', "no committed goldens for profile #{profile}")]
          end
          if target.vm.nil?
            return [Result.not_run(TIER, 'probe execution',
                                   "#{target.name} exposes no VM the adapter can drive (#{target.reason || 'table-only target'})")]
          end

          out = []
          failures = []
          probes.each do |probe|
            gold = goldens.record(probe.id)
            if gold.nil?
              out << Result.not_run(TIER, "probe #{probe.id}", 'no committed golden for this probe')
              next
            end

            bytes = goldens.bytes_for(probe.id)
            state = begin
              target.vm.call(bytes)
            rescue TargetUnavailable => e
              nil
            rescue StandardError => e
              { 'error' => Targets.normalize_error(e) }
            end
            if state.nil?
              out << Result.not_run(TIER, "probe #{probe.id}", "#{target.name} could not execute the probe")
              next
            end

            issues, coverage = Goldens.compare(goldens.expectation(probe.id), state,
                                               assert_sp: target.sp_contract && probe.assert_sp)
            evidence = {
              intent: probe.intent,
              bytes: gold['bytes_hex'],
              coverage: coverage,
              actual: { 'gp' => state['gp'], 'halted' => state['halted'], 'error' => state['error'],
                        'flags' => state['flags'] }
            }
            if issues.empty?
              out << Result.passed(TIER, "probe #{probe.id} #{probe.title}",
                                   "#{probe.title}: #{coverage['gp']} gp / #{coverage['fp']} fp / " \
                                   "flags #{coverage['flags'].join('+').empty? ? 'none exposed' : coverage['flags'].join('+')}, halt parity, no error",
                                   evidence)
            else
              failures << probe.id
              out << Result.failed(TIER, "probe #{probe.id} #{probe.title}",
                                   "#{probe.title}: #{issues.first(4).join('; ')}", evidence)
            end
          end
          unless failures.empty?
            out << Result.failed(TIER, 'probe summary',
                                 "#{failures.length}/#{probes.length} canonical probe(s) misexecute on #{target.name}: #{failures.join(', ')}",
                                 { failing: failures })
          end
          out
        end
      end
    end
  end
end
