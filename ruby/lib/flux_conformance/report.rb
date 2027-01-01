# frozen_string_literal: true

require 'json'

module FluxConformance
  # One target, one run, one verdict.
  #
  # Verdicts are deliberately narrow. A verdict says: these tiers, on these
  # assertions, passed or did not. It never says "this implementation is
  # conformed" in the general sense - see README ("what a verdict does and does not
  # mean") for the uncovered surface. Tiers that could not run are listed as
  # not_run with their reason; they never inflate a PASS into a full pass.
  class Report
    TIERS = %w[data-integrity arbiter-self tables formats decode behavior refusal fixtures].freeze

    attr_reader :target, :results, :profile

    class << self
      # opts: :data_dir, :fluxrt, :tiers, :skip_self_test
      def run(target:, profile: FluxConformance::CANONICAL_PROFILE, tiers: nil, data_dir: nil, **opts)
        manifest = Manifest.instance(data_dir)
        tgt = Targets.build(target.to_s, opts.merge(data_dir: data_dir))
        profile ||= tgt.profile
        new(target: tgt, profile: profile, manifest: manifest, tiers: tiers, data_dir: data_dir, **opts).tap(&:execute)
      end
    end

    def initialize(target:, profile:, manifest:, tiers: nil, data_dir: nil, skip_self_test: false, **opts)
      @target = target
      @profile = profile
      @manifest = manifest
      @data_dir = data_dir
      @only = tiers && Array(tiers)
      @skip_self_test = skip_self_test
      @opts = opts
      @results = []
    end

    def execute
      add(:data_integrity) { Checks::DataIntegrity.run(@manifest) }
      add(:self_test) { Checks::SelfTest.run(profile: self_test_profile, data_dir: @data_dir) }
      add(:tables) do
        declared = @target.declared_profile && FluxConformance.tables[@target.declared_profile]
        # Skip the fidelity check when the declared table IS the table under test
        # (comparing a file with itself would be a self-graded pass).
        declared = nil if declared && @target.table && declared.equal?(@target.table)
        Checks::Tables.run(target_table: @target.table,
                           canonical: FluxConformance.canonical_table,
                           declared: declared,
                           target_name: @target.name,
                           legacy_declared: legacy_declared?)
      end
      add(:formats) do
        Checks::Formats.run(canonical: FluxConformance.canonical_table,
                            target_table: @target.table, target_name: @target.name)
      end
      add(:decode) do
        encoder = Encoder.new(FluxConformance.canonical_table)
        Checks::Decode.run(target: @target, encoder: encoder, canonical: FluxConformance.canonical_table)
      end
      add(:behavior) do
        goldens = load_goldens(@target.profile)
        Checks::Behavior.run(target: @target, profile: @target.profile, goldens: goldens)
      end
      add(:refusal) do
        Checks::Refusal.run(target: @target, canonical: FluxConformance.canonical_table,
                            names_required: !legacy_declared?)
      end
      add(:fixtures) { Checks::Fixtures.run(target: @target, data_dir: @data_dir) }
      self
    end

    def add(tier)
      key = tier.to_s
      return if @only && !@only.include?(key)

      out = begin
        yield
      rescue TargetUnavailable => e
        [Result.not_run(key, 'tier runnable', e.message)]
      rescue Error, ManifestError => e
        [Result.failed(key, 'tier runnable', "#{e.class}: #{e.message}")]
      end
      @results.concat(out)
    end

    # The ruling preserves legacy System A behind isa="system_a": a target that
    # DECLARES that profile is graded on fidelity to it, and its divergence from
    # canonical System B is by design (still enumerated, never hidden).
    def legacy_declared?
      @target.declared_profile == 'system_a'
    end

    def self_test_profile
      %w[system_b system_a].include?(@target.profile) ? @target.profile : 'system_b'
    end

    def load_goldens(profile)
      Goldens.load(@manifest.data('goldens', "#{profile}_probes.json"))
    rescue ManifestError
      nil
    end

    def by_tier
      @results.group_by(&:tier)
    end

    def failures
      @results.select { |r| r.pass == false }
    end

    def not_runs
      @results.select(&:not_run?)
    end

    def passes
      @results.select { |r| r.pass == true }
    end

    def self_disagreement?
      by_tier.fetch('arbiter-self', []).any? { |r| r.pass == false }
    end

    # PASS            - every applicable assertion held
    # PASS-PARTIAL    - nothing failed, but some tiers could not run here
    # FAIL            - at least one assertion failed (deviations enumerated)
    # SELF_DISAGREEMENT - the arbiter disagrees with its own committed goldens, so
    #                     no verdict about anyone else is trustworthy
    def verdict
      return 'SELF_DISAGREEMENT' if self_disagreement?
      return 'FAIL' unless failures.empty?
      return 'PASS-PARTIAL' unless not_runs.empty?

      'PASS'
    end

    def counts
      { pass: passes.length, fail: failures.length, not_run: not_runs.length }
    end

    # The headline deviation count against canonical System B, for the matrix.
    def canonical_deviations
      r = @results.find { |x| x.name == 'canonical System B relation' }
      ev = r&.evidence
      return nil if ev.nil? || ev[:renamed].nil?

      { renamed: ev[:renamed].length, missing: ev[:only_canonical].length, extra: ev[:only_target].length }
    end

    def to_h(include_results: true)
      h = {
        target: @target.to_h,
        profile: @profile,
        verdict: verdict,
        counts: counts,
        tiers: by_tier.transform_values { |rs| rs.map(&:to_h).size },
        failures: failures.map(&:to_h),
        not_run: not_runs.map { |r| { tier: r.tier, name: r.name, reason: r.detail } }
      }
      h[:canonical_deviations] = canonical_deviations if canonical_deviations
      h[:results] = @results.map(&:to_h) if include_results
      h
    end

    # Deterministic text form: used by tests and by the committed receipts, so it
    # carries no timestamp.
    def to_s
      lines = []
      lines << "#{'=' * 72}"
      lines << "target  #{@target.name}  (#{@target.dialect})"
      lines << "profile #{@target.profile}  declared: #{@target.declared_profile || 'none'}  " \
               "version: #{@target.version || 'unknown'}  live: #{@target.live?}"
      lines << "summary #{@target.summary}"
      lines << "notes   #{@target.notes}" if @target.notes
      lines << "reason  #{@target.reason}" if @target.reason
      lines << "verdict #{verdict}  (#{counts[:pass]} pass, #{counts[:fail]} fail, #{counts[:not_run]} not_run)"
      by_tier.each do |tier, rs|
        lines << ""
        lines << "[#{tier}]"
        rs.each do |r|
          mark = r.pass.nil? ? '-' : (r.pass ? 'PASS' : 'FAIL')
          lines << "  #{mark.ljust(4)} #{r.name}"
          lines << "       #{r.detail}" if r.detail && !r.detail.empty?
        end
      end
      lines.join("\n")
    end
  end
end
