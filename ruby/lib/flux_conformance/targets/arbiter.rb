# frozen_string_literal: true

module FluxConformance
  module Targets
    # The arbiter itself: the pinned canonical tables plus this gem's own encoder,
    # decoder and VM. Checking the arbiter against the committed goldens is what
    # proves the independence claim is real - it is a third implementation, and it
    # has to agree with the oracle's recorded results on its own bytes.
    module Arbiter
      NAME = 'arbiter-self'

      class << self
        def build(opts = {})
          table = FluxConformance.canonical_table
          encoder = FluxConformance.encoder
          decoder = Decoder.new(table)

          vm = lambda do |bytes|
            v = VM.new(table)
            v.load(bytes)
            begin
              v.run
              v.state_hash
            rescue VMError, DivisionByZeroError, MemoryAccessError => e
              v.state_hash(error: Targets.normalize_error(e))
            end
          end

          dis = lambda do |bytes|
            r = decoder.decode_first(bytes)
            { mnemonic: r.mnemonic, size: r.size, defined: r.defined }
          end

          asm = lambda do |_source|
            raise TargetUnavailable, 'the arbiter has no text assembler by design: its canonical bytes come from Encoder over the pinned table'
          end

          Target.new(
            name: NAME,
            summary: "flux-conformance #{FluxConformance::VERSION} - pinned canonical tables + this gem's own encoder/VM (the third implementation)",
            dialect: 'system_b (canonical, per flux-runtime RECONCILIATION PR #28)',
            profile: 'system_b',
            declared_profile: 'system_b',
            version: FluxConformance::VERSION,
            live: true,
            reason: nil,
            table: table,
            table_source: 'pinned-capture',
            sp_contract: true,
            vm: vm,
            disassembler: dis,
            assembler: asm,
            notes: 'self-check target: proves the arbiter reproduces the committed goldens from its own tables'
          )
        end

      end
      Targets.register(NAME, Arbiter)
    end
  end
end
