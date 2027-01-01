#!/usr/bin/env ruby
# frozen_string_literal: true

# Generate data/manifest.json - the sha256 pin list for every committed data file.
#
# The manifest is what turns "we shipped some JSON" into "these exact bytes are the
# basis of every verdict": FluxConformance::Manifest re-hashes each pinned file at
# the start of every run, so a swapped or corrupted table fails the run instead of
# quietly changing who passes. It also records where each file came from and which
# script regenerates it, so a reviewer can re-derive anything here without asking.
#
# Usage: ruby scripts/make_manifest.rb [after rake regenerate]

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
require 'json'
require_relative 'json_stable'
require 'flux_conformance'

ROOT = File.expand_path('..', __dir__)
DATA = File.join(ROOT, 'data')

# Where each data file comes from, and what regenerates it.
ROLES = {
  'tables/system_b.json' => {
    'role' => 'canonical-isa-table',
    'source' => 'flux-runtime src/flux/bytecode/isa_unified.py build_unified_isa() (docs/RECONCILIATION.md PR #28: System B canonical)',
    'generator' => 'scripts/dump_system_b.py'
  },
  'tables/system_a.json' => {
    'role' => 'legacy-isa-table',
    'source' => 'flux-runtime src/flux/bytecode/opcodes.py Op IntEnum (preserved byte-for-byte behind isa="system_a")',
    'generator' => 'scripts/dump_system_a.py'
  },
  'tables/v3_legacy.json' => {
    'role' => 'non-canonical-dialect-table',
    'source' => 'flux-asm 0.1.0 lib/flux-asm/opcodes.rb at 93e6c8b (the published third dialect)',
    'generator' => 'scripts/dump_v3_legacy.rb'
  },
  'targets/flux_asm_0_2_0_system_b.json' => {
    'role' => 'target-table-capture',
    'source' => 'installed flux-asm 0.2.0, ISA_PROFILES[:system_b]',
    'generator' => 'scripts/capture_targets.rb'
  },
  'targets/flux_asm_0_1_0.json' => {
    'role' => 'target-table-capture',
    'source' => 'installed flux-asm 0.1.0, Flux::OPCODES',
    'generator' => 'scripts/capture_targets.rb'
  },
  'targets/superinstance_flux_runtime_1_0_0.json' => {
    'role' => 'target-table-capture (flagship negative)',
    'source' => 'installed superinstance-flux-runtime 1.0.0, Flux::OpcodeRegistry::OPCODE_CLASSES',
    'generator' => 'scripts/capture_targets.rb'
  },
  'goldens/system_b_probes.json' => {
    'role' => 'build-time-goldens',
    'source' => 'arbiter-encoded probe bytes executed on flux-runtime Interpreter(isa="unified"), cross-validated against the arbiter VM',
    'generator' => 'scripts/make_goldens.py'
  },
  'goldens/system_a_probes.json' => {
    'role' => 'build-time-goldens',
    'source' => 'arbiter-encoded probe bytes executed on flux-runtime Interpreter(isa="system_a"), cross-validated against the arbiter VM',
    'generator' => 'scripts/make_goldens.py'
  },
  'fixtures/v3_harm.json' => {
    'role' => 'harm-fixture',
    'source' => 'the 12 bytes flux-asm 0.1.0 emitted for MOVI/IAdd/RET, re-witnessed on the arbiter VM and the oracle',
    'generator' => 'scripts/make_fixture.rb'
  },
  'receipts/verdicts.json' => {
    'role' => 'verdict-receipt',
    'source' => 'live conformance runs for every target available on the build box',
    'generator' => 'scripts/make_verdicts.rb'
  },
  'receipts/golden_cross_validation.json' => {
    'role' => 'cross-validation-receipt',
    'source' => 'scripts/cross_validate_goldens.rb: the arbiter VM re-derives every committed golden',
    'generator' => 'scripts/cross_validate_goldens.rb'
  }
}

# manifest.json cannot pin itself (that would be circular); every other data file can.
files = (Dir.glob(File.join(DATA, '**', '*.json')).map { |p| p.sub("#{DATA}/", '') } - ['manifest.json']).sort
rows = files.map do |rel|
  path = File.join(DATA, rel)
  doc = begin
    JSON.parse(File.read(path))
  rescue JSON::ParserError
    nil
  end
  meta = ROLES[rel] || { 'role' => 'unclassified', 'source' => 'unknown (add it to scripts/make_manifest.rb)',
                         'generator' => 'unknown' }
  {
    'path' => rel,
    'sha256' => Digest::SHA256.file(path).hexdigest,
    'bytes' => File.size(path),
    'role' => meta['role'],
    'source' => meta['source'],
    'generator' => meta['generator'],
    'declared_provenance' => doc && doc['provenance'] ? doc['provenance'] : nil
  }.compact
end

doc = {
  'kind' => 'flux-conformance data manifest',
  'gem_version' => FluxConformance::VERSION,
  'canonical_profile' => FluxConformance::CANONICAL_PROFILE,
  'canonical_basis' => 'System B per flux-runtime docs/RECONCILIATION.md (PR #28, COMPLETE): "System B (unified) is now the default; System A preserved"',
  'upstream_pins' => {
    'flux-runtime' => '01a2963e35c48a470cdfff0fc6199c6cccc9155a (main; source of the canonical table dump)',
    'flux-asm 0.1.0 table' => '93e6c8b87a857ae4484a6a66bbcab5026f7097b1 (tree the published 0.1.0 was built from)',
    'ecosystem agreement' => 'the three table dumps carry the same sha256 the flux-asm 0.2.0 lane pinned, so both gems regenerate from one definition of the truth'
  },
  'file_count' => rows.length,
  'verify' => 'ruby -Ilib -e \'require "flux_conformance"; p FluxConformance::Manifest.instance.verify.map { |r| r[:ok] }\'',
  'files' => rows
}

path = File.join(DATA, 'manifest.json')
puts "wrote #{path} (#{JsonStable.write(path, doc)} bytes, #{rows.length} files pinned)"
