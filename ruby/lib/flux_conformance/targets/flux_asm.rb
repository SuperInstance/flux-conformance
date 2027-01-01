# frozen_string_literal: true

module FluxConformance
  module Targets
    # SuperInstance/flux-asm-ruby - the gem that started the dialect problem
    # (0.1.0 shipped a third numbering as "v3") and then fixed forward (0.2.0 ships
    # canonical System B as its default profile).
    #
    # Both versions are checked as separate targets, because the point of this gem
    # is that 0.1.0 still exists on rubygems and its bytes are still circulating.
    module FluxAsm
      CAPTURE = {
        'flux-asm-0.2.0' => 'targets/flux_asm_0_2_0_system_b.json',
        'flux-asm-0.1.0' => 'targets/flux_asm_0_1_0.json'
      }.freeze

      class << self
        def build(opts = {})
          name = opts[:name] || 'flux-asm-0.2.0'
          version = name.split('-').last
          v3 = name == 'flux-asm-0.1.0'
          profile = v3 ? 'v3_legacy' : 'system_b'

          ok, detail = Targets.activate('flux-asm', version, 'flux-asm')
          capture = capture_table(name, profile, opts)
          unless ok
            captured = CapturedTable.build(
              name: name,
              capture: CAPTURE.fetch(name),
              summary: "flux-asm #{version} (table capture; live load failed: #{detail})",
              dialect: v3 ? 'v3_legacy (NON-canonical third dialect)' : 'system_b (canonical profile)',
              profile: profile,
              declared_profile: profile,
              version: version,
              reason: "flux-asm #{version} not loadable here: #{detail}",
              notes: 'table/format tiers only; VM, decode and refusal tiers need the gem'
            )
            return captured
          end

          # Flux::VERSION must be the version we asked for - activating 0.1.0 while
          # reporting 0.2.0 would be a verdict forgery.
          active = Gem.loaded_specs['flux-asm']
          unless active && active.version.to_s == version
            return CapturedTable.build(
              name: name,
              capture: CAPTURE.fetch(name),
              summary: "flux-asm #{version} (table capture; activated #{Gem.loaded_specs['flux-asm']&.version})",
              dialect: v3 ? 'v3_legacy (NON-canonical third dialect)' : 'system_b (canonical profile)',
              profile: profile,
              declared_profile: profile,
              version: Gem.loaded_specs['flux-asm']&.version.to_s,
              reason: "only one flux-asm version can be active per process; got #{Gem.loaded_specs['flux-asm']&.version}",
              notes: 'run this target in its own process (flux-conformance check does that for --all)'
            )
          end

          table = live_table(v3, profile, name)
          isa = profile.to_sym
          table_check = capture && table.equal_table?(capture)

          # 0.2.0 takes isa:; the published 0.1.0 predates profiles and its
          # constructors take NO arguments. Passing a kwarg to 0.1.0 raised
          # ArgumentError, which the checks then recorded as if it were the
          # target's own behaviour - a verdict must never be about the adapter.
          multi = ::Flux.const_defined?(:ISA_PROFILES)
          vm = lambda do |bytes|
            obj = multi ? ::Flux::VM.new(isa: isa) : ::Flux::VM.new
            obj.load(bytes)
            begin
              obj.run
              state_from_fa(obj)
            rescue StandardError => e
              state_from_fa(obj, error: Targets.normalize_error(e))
            end
          end

          dis = lambda do |bytes|
            out = (multi ? ::Flux::Disassembler.new(isa: isa) : ::Flux::Disassembler.new).disassemble(bytes)
            line = out.is_a?(Array) ? out.first.to_s : out.to_s
            { mnemonic: Targets.mnemonic_from_line(line) }
          end

          asm = lambda do |source|
            out = (multi ? ::Flux::Assembler.new(isa: isa) : ::Flux::Assembler.new).assemble(source)
            out.is_a?(Array) ? out.first : out
          end

          Target.new(
            name: name,
            summary: "flux-asm #{version} - #{v3 ? 'the non-canonical v3 dialect as published' : 'canonical System B profile, generated from the same oracle dumps'}",
            dialect: v3 ? 'v3_legacy (NON-canonical third dialect, 36 entries)' : 'system_b (canonical profile, 256 entries)',
            profile: profile,
            declared_profile: profile,
            version: (active&.version.to_s || ::Flux::VERSION),
            live: true,
            reason: nil,
            table: table,
            table_source: 'live',
            sp_contract: true,
            vm: vm,
            disassembler: dis,
            assembler: asm,
            notes: [
              v3 ? '0.1.0 is NOT yanked; its bytes still circulate - this target exists to keep that visible' : '0.2.0 default profile is :system_b per its CORRECTION',
              table_check == false ? 'WARNING: the installed gem\'s live table no longer matches the pinned capture' : nil
            ].compact.join(' | ')
          )
        end

        # 0.1.0 exposes Flux::OPCODES; 0.2.0 exposes Flux::ISA_PROFILES per profile.
        def live_table(v3, profile, name)
          ops =
            if ::Flux.const_defined?(:ISA_PROFILES)
              ::Flux::ISA_PROFILES.fetch(profile.to_sym)[:ops].map do |code, (mnem, cat, fmt)|
                { 'code' => code, 'mnemonic' => mnem, 'format' => fmt, 'category' => cat }
              end
            else
              ::Flux::OPCODES.map do |code, (mnem, cat, fmt)|
                { 'code' => code, 'mnemonic' => mnem, 'format' => fmt, 'category' => cat }
              end
            end
          Table.from_h({ 'profile' => profile,
                         'canonical' => profile == 'system_b',
                         'status' => "live table read from the installed flux-asm (#{name})",
                         'ops' => ops.sort_by { |o| o['code'] } }, name: name)
        end

        def capture_table(name, profile, opts)
          rel = CAPTURE[name] or return nil

          Table.load(Manifest.instance(opts[:data_dir]).data(*rel.split('/')),
                     name: "#{name}-capture")
        rescue ManifestError
          nil
        end

        # Read only what this version actually exposes. 0.2.0 has flag_zero /
        # flag_sign; the published 0.1.0 has neither, and calling them raised
        # NoMethodError inside the adapter, which then looked like the target's own
        # error. Absent fields are omitted, and Goldens.compare records the coverage
        # it achieved rather than pretending to have checked them.
        def state_from_fa(obj, error: nil)
          gp = obj.respond_to?(:gp) ? obj.gp.to_a : []
          flags = {}
          flags['zero'] = obj.flag_zero if obj.respond_to?(:flag_zero)
          flags['sign'] = obj.flag_sign if obj.respond_to?(:flag_sign)
          {
            'gp' => gp,
            'fp' => (obj.respond_to?(:fp) ? obj.fp.to_a : []),
            'flags' => flags,
            'halted' => obj.respond_to?(:halted?) ? obj.halted? : nil,
            'pc' => obj.respond_to?(:pc) ? obj.pc : nil,
            'sp' => gp[11],
            'cycles' => nil,
            'error' => error
          }
        end

      end
      Targets.register('flux-asm-0.2.0', FluxAsm)
      Targets.register('flux-asm-0.1.0', FluxAsm)
    end
  end
end
