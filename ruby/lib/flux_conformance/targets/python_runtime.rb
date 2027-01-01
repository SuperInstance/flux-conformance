# frozen_string_literal: true

require 'json'
require 'tempfile'

module FluxConformance
  module Targets
    # flux-runtime (Python) - the canonical oracle, checked like any other target.
    #
    # This is deliberately not a free pass: the arbiter's tables came FROM this
    # implementation, so re-asserting them against it is cross-validation, not
    # proof, and the report labels it that way. The live table read does buy real
    # signal though: it proves the pinned dumps still match the oracle's current
    # source (a table drift upstream becomes a conformance failure here).
    #
    # The oracle is only ever asked to run bytes the ARBITER encoded, and to name
    # them; expectations never come from it at check time.
    module PythonRuntime
      MODES = {
        'flux-runtime' => { isa: 'unified', profile: 'system_b',
                            summary: 'flux-runtime Interpreter(isa="unified") - the canonical oracle itself' },
        'flux-runtime-system-a' => { isa: 'system_a', profile: 'system_a',
                                     summary: 'flux-runtime Interpreter(isa="system_a") - preserved legacy mode' }
      }.freeze

      # The helper is embedded rather than shipped as a data file so the adapter
      # works from an installed gem with no repo layout assumptions. It never
      # mutates anything: it imports flux-runtime read-only and prints JSON.
      HELPER = <<'PYEOF'
import json
import sys
import traceback

mode, fluxrt, isa = sys.argv[1], sys.argv[2], sys.argv[3]
sys.path.insert(0, fluxrt + "/src")


def table():
    if isa == "system_a":
        from flux.bytecode.opcodes import Op
        ops = [{"code": int(v), "mnemonic": k} for k, v in Op.__members__.items()]
    else:
        from flux.bytecode.isa_unified import build_unified_isa
        ops = [
            {
                "code": int(d.opcode),
                "mnemonic": d.mnemonic,
                "format": str(d.format),
                "operands": d.operands,
                "reserved": bool(d.reserved),
            }
            for d in build_unified_isa()
        ]
    return {"isa": isa, "ops": sorted(ops, key=lambda o: (o["code"], o["mnemonic"]))}


def run(hex_bytes):
    from flux.vm.interpreter import Interpreter

    data = bytes.fromhex(hex_bytes.replace(" ", ""))
    vm = Interpreter(data, isa=isa)
    err = None
    cycles = None
    try:
        cycles = vm.execute()
    except Exception as exc:  # noqa: BLE001 - target errors ARE the data
        err = "%s: %s" % (type(exc).__name__, exc)
        cycles = vm.cycle_count
    return {
        "gp": [int(x) for x in vm.regs._gp],
        "fp": [float(x) for x in vm.regs._fp],
        "flags": {
            "zero": bool(vm._flag_zero),
            "sign": bool(vm._flag_sign),
            "carry": bool(vm._flag_carry),
            "overflow": bool(vm._flag_overflow),
        },
        "halted": bool(vm.halted),
        "pc": int(vm.pc),
        "sp": int(vm.regs.sp),
        "cycles": cycles,
        "error": err,
    }


try:
    out = table() if mode == "table" else run(sys.argv[4])
    print(json.dumps(out, sort_keys=True))
except SystemExit:
    raise
except Exception:
    print(json.dumps({"error": "helper: " + traceback.format_exc(limit=3)}))
    sys.exit(2)
PYEOF

      class << self
        def build(opts = {})
          name = opts[:name] || 'flux-runtime'
          mode = MODES.fetch(name, MODES['flux-runtime'])
          fluxrt = locate_fluxrt(opts)
          helper = helper_path

          if fluxrt.nil?
            return CapturedTable.build(
              name: name,
              capture: profile_capture(mode[:profile]),
              summary: "#{mode[:summary]} (pinned table only - flux-runtime source not found)",
              dialect: mode[:profile] == 'system_b' ? 'system_b (canonical)' : 'system_a (legacy, preserved)',
              profile: mode[:profile],
              declared_profile: mode[:profile],
              version: nil,
              reason: 'set FLUXRT=/path/to/flux-runtime (a checkout with src/) to exercise the oracle live',
              notes: 'the pinned capture came from this implementation, so table fidelity is cross-validation, not proof'
            )
          end

          doc = helper_call(helper, fluxrt, 'table', mode[:isa])
          if doc.nil? || doc['ops'].nil?
            return CapturedTable.build(
              name: name,
              capture: profile_capture(mode[:profile]),
              summary: "#{mode[:summary]} (live read failed: #{doc&.dig('error') || 'no output'})",
              dialect: mode[:profile] == 'system_b' ? 'system_b (canonical)' : 'system_a (legacy, preserved)',
              profile: mode[:profile],
              declared_profile: mode[:profile],
              version: nil,
              reason: 'could not import flux-runtime with PYTHONPATH=src (zero installs needed; see README)',
              notes: 'fallback to the pinned capture'
            )
          end

          ops = doc['ops'].map do |o|
            h = { 'code' => o['code'], 'mnemonic' => o['mnemonic'] }
            h['format'] = o['format'] if o['format']
            h['operands'] = o['operands'] if o['operands']
            h['reserved'] = o['reserved'] if o.key?('reserved')
            h
          end
          table = Table.from_h({ 'profile' => mode[:profile],
                                 'canonical' => mode[:profile] == 'system_b',
                                 'status' => 'live table read from the flux-runtime source tree',
                                 'formats' => mode[:profile] == 'system_b' ? Table::FORMAT_SIZES.dup : nil,
                                 'endianness' => mode[:profile] == 'system_b' ? 'imm16/imm32 in Formats F/G are big-endian (corrected 2026-08-21)' : nil,
                                 'ops' => ops }, name: name)

          vm = lambda do |bytes|
            hexs = bytes.unpack1('H*')
            doc2 = helper_call(helper, fluxrt, 'run', mode[:isa], hexs)
            return { 'error' => "helper unavailable" } if doc2.nil?
            return { 'error' => doc2['error'].to_s } if doc2['gp'].nil?

            {
              'gp' => doc2['gp'], 'fp' => doc2['fp'], 'flags' => doc2['flags'],
              'halted' => doc2['halted'], 'pc' => doc2['pc'], 'sp' => doc2['sp'],
              'cycles' => doc2['cycles'], 'error' => doc2['error']
            }
          end

          Target.new(
            name: name,
            summary: mode[:summary],
            dialect: mode[:profile] == 'system_b' ? 'system_b (canonical, interpreter default)' : 'system_a (legacy numbering, preserved byte-for-byte)',
            profile: mode[:profile],
            declared_profile: mode[:profile],
            version: source_commit(fluxrt),
            live: true,
            reason: nil,
            table: table,
            table_source: 'live',
            sp_contract: true,
            vm: vm,
            disassembler: nil,
            assembler: nil,
            notes: 'cross-validation of the arbiter against the implementation its tables came from; no assembler/disassembler adapter, so the decode tier is not_run for this target'
          )
        end

        def profile_capture(profile)
          { 'system_b' => 'tables/system_b.json', 'system_a' => 'tables/system_a.json' }.fetch(profile)
        end

        def locate_fluxrt(opts)
          cand = [opts[:fluxrt], ENV['FLUXRT'],
                  File.expand_path('~/flux-conformance-work/flux-runtime'),
                  File.expand_path('~/flux-asm-fix/oracle/flux-runtime'),
                  '/tmp/fluxrt'].compact
          cand.find { |p| p && File.directory?(File.join(p, 'src', 'flux')) }
        end

        # The helper file must outlive the method that creates it, so the Tempfile
        # object is retained until process exit (otherwise GC unlinks it mid-run).
        def helper_path
          return @helper_path if defined?(@helper_path)

          f = Tempfile.new(['flux-conformance-target', '.py'])
          f.write(HELPER)
          f.flush
          @helper_file = f
          @helper_path = f.path
          at_exit { @helper_file.close! rescue nil }
          @helper_path
        end

        def helper_call(helper, fluxrt, mode, isa, hexs = nil)
          python = ENV['FLUXRT_PYTHON'] || 'python3'
          raise TargetUnavailable, 'python3 is not on PATH' unless system('python3', '--version', out: File::NULL, err: File::NULL)

          args = [python, helper, mode, fluxrt, isa]
          args << hexs if hexs
          out = IO.popen(args, &:read)
          unless $?.success? && !out.strip.empty?
            return { 'error' => "python helper failed (#{$?.exitstatus}): #{out.lines.last(2).join.strip[0, 300]}" }
          end

          JSON.parse(out)
        rescue Errno::ENOENT, TargetUnavailable => e
          { 'error' => e.message }
        end

        def source_commit(fluxrt)
          dir = File.join(fluxrt, '.git', 'HEAD')
          return nil unless File.file?(dir)

          ref = File.read(dir).strip
          if ref.start_with?('ref:')
            path = File.join(fluxrt, '.git', ref.split(': ', 2)[1])
            File.file?(path) ? File.read(path).strip[0, 12] : nil
          else
            ref[0, 12]
          end
        end

      end
      Targets.register('flux-runtime', PythonRuntime)
      Targets.register('flux-runtime-system-a', PythonRuntime)
    end
  end
end
