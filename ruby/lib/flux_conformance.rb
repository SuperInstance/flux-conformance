# frozen_string_literal: true

require_relative 'flux_conformance/version'
require_relative 'flux_conformance/errors'
require_relative 'flux_conformance/manifest'
require_relative 'flux_conformance/tables'
require_relative 'flux_conformance/encoder'
require_relative 'flux_conformance/decoder'
require_relative 'flux_conformance/vm'
require_relative 'flux_conformance/probes'
require_relative 'flux_conformance/goldens'
require_relative 'flux_conformance/checks/result'
require_relative 'flux_conformance/checks/data_integrity'
require_relative 'flux_conformance/checks/tables'
require_relative 'flux_conformance/checks/formats'
require_relative 'flux_conformance/checks/decode'
require_relative 'flux_conformance/checks/self_test'
require_relative 'flux_conformance/checks/behavior'
require_relative 'flux_conformance/checks/refusal'
require_relative 'flux_conformance/checks/fixtures'
require_relative 'flux_conformance/targets/base'
require_relative 'flux_conformance/targets/arbiter'
require_relative 'flux_conformance/targets/captured_table'
require_relative 'flux_conformance/targets/flux_asm'
require_relative 'flux_conformance/targets/superinstance_runtime'
require_relative 'flux_conformance/targets/python_runtime'
require_relative 'flux_conformance/report'
require_relative 'flux_conformance/verdicts'
require_relative 'flux_conformance/cli'

# Neutral third implementation: the arbiter for FLUX ISA dialect conformance.
#
# The FLUX ecosystem currently ships four mutually incompatible opcode tables
# (flux-runtime System B canonical, flux-runtime System A legacy, the table
# flux-asm 0.1.0 published as "v3", and the table superinstance-flux-runtime
# 1.0.0 published). This gem pins those tables as data and asserts conformance
# independently: its own encoder, its own VM, its own probes, its own
# expectations. Python is used at BUILD time to cross-validate the committed
# goldens; nothing here shells out to Python to decide a verdict.
module FluxConformance
  # Canonical profile: flux-runtime docs/RECONCILIATION.md (PR #28, COMPLETE) -
  # "System B (unified) is now the default; System A preserved."
  CANONICAL_PROFILE = 'system_b'

  PROFILES = {
    'system_b' => { file: 'tables/system_b.json', canonical: true },
    'system_a' => { file: 'tables/system_a.json', canonical: false },
    'v3_legacy' => { file: 'tables/v3_legacy.json', canonical: false }
  }.freeze

  class << self
    # Library API ------------------------------------------------------------

    # Run every applicable conformance tier for one target. Returns a Report.
    def check(target:, profile: CANONICAL_PROFILE, tiers: nil, data_dir: nil)
      Report.run(target: target, profile: profile, tiers: tiers, data_dir: data_dir)
    end

    # Run for several targets. Returns {target_name => Report}.
    def check_all(targets:, profile: CANONICAL_PROFILE, tiers: nil, data_dir: nil)
      Array(targets).to_h { |t| [t, check(target: t, profile: profile, tiers: tiers, data_dir: data_dir)] }
    end

    def targets
      Targets::REGISTRY.keys
    end

    def tables
      @tables ||= PROFILES.to_h do |name, spec|
        [name, Table.load(Manifest.instance.data(*spec[:file].split('/')), name: name)]
      end
    end

    def canonical_table
      tables.fetch(CANONICAL_PROFILE)
    end

    def encoder(profile = CANONICAL_PROFILE)
      Encoder.new(tables.fetch(profile))
    end

    def new_vm(profile = CANONICAL_PROFILE)
      VM.new(tables.fetch(profile))
    end

    def goldens
      @goldens ||= Goldens.load(Manifest.instance.data('goldens', "#{CANONICAL_PROFILE}_probes.json"))
    end

    # Drop memoized data (used by tests that point at an alternate data dir).
    def reset!
      @tables = nil
      @goldens = nil
      Manifest.reset!
    end
  end
end
