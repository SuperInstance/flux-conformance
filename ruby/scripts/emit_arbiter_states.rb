#!/usr/bin/env ruby
# frozen_string_literal: true

# Run every committed probe's bytes through the ARBITER's own VM and print the
# resulting states as stable JSON.
#
# Used by scripts/make_goldens.py to record, inside each goldens file, what this
# gem computes for itself next to what the oracle recorded - so the agreement of
# two independent implementations is committed evidence rather than an
# untestable claim. Also used by scripts/cross_validate_goldens.rb as a check.
#
# Usage: ruby -Ilib scripts/emit_arbiter_states.rb <probe-bytes.json>

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
require 'json'
require_relative 'json_stable'
require 'flux_conformance'

source = ARGV[0] or abort 'usage: emit_arbiter_states.rb <probe_bytes.json>'
doc = JSON.parse(File.read(source))

out = { 'gem_version' => FluxConformance::VERSION, 'profiles' => {} }
doc['profiles'].each do |profile, probes|
  table = FluxConformance.tables.fetch(profile)
  rows = []
  probes.each do |p|
    bytes = [p['bytes_hex'].gsub(/\s+/, '')].pack('H*')
    vm = FluxConformance::VM.new(table)
    vm.load(bytes)
    state = begin
      vm.run
      vm.state_hash
    rescue FluxConformance::VMError, FluxConformance::DivisionByZeroError, FluxConformance::MemoryAccessError => err
      vm.state_hash(error: "#{err.class.name.split('::').last}: #{err.message}")
    end
    rows << { 'id' => p['id'], 'state' => state }
  end
  out['profiles'][profile] = rows
end

print JsonStable.text(out)
