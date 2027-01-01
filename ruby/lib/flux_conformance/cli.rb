# frozen_string_literal: true

require 'json'
require 'optparse'
require 'rbconfig'

module FluxConformance
  # `flux-conformance` - the arbiter's command line.
  #
  #   check     run every applicable tier against one target or all of them
  #   targets   what can be checked here, and what will be table-only
  #   verdicts  the committed verdict receipts (optionally re-verify them)
  #   tables    inspect a pinned table (all, or one slot)
  #   decode    name the instructions in a byte string, per a pinned profile
  #   selftest  the arbiter against its own goldens (no targets involved)
  module CLI
    EXIT_OK = 0
    EXIT_FAIL = 1
    EXIT_USAGE = 2

    ALL_TARGETS = %w[
      arbiter-self
      flux-runtime
      flux-runtime-system-a
      flux-asm-0.2.0
      flux-asm-0.1.0
      superinstance-flux-runtime-1.0.0
    ].freeze

    class << self
      def run(argv)
        argv = argv.dup
        cmd = argv.shift
        case cmd
        when nil, '-h', '--help', 'help' then usage; EXIT_OK
        when 'version', '--version' then puts FluxConformance::VERSION; EXIT_OK
        when 'check' then begin
          command_check(argv)
        rescue FluxConformance::Error => e
          warn "flux-conformance: #{e.message}"
          EXIT_USAGE
        end
        when 'targets' then command_targets(argv)
        when 'verdicts' then command_verdicts(argv)
        when 'tables' then command_tables(argv)
        when 'decode' then command_decode(argv)
        when 'selftest' then command_selftest(argv)
        else
          warn "unknown command #{cmd.inspect}"
          usage
          EXIT_USAGE
        end
      end

      def usage
        puts <<~TEXT
          flux-conformance #{FluxConformance::VERSION} - neutral arbiter for FLUX ISA dialect conformance

          Usage:
            flux-conformance check [--target NAME | --all] [--tier T]... [--profile P] [--json]
            flux-conformance targets [--json]
            flux-conformance verdicts [--verify] [--json]
            flux-conformance tables [--profile system_b|system_a|v3_legacy] [--code 0x20]
            flux-conformance decode "18 01 03 20 03 01 02 00" [--profile P]
            flux-conformance selftest [--profile P] [--json]

          Targets:#{ALL_TARGETS.map { |t| "\n            #{t}" }.join}

          Tiers: #{Report::TIERS.join(', ')}

          Exit status: 0 nothing failed, 1 a conformance assertion failed (or the
          arbiter disagrees with its own goldens), 2 usage error.

          Every verdict rests on data/ (pinned tables, goldens, fixtures) and re-hashes
          those files before asserting. Expectations are computed by this gem from its
          own tables; the Python oracle was used at build time only, to cross-validate
          the committed goldens.
        TEXT
      end

      # ── check ────────────────────────────────────────────────────────────────

      def command_check(argv)
        opts = { target: nil, all: false, tiers: [], profile: nil, json: false, data_dir: nil }
        OptionParser.new do |o|
          o.banner = 'Usage: flux-conformance check [--target NAME | --all] [options]'
          o.on('--target NAME', 'target to check (see: targets)') { |v| opts[:target] = v }
          o.on('--all', 'check every known target (each in its own process)') { opts[:all] = true }
          o.on('--tier T', Array, 'only these tiers (repeatable)') { |v| opts[:tiers].concat(v) }
          o.on('--profile P', 'override the profile the target is judged against') { |v| opts[:profile] = v }
          o.on('--data-dir DIR', 'alternate data/ directory (tests)') { |v| opts[:data_dir] = v }
          o.on('--json', 'machine-readable output') { opts[:json] = true }
        end.parse!(argv)

        names = opts[:all] ? ALL_TARGETS : [opts[:target] || 'arbiter-self']
        reports = names.map do |name|
          opts[:all] ? isolated_report(name, opts) : Report.run(target: name, profile: opts[:profile],
                                                                tiers: opts[:tiers].empty? ? nil : opts[:tiers],
                                                                data_dir: opts[:data_dir])
        end

        if opts[:json]
          payload = { gem_version: FluxConformance::VERSION, reports: reports.map { |r| r.to_h(include_results: true) } }
          puts JSON.pretty_generate(payload)
        else
          reports.each { |r| puts r.to_s; puts }
          puts summary(reports)
        end
        reports.any? { |r| r.verdict == 'FAIL' || r.verdict == 'SELF_DISAGREEMENT' } ? EXIT_FAIL : EXIT_OK
      end

      # Live gem targets activate a specific gem version, and two versions of one gem
      # cannot both be active in a process - so --all isolates each target in its own
      # Ruby process and merges the JSON.
      def isolated_report(name, opts)
        script = <<~RUBY
          require 'json'
          $LOAD_PATH.concat(JSON.parse($stdin.read))
          require 'flux_conformance'
          print FluxConformance::CLI.run_json(target: #{name.inspect}, tiers: #{(opts[:tiers].empty? ? nil : opts[:tiers]).inspect},
                                              profile: #{opts[:profile].inspect}, data_dir: #{opts[:data_dir].inspect})
        RUBY
        out = IO.popen([RbConfig.ruby, '-e', script], 'r+') do |io|
          io.write(JSON.generate($LOAD_PATH))
          io.close_write
          io.read
        end
        if out.to_s.strip.empty? || !$?.success?
          warn "#{name}: subprocess failed (#{$?.exitstatus})"
          return Report.run(target: name, data_dir: opts[:data_dir])
        end

        h = JSON.parse(out)
        FakeReport.new(h)
      rescue JSON::ParserError => e
        warn "#{name}: unparsable subprocess output (#{e.message})"
        Report.run(target: name, data_dir: opts[:data_dir])
      end

      # Read-only view of a subprocess report, so --all can print and count without
      # re-running the checks in this process.
      class FakeReport
        def initialize(h)
          @h = h
        end

        def verdict
          @h['verdict']
        end

        def counts
          @h['counts']
        end

        def target
          @h['target']
        end

        def failures
          @h['failures']
        end

        def to_s
          lines = []
          t = @h['target']
          lines << "#{'=' * 72}"
          lines << "target  #{t['name']}  (#{t['dialect']})"
          lines << "profile #{t['profile']}  declared: #{t['declared_profile'] || 'none'}  " \
                   "version: #{t['version'] || 'unknown'}  live: #{t['live']}"
          lines << "summary #{t['summary']}"
          lines << "notes   #{t['notes']}" if t['notes']
          lines << "reason  #{t['reason']}" if t['reason']
          lines << "verdict #{@h['verdict']}  (#{counts['pass']} pass, #{counts['fail']} fail, #{counts['not_run']} not_run)"
          @h['results'].group_by { |r| r['tier'] }.each do |tier, rs|
            lines << ''
            lines << "[#{tier}]"
            rs.each do |r|
              mark = r['result'].upcase.ljust(4)
              lines << "  #{mark} #{r['name']}"
              lines << "       #{r['detail']}" if r['detail']
            end
          end
          lines.join("\n")
        end

        def to_h(include_results: true)
          include_results ? @h : @h.reject { |k, _| k == 'results' }
        end

        def canonical_deviations
          @h['canonical_deviations']
        end

        def profile
          @h['profile']
        end
      end

      def run_json(target:, tiers: nil, profile: nil, data_dir: nil)
        Report.run(target: target, profile: profile, tiers: tiers, data_dir: data_dir).to_h(include_results: true).to_json
      end

      # Target metadata arrives with symbol keys from a live Report and string keys
      # from a subprocess (JSON), so lookups accept either.
      def tget(t, key)
        return t[key] if t.is_a?(Hash) && t.key?(key)
        return t[key.to_sym] if t.is_a?(Hash)

        t.respond_to?(key) ? t.public_send(key) : nil
      end

      def summary(reports)
        lines = ['', 'VERDICT MATRIX', '-' * 96]
        lines << format('%-34s %-18s %-10s %-6s %s', 'TARGET', 'VERDICT', 'PROFILE', 'LIVE', 'DEVIATIONS vs SYSTEM B')
        reports.each do |r|
          t = r.target
          t = t.to_h if t.respond_to?(:to_h) && !t.is_a?(Hash)
          dev = r.canonical_deviations
          dev_s = if dev
                    "#{tget(dev, 'renamed')} renamed, #{tget(dev, 'missing')} missing, #{tget(dev, 'extra')} extra"
                  else
                    'n/a'
                  end
          lines << format('%-34s %-18s %-10s %-6s %s', tget(t, 'name'), r.verdict, tget(t, 'profile'),
                          tget(t, 'live') ? 'yes' : 'table', dev_s)
        end
        lines.join("\n")
      end

      # ── targets ──────────────────────────────────────────────────────────────

      def command_targets(argv)
        json = argv.include?('--json')
        rows = ALL_TARGETS.map do |name|
          t = Targets.build(name, {})
          t.to_h
        end
        if json
          puts JSON.pretty_generate(rows)
        else
          rows.each do |r|
            caps = r[:capabilities].select { |_k, v| v }.keys.join('+')
            puts format('%-34s %-6s %-10s %-22s %s', r[:name], r[:live] ? 'live' : 'table', r[:profile],
                        "[#{caps.empty? ? 'none' : caps}]", r[:summary])
            puts "#{' ' * 34} #{r[:reason]}" if r[:reason]
          end
        end
        EXIT_OK
      end

      # ── verdicts ─────────────────────────────────────────────────────────────

      def command_verdicts(argv)
        json = argv.include?('--json')
        verify = argv.include?('--verify')
        doc = Verdicts.load
        if json
          puts JSON.pretty_generate(verify ? { committed: doc, verify: Verdicts.verify } : doc)
        else
          puts "committed verdicts (gem #{doc['gem_version']}, generated by scripts/make_verdicts.rb)"
          puts doc['note'] if doc['note']
          puts
          puts Verdicts.matrix_text
          if verify
            puts
            puts 'LIVE RE-VERIFICATION'
            Verdicts.verify.each do |v|
              puts format('%-34s %-14s committed=%-14s now=%-14s %s', v[:name], v[:status],
                          v[:committed].to_s, v[:now].to_s, v[:error].to_s)
            end
          end
        end
        EXIT_OK
      rescue ManifestError => e
        warn e.message
        EXIT_USAGE
      end

      # ── tables / decode / selftest ───────────────────────────────────────────

      def command_tables(argv)
        profile = 'system_b'
        code = nil
        OptionParser.new do |o|
          o.on('--profile P') { |v| profile = v }
          o.on('--code C') { |v| code = v.to_i(0) }
        end.parse!(argv)
        table = FluxConformance.tables[profile] or return EXIT_USAGE
        if code
          e = table.entry_for(code)
          if e.nil?
            puts "#{format('0x%02X', code)}: unclaimed in #{profile}"
          else
            puts "#{format('0x%02X', code)}  #{e.mnemonic}  format #{e.format || '-'}  operands #{e.operands || '-'}  " \
                 "#{e.reserved? ? 'RESERVED' : e.category}"
          end
          return EXIT_OK
        end
        puts "#{profile}: #{table.entry_count} entries (#{table.defined_entries.length} defined, " \
             "#{table.reserved_entries.length} reserved), bijective=#{table.bijective?}, " \
             "canonical=#{table.canonical?}"
        puts "provenance: #{table.provenance&.dig('repo')} @ #{table.provenance&.dig('commit')} " \
             "#{table.provenance&.dig('file')}"
        puts "status: #{table.status}"
        puts 'KAT slots:'
        Checks::Tables::CANONICAL_KAT.each do |c, m|
          got = table.entry_for(c)&.mnemonic || 'unclaimed'
          puts format('  %s %-14s %s%s', format('0x%02X', c), m, got, got == m ? '' : '   <- differs here')
        end
        EXIT_OK
      end

      def command_decode(argv)
        profile = 'system_b'
        OptionParser.new { |o| o.on('--profile P') { |v| profile = v } }.parse!(argv)
        hex = argv.join('')
        hex = hex.gsub(/[^0-9A-Fa-f]/, '')
        if hex.empty? || !hex.length.even?
          warn 'give hex bytes, e.g. flux-conformance decode "18 01 03 20 03 01 02 00"'
          return EXIT_USAGE
        end

        bytes = [hex].pack('H*')
        dec = Decoder.new(FluxConformance.tables.fetch(profile))
        dec.decode_stream(bytes).each do |row|
          name = row[:defined] ? row[:mnemonic] : 'UNDEFINED'
          puts format('%04X  %s  format %s  operands %s%s', row[:offset], name, row[:format] || '-',
                      row[:operands] || '-', row[:reserved] ? '  (reserved)' : '')
        end
        EXIT_OK
      rescue Error => e
        warn e.message
        EXIT_USAGE
      end

      def command_selftest(argv)
        profile = 'system_b'
        json = false
        OptionParser.new do |o|
          o.on('--profile P') { |v| profile = v }
          o.on('--json') { json = true }
        end.parse!(argv)
        results = Checks::SelfTest.run(profile: profile)
        if json
          puts JSON.pretty_generate(results.map(&:to_h))
        else
          results.each do |r|
            puts "#{(r.pass.nil? ? 'NOT_RUN' : r.pass ? 'PASS' : 'FAIL').ljust(8)}#{r.name}"
            puts "        #{r.detail}" if r.detail
          end
        end
        results.any? { |r| r.pass == false } ? EXIT_FAIL : EXIT_OK
      end
    end
  end
end
