# frozen_string_literal: true

module FluxConformance
  module Checks
    # Tier 6: committed harm fixtures - the harm evidence this gem exists because of.
    #
    # data/fixtures/v3_harm.json holds the twelve bytes flux-asm 0.1.0 emitted for
    # "MOVI R0,5 / IAdd R0,R0,R0 / RET" (it computes 10 on its own VM). On a
    # canonical VM those same bytes are FSUB / NOP / HALT: the program halts with
    # every register zero and NO error raised. That is the whole dialect problem in
    # one receipt, so it ships as data and is re-witnessed on every target with a VM.
    #
    # Assertions come from the fixture's per-dialect expectations, so the same
    # fixture proves two different things: canonical VMs silently misexecute, and
    # v3-dialect VMs compute the value their author intended.
    module Fixtures
      TIER = 'fixtures'

      class << self
        def run(target:, data_dir: nil)
          manifest = Manifest.instance(data_dir)
          path = manifest.data('fixtures', 'v3_harm.json')
          unless File.file?(path)
            return [Result.not_run(TIER, 'v3 harm fixture', 'data/fixtures/v3_harm.json is missing')]
          end

          doc = JSON.parse(File.read(path))
          bytes = [doc['bytes_hex'].gsub(/\s+/, '')].pack('H*')
          # The fixture asserts something only where the assertion means something:
          # a canonical-profile target must silently misexecute these bytes, and the
          # v3 dialect must still compute its author's 10. A target that declares no
          # pinned profile (a fourth dialect of its own) is witnessed, not graded.
          declares = target.declared_profile.to_s
          expected = if %w[system_b v3_legacy].include?(declares)
                       doc.dig('expectations', declares)
                     end
          if target.vm.nil?
            return [Result.not_run(TIER, 'v3 harm fixture',
                                   "#{target.name} exposes no VM, so the harm bytes cannot be re-witnessed here")]
          end
          if expected.nil?
            state = begin
              target.vm.call(bytes)
            rescue StandardError => e
              { 'error' => Targets.normalize_error(e) }
            end
            return [Result.not_run(TIER, 'v3 harm fixture',
                                   "#{target.name} declares no pinned profile, so the fixture has no expectation to assert; " \
                                   'outcome witnessed below',
                                   { bytes: doc['bytes_hex'], intent: doc['intent'],
                                     observed: { 'gp' => state['gp'], 'halted' => state['halted'], 'error' => state['error'] } })]
          end

          state = begin
            target.vm.call(bytes)
          rescue StandardError => e
            { 'error' => Targets.normalize_error(e) }
          end
          evidence = {
            bytes: doc['bytes_hex'],
            intent: doc['intent'],
            origin: doc['origin'],
            observed: { 'gp' => state['gp'], 'halted' => state['halted'], 'error' => state['error'],
                        'cycles' => state['cycles'] }
          }
          issues = []
          issues << "halted expected #{expected['halted']}, got #{state['halted'].inspect}" unless expected['halted'].nil? || state['halted'] == expected['halted']
          issues << "error expected #{expected['error'].inspect}, got #{state['error'].inspect}" unless state['error'] == expected['error']
          if expected['gp_all_zero'] || expected['gp_zero_except_sp']
            # R11 is the canonical VM's stack-pointer alias (initial = memory_size),
            # so "silent misexecution" means: every register zero except that alias.
            nz = Array(state['gp']).each_with_index.reject { |v, i| v.to_i.zero? || i == 11 }.map { |_v, i| i }
            sp_bad = expected['gp_zero_except_sp'] && Array(state['gp'])[11] != 65_536
            issues << "expected every gp register zero (except the R11 stack-pointer alias), nonzero at #{nz.join(',')}" unless nz.empty?
            issues << "expected gp[11] (SP alias) to still hold its base 65536, got #{Array(state['gp'])[11].inspect}" if sp_bad
          end
          if expected['gp']
            expected['gp'].each do |k, v|
              got = Array(state['gp'])[k.to_i]
              issues << "gp[#{k}] expected #{v}, got #{got.inspect}" unless got == v
            end
          end
          if issues.empty?
            [Result.passed(TIER, 'v3 harm fixture witness',
                           outcome_text(doc, state, expected), evidence)]
          else
            [Result.failed(TIER, 'v3 harm fixture witness', issues.join('; '), evidence)]
          end
        end

        def outcome_text(doc, state, expected)
          if expected['gp_all_zero'] || expected['gp_zero_except_sp']
            'canonical VM: the v3 bytes halt with every register zero (except the R11 SP alias), no error raised - silent misexecution, re-witnessed'
          else
            "v3-dialect VM computes gp[0]=#{Array(state['gp'])[0]} for the same bytes - the dialect split, re-witnessed"
          end
        end
      end
    end
  end
end
