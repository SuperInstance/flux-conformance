#!/usr/bin/env ruby
# frozen_string_literal: true

# Emit the arbiter's canonical bytes for every probe program, as stable JSON.
#
# This is the bridge the build-time golden maker consumes: the bytes come from
# FluxConformance::Encoder over the pinned tables (the arbiter's own work), and the
# Python oracle is then asked to execute exactly these bytes. Committing the
# products (data/goldens/*.json) keeps check-time free of Python.
#
# Usage: ruby -Ilib scripts/emit_probe_bytes.rb [> /tmp/probe_bytes.json]

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
require 'json'
require_relative 'json_stable'
require 'flux_conformance'

out = {
  'gem_version' => FluxConformance::VERSION,
  'encoder' => 'FluxConformance::Encoder over data/tables (pinned)',
  'profiles' => {}
}

FluxConformance::Probes.all.each do |probe|
  table = FluxConformance.tables.fetch(probe.profile)
  enc = FluxConformance::Encoder.new(table)
  bytes = enc.encode(probe.program)
  out['profiles'][probe.profile] ||= []
  out['profiles'][probe.profile] << {
    'id' => probe.id,
    'title' => probe.title,
    'intent' => probe.intent,
    'assert_sp' => probe.assert_sp,
    'bytes_hex' => bytes.bytes.map { |b| format('%02X', b) }.join(' '),
    'bytes_len' => bytes.bytesize
  }
end

puts JsonStable.text(out)
