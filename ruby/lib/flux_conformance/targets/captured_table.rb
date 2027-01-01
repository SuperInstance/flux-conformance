# frozen_string_literal: true

module FluxConformance
  module Targets
    # Table-only targets built from the committed captures under data/targets/.
    #
    # These exist so a verdict's TABLE tiers are reproducible on a machine that has
    # neither the target's gem nor its repo installed: the deviation lists that make
    # the news are data, reviewed in a diff, re-hashed every run. When the real
    # implementation is also installed, the live adapter supplies the VM tiers too
    # and (for flux-asm / superinstance-flux-runtime) asserts the live table still
    # equals the capture - a published gem changing its table is itself a finding.
    module CapturedTable
      class << self
        # opts: name:, capture: (relative data path), dialect:, profile:,
        #       declared_profile:, version:, summary:, notes:
        def build(opts)
          manifest = FluxConformance::Manifest.instance(opts[:data_dir])
          path = manifest.data(*opts[:capture].split('/'))
          table = Table.load(path, name: File.basename(path, '.json'))
          Target.new(
            name: opts[:name],
            summary: opts[:summary],
            dialect: opts[:dialect],
            profile: opts[:profile],
            declared_profile: opts[:declared_profile],
            version: opts[:version],
            live: false,
            reason: opts[:reason] || 'table capture only (the implementation itself is not loaded)',
            table: table,
            table_source: 'pinned-capture',
            sp_contract: false,
            vm: nil,
            disassembler: nil,
            assembler: nil,
            notes: opts[:notes]
          )
        end
      end
    end
  end
end
