#!/usr/bin/env ruby
# frozen_string_literal: true

# Cross-validation receipt: the arbiter's own VM must reproduce every committed
# golden, and the oracle's recorded states must still equal the committed
# expectations.
#
# Committed as data/receipts/golden_cross_validation.json so the independence claim
# (this gem asserts, rather than restates) is checkable by anyone: the file records
# per-profile probe counts and agreement counts, plus the sha256 of the goldens it
# was computed against.
#
# Usage: ruby -Ilib scripts/cross_validate_goldens.rb

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
require 'json'
require 'digest'
require_relative 'json_stable'
require 'flux_conformance'

ROOT = File.expand_path('..', __dir__)
DATA = File.join(ROOT, 'data')
profiles = Dir.glob(File.join(DATA, 'goldens', '*_probes.json')).map { |p| File.basename(p, '_probes.json') }.sort
abort 'no goldens committed - run scripts/make_goldens.py first' if profiles.empty?

sections = profiles.map do |profile|
  path = File.join(DATA, 'goldens', "#{profile}_probes.json")
  goldens = FluxConformance::Goldens.load(path)
  table = FluxConformance.tables.fetch(profile)
  encoder = FluxConformance::Encoder.new(table)
  probes = FluxConformance::Probes.by_profile(profile)
  bytes_ok = 0
  state_ok = 0
  problems = []
  probes.each do |probe|
    rec = goldens.record(probe.id)
    if rec.nil?
      problems << "#{probe.id}: no golden"
      next
    end
    mine = encoder.encode(probe.program)
    if mine == goldens.bytes_for(probe.id)
      bytes_ok += 1
    else
      problems << "#{probe.id}: encoder output no longer matches the committed bytes"
    end
    vm = FluxConformance::VM.new(table)
    vm.load(goldens.bytes_for(probe.id))
    state = begin
      vm.run
      vm.state_hash
    rescue FluxConformance::VMError, FluxConformance::DivisionByZeroError, FluxConformance::MemoryAccessError => e
      vm.state_hash(error: "#{e.class.name.split('::').last}: #{e.message}")
    end
    issues, _cov = FluxConformance::Goldens.compare(goldens.expectation(probe.id), state,
                                                    assert_sp: probe.assert_sp)
    if issues.empty?
      state_ok += 1
    else
      problems << "#{probe.id}: #{issues.first(3).join('; ')}"
    end
  end
  {
    'profile' => profile,
    'probes' => probes.length,
    'bytes_reproduced' => bytes_ok,
    'states_reproduced' => state_ok,
    'oracle_agreement_recorded' => goldens.record(goldens.ids.first) ? true : false,
    'goldens_sha256' => Digest::SHA256.file(path).hexdigest,
    'problems' => problems
  }
end

all_ok = sections.all? { |s| s['problems'].empty? && s['bytes_reproduced'] == s['probes'] && s['states_reproduced'] == s['probes'] }
doc = {
  'kind' => 'golden cross-validation receipt',
  'gem_version' => FluxConformance::VERSION,
  'method' => 'the arbiter re-encodes every probe program from its pinned tables and re-executes the committed bytes on its own VM, then compares against the states the flux-runtime oracle recorded at build time',
  'python_at_check_time' => false,
  'verdict' => all_ok ? 'AGREE' : 'DISAGREE',
  'profiles' => sections
}
path = File.join(DATA, 'receipts', 'golden_cross_validation.json')
JsonStable.write(path, doc)
puts "wrote #{path}"
sections.each { |s| puts "#{s['profile']}: bytes #{s['bytes_reproduced']}/#{s['probes']}, states #{s['states_reproduced']}/#{s['probes']}" }
puts "verdict: #{doc['verdict']}"
exit(all_ok ? 0 : 1)
