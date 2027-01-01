# frozen_string_literal: true

module FluxConformance
  module Checks
    # Tier A: the arbiter's own honesty checks, run before any target is judged.
    #
    # This is the answer to "is it a mirror?": the gem re-derives the canonical
    # bytes for every probe program from its pinned tables with its OWN encoder,
    # runs them through its OWN VM, and demands that both agree with the goldens the
    # Python oracle recorded at build time. Three independent products of the same
    # rules must match: pinned bytes, this VM's state, the oracle's state.
    #
    # If any of these fail, the run refuses to hand out verdicts about other people's
    # implementations - a self-disagreement is reported as SELF_DISAGREEMENT.
    module SelfTest
      TIER = 'arbiter-self'

      class << self
        def run(profile: 'system_b', data_dir: nil)
          manifest = Manifest.instance(data_dir)
          out = []
          goldens = begin
            Goldens.load(manifest.data('goldens', "#{profile}_probes.json"))
          rescue ManifestError, JSON::ParserError => e
            return [Result.failed(TIER, 'goldens loadable', e.message)]
          end

          encoder = Encoder.new(FluxConformance.tables.fetch(profile))
          probes = Probes.by_profile(profile)

          drift = []
          probes.each do |probe|
            next unless goldens.record(probe.id)

            mine = encoder.encode(probe.program)
            theirs = goldens.bytes_for(probe.id)
            next if mine == theirs

            drift << { probe: probe.id, encoder: hex(mine), golden: hex(theirs) }
          end
          if drift.empty?
            out << Result.passed(TIER, 'canonical probe bytes reproduce from the pinned table',
                                 "#{probes.length} probe program(s) encode byte-identically to the committed fixture",
                                 { profile: profile, probes: probes.length })
          else
            out << Result.failed(TIER, 'canonical probe bytes reproduce from the pinned table',
                                 "#{drift.length} probe(s) no longer encode to the committed bytes: " \
                                 "#{drift.map { |d| d[:probe] }.join(', ')}", { drift: drift })
          end

          vm_mismatch = []
          probes.each do |probe|
            rec = goldens.record(probe.id)
            next if rec.nil?

            state = run_probe(profile, goldens.bytes_for(probe.id))
            issues, _cov = Goldens.compare(goldens.expectation(probe.id), state, assert_sp: probe.assert_sp)
            vm_mismatch << { probe: probe.id, issues: issues } unless issues.empty?
          end
          if vm_mismatch.empty?
            out << Result.passed(TIER, 'arbiter VM reproduces the committed goldens',
                                 "#{probes.length - vm_mismatch.length}/#{probes.length} probe state(s) identical to the oracle-recorded expectation, computed here in Ruby with no Python involved",
                                 { profile: profile })
          else
            out << Result.failed(TIER, 'arbiter VM reproduces the committed goldens',
                                 "SELF_DISAGREEMENT on #{vm_mismatch.length} probe(s): " \
                                 "#{vm_mismatch.map { |m| "#{m[:probe]}: #{m[:issues].first(2).join('; ')}" }.join(' | ')}",
                                 { mismatches: vm_mismatch })
          end

          stale = []
          probes.each do |probe|
            rec = goldens.record(probe.id)
            next if rec.nil? || rec['arbiter'].nil?

            mine = run_probe(profile, goldens.bytes_for(probe.id))
            issues, _cov = Goldens.compare(rec['arbiter'], mine, assert_sp: probe.assert_sp)
            stale << probe.id unless issues.empty?
          end
          if stale.empty?
            out << Result.passed(TIER, 'recorded arbiter block still current',
                                 'the arbiter states committed inside the goldens file match this build')
          else
            out << Result.failed(TIER, 'recorded arbiter block still current',
                                 "the committed arbiter block differs from this build for: #{stale.join(', ')} (regenerate goldens)")
          end
          out
        end

        def run_probe(profile, bytes)
          v = VM.new(FluxConformance.tables.fetch(profile))
          v.load(bytes)
          v.run
          v.state_hash
        rescue VMError, DivisionByZeroError, MemoryAccessError => e
          v.state_hash(error: "#{e.class.name.split('::').last}: #{e.message}")
        end

        def hex(b)
          b.bytes.map { |x| format('%02X', x) }.join(' ')
        end
      end
    end
  end
end
