# frozen_string_literal: true

module FluxConformance
  module Targets
    # superinstance-flux-runtime - the FOURTH dialect, and this gem's flagship
    # witnessed negative.
    #
    # The published 1.0.0 gem (rubygems, 2026-05-04) carries a ~103-entry table that
    # is neither canonical System B, nor legacy System A, nor flux-asm's v3 table.
    # Its repo gemspec says 1.0.1, unpublished, so the published artifact and the
    # repo disagree about which table is current. Checked live when installed;
    # otherwise the pinned capture under data/targets/ carries the deviation list.
    module SuperinstanceRuntime
      NAME = 'superinstance-flux-runtime-1.0.0'
      CAPTURE = 'targets/superinstance_flux_runtime_1_0_0.json'

      class << self
        def build(opts = {})
          capture = begin
            Table.load(Manifest.instance(opts[:data_dir]).data(*CAPTURE.split('/')),
                       name: 'superinstance-flux-runtime-1.0.0-capture')
          rescue ManifestError
            nil
          end

          ok, detail = Targets.activate('superinstance-flux-runtime', '~> 1.0',
                                        'superinstance-flux-runtime')
          unless ok
            return CapturedTable.build(
              name: NAME,
              capture: CAPTURE,
              summary: 'the fourth FLUX dialect, published as a Ruby gem (table capture)',
              dialect: 'fourth dialect - matches neither System B, System A, nor flux-asm v3',
              profile: 'system_b',
              declared_profile: nil,
              version: '1.0.0',
              reason: "superinstance-flux-runtime not loadable here: #{detail}",
              notes: 'table/format tiers from the pinned capture; VM/decode/refusal need the gem'
            )
          end

          ops = ::Flux::OpcodeRegistry::OPCODE_CLASSES.map { |code, sym| { 'code' => code, 'mnemonic' => sym.to_s } }
                 .sort_by { |o| o['code'] }
          table = Table.from_h({ 'profile' => 'superinstance_1_0_0',
                                 'canonical' => false,
                                 'status' => "live table read from the installed superinstance-flux-runtime #{::Flux::VERSION}",
                                 'ops' => ops }, name: NAME)

          vm = lambda do |bytes|
            obj = ::Flux::FluxVM.new
            obj.load(bytes)
            begin
              obj.run(max_cycles: 100_000)
              state_from_sif(obj)
            rescue StandardError => e
              state_from_sif(obj, error: Targets.normalize_error(e))
            end
          end

          dis = lambda do |bytes|
            out = ::Flux::Disassembler.new.disassemble(bytes)
            line = out.is_a?(Array) ? out.first.to_s : out.to_s
            { mnemonic: Targets.mnemonic_from_line(line) }
          end

          asm = lambda do |source|
            ::Flux::Assembler.new.assemble(source)
          end

          drift = capture && !table.equal_table?(capture)
          Target.new(
            name: NAME,
            summary: 'the fourth FLUX dialect as published (103-entry table, repo gemspec says 1.0.1 unpublished)',
            dialect: 'fourth dialect - matches neither System B, System A, nor flux-asm v3',
            profile: 'system_b',
            declared_profile: nil,
            # Read the version from the activated spec, never from Flux::VERSION:
            # both flux-asm and this gem define that constant, and a collision would
            # silently report the wrong artifact's version in a receipt.
            version: (Gem.loaded_specs['superinstance-flux-runtime']&.version.to_s || ::Flux::VERSION),
            live: true,
            reason: nil,
            table: table,
            table_source: 'live',
            sp_contract: false,
            vm: vm,
            disassembler: dis,
            assembler: asm,
            notes: [
              'no pinned profile is its own: it claims no conformance profile, so only the canonical comparison applies',
              'fp bank is 16 wide vs the canonical 32; flags are an opaque int, so named-flag parity is not asserted',
              drift ? 'WARNING: the installed gem\'s live table no longer matches the pinned capture' : nil
            ].compact.join(' | ')
          )
        end

        def state_from_sif(obj, error: nil)
          {
            'gp' => obj.gp.to_a,
            'fp' => obj.fp.to_a,
            'flags' => {},
            'halted' => obj.state.to_s == 'halted',
            'pc' => obj.pc,
            'sp' => obj.sp,
            'cycles' => (obj.stats[:cycles] rescue nil),
            'error' => error
          }
        end

      end
      Targets.register(NAME, SuperinstanceRuntime)
    end
  end
end
