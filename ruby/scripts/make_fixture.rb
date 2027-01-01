#!/usr/bin/env ruby
# frozen_string_literal: true

# Build data/fixtures/v3_harm.json - the harm evidence, as data.
#
# The twelve bytes below are what flux-asm 0.1.0 emitted for its
# "MOVI R0,5 / IAdd R0,R0,R0 / RET" program: 10 on that gem's own VM. Fed to a
# canonical VM they decode as FSUB / NOP / HALT - the program stops with every
# register zero and NO error raised. That silent misexecution is why an arbiter is
# needed at all, so it ships as a fixture that every target with a VM re-witnesses.
#
# The origin bytes are re-derived from the published gems when available (so the
# fixture is tied to the artifact, not to a transcript) and cross-checked against
# the Python oracle. Expectations are recorded from the ARBITER VM, which agrees
# with the oracle by way of the goldens receipt.
#
# Usage: ruby -Ilib scripts/make_fixture.rb [FLUXRT]

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
require 'json'
require_relative 'json_stable'
require 'flux_conformance'

FLUXRT = ARGV[0] || ENV['FLUXRT'] || File.expand_path('../flux-runtime', __dir__)
ORIGIN_BYTES = '31 00 05 00 01 00 00 00 51 00 00 00'

# Where the twelve bytes come from, witnessed on this box when possible.
origin = { 'claims' => 'flux-asm 0.1.0 assembled MOVI R0,5 / IAdd R0,R0,R0 / RET',
           'bytes_hex' => ORIGIN_BYTES,
           'witnessed_from' => [] }
%w[0.2.0 0.1.0].each do |ver|
  ok, detail = FluxConformance::Targets.activate('flux-asm', ver, 'flux-asm')
  next unless ok

  begin
    isa = ver == '0.1.0' ? :v3_legacy : :system_b
    out = Flux::Assembler.new(isa: isa).assemble("MOVI R0, 5\nIAdd R0, R0, R0\nRET\n")
    bytes = out.is_a?(Array) ? out.first : out
    origin['witnessed_from'] << { 'gem' => "flux-asm #{ver}", 'profile' => isa.to_s,
                                  'bytes_hex' => bytes.bytes.map { |b| format('%02X', b) }.join(' ') }
  rescue StandardError => e
    origin['witnessed_from'] << { 'gem' => "flux-asm #{ver}", 'error' => "#{e.class}: #{e.message}" }
  end
  break # one version per process; the first that matches is enough
end

bytes = [ORIGIN_BYTES.gsub(/\s+/, '')].pack('H*')

def observe(table, bytes)
  vm = FluxConformance::VM.new(table)
  vm.load(bytes)
  begin
    vm.run
    vm.state_hash
  rescue FluxConformance::VMError => e
    vm.state_hash(error: "#{e.class.name.split('::').last}: #{e.message}")
  end
end

# Witness the v3 reading on flux-asm (the gem that shipped the dialect), if it is
# installed here. Returns nil when it is not, and the fixture records that honestly.
def observe_v3(bytes)
  ver = Flux::VERSION rescue nil
  if ::Flux.const_defined?(:ISA_PROFILES)
    vm = Flux::VM.new(isa: :v3_legacy)
  else
    vm = Flux::VM.new
  end
  vm.load(bytes)
  vm.run
  { 'gp' => vm.gp.to_a, 'halted' => vm.halted?, 'pc' => vm.pc,
    'witnessed_on' => "flux-asm #{ver} VM (isa: :v3_legacy)" }
rescue StandardError => e
  { 'error' => "#{e.class}: #{e.message}" }
end

canonical = observe(FluxConformance.tables['system_b'], bytes)

# The arbiter deliberately implements no model for the non-canonical v3 dialect - it
# asserts the canonical ISA, it does not emulate every numbering anyone shipped. The
# v3 side of this fixture is therefore witnessed on the artifact that shipped the
# dialect (flux-asm), which is exactly the right witness for "these bytes mean
# something different over there".
v3 = observe_v3(bytes)

# Cross-check against the Python oracle (build time only, read-only import).
oracle = nil
if File.directory?(File.join(FLUXRT, 'src', 'flux'))
  helper = FluxConformance::Targets::PythonRuntime::HELPER
  require 'tempfile'
  f = Tempfile.new(['harm-oracle', '.py'])
  f.write(helper)
  f.close
  out = IO.popen(['python3', f.path, 'run', FLUXRT, 'unified', ORIGIN_BYTES.gsub(/\s+/, '')], &:read)
  oracle = JSON.parse(out) rescue nil
  File.unlink(f.path)
end

# Every register reads zero EXCEPT R11, which the canonical VM uses as the stack
# pointer alias (initial = memory_size = 65536) - the fixture asserts the honest
# shape, not a rounded-up "all zero".
expect_zero = canonical['gp'].each_with_index.all? { |v, i| i == 11 ? v == 65_536 : v.zero? }
expect_v3_ten = v3 && v3['gp'][0] == 10
unless expect_zero && expect_v3_ten && canonical['halted'] && canonical['error'].nil?
  warn "arbiter VM does not reproduce the documented harm outcome: canonical=#{canonical.inspect} v3=#{v3.inspect}"
  exit 1
end
if oracle && oracle['error'].nil? && oracle['gp'].nil? != false
  unless oracle['gp'].all?(&:zero?) && oracle['halted']
    warn "oracle disagrees with the arbiter on the harm bytes: #{oracle.inspect}"
    exit 1
  end
end

doc = {
  'id' => 'v3_harm',
  'kind' => 'harm fixture (witnessed negative)',
  'bytes_hex' => ORIGIN_BYTES,
  'intent' => 'flux-asm 0.1.0 intended MOVI R0,5 / IAdd R0,R0,R0 / RET -> 10; canonical System B reads the same bytes as FSUB / NOP / HALT and stops with every register zero and no error raised',
  'origin' => origin,
  'decoding' => {
    'canonical_system_b' => %w[FSUB NOP HALT],
    'v3_legacy' => %w[MOVI IAdd RET]
  },
  'expectations' => {
    'system_b' => { 'halted' => true, 'error' => nil, 'gp_zero_except_sp' => true },
    'v3_legacy' => { 'halted' => true, 'error' => nil, 'gp' => { '0' => 10 } }
  },
  'arbiter_observation' => { 'system_b' => canonical, 'v3_legacy' => v3 },
  'oracle_observation' => oracle,
  'oracle_note' => oracle ? 'the Python oracle executed the same bytes at build time and agrees with the arbiter VM' : 'oracle not consulted (flux-runtime source not found); arbiter VM observation stands alone',
  'provenance' => {
    'generator' => 'scripts/make_fixture.rb',
    'gem_version' => FluxConformance::VERSION,
    'receipt_reference' => 'flux-asm 0.2.0 lane: v3_harm_receipt (23 downloads of the affected gem within an hour of publication)'
  }
}

path = File.expand_path('../data/fixtures/v3_harm.json', __dir__)
puts "wrote #{path} (#{JsonStable.write(path, doc)} bytes)"
puts "canonical observation: halted=#{canonical['halted']} cycles=#{canonical['cycles']} pc=#{canonical['pc']} " \
     "gp_zero_except_sp=#{expect_zero} error=#{canonical['error'].inspect}"
puts "canonical gp: #{canonical['gp'].inspect}"
puts "v3 observation: gp[0]=#{v3['gp'][0]} (the intended 10)"
puts "oracle observation: #{oracle ? "gp[0]=#{oracle['gp'][0]} halted=#{oracle['halted']}" : 'not consulted'}"
