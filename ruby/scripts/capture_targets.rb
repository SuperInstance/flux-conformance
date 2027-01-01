#!/usr/bin/env ruby
# frozen_string_literal: true

# Capture the published implementations' opcode tables as deterministic JSON.
#
# Why captures exist: the deviation lists this gem publishes are evidence, and
# evidence should be reviewable in a diff and re-hashable on a machine that does not
# have the target gems installed. Each capture records which artifact it came from
# (gem name, version, whether it was loaded from a rubygems install or a repo), and
# when the live gem is present the adapters assert the live table still equals the
# capture - a published gem silently changing its table is itself a finding.
#
# Each capture runs in its own subprocess, because two versions of one gem cannot be
# activated in the same process.
#
# Usage: ruby scripts/capture_targets.rb [GEM_HOME_0_2_0] [GEM_HOME_0_1_0] [GEM_HOME_SIFRT]

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
require 'json'
require 'rbconfig'
require_relative 'json_stable'

ROOT = File.expand_path('..', __dir__)
OUT = File.join(ROOT, 'data', 'targets')

SPECS = [
  {
    'name' => 'flux_asm_0_2_0_system_b', 'gem' => 'flux-asm', 'version' => '0.2.0',
    'profile' => 'system_b',
    'reader' => <<~RB
      Flux::ISA_PROFILES[:system_b][:ops].map { |code, (m, c, f)| { 'code' => code, 'mnemonic' => m, 'category' => c, 'format' => f } }
    RB
  },
  {
    'name' => 'flux_asm_0_1_0', 'gem' => 'flux-asm', 'version' => '0.1.0',
    'profile' => 'v3_legacy',
    'reader' => <<~RB
      Flux::OPCODES.map { |code, (m, c, f)| { 'code' => code, 'mnemonic' => m, 'category' => c, 'format' => f } }
    RB
  },
  {
    'name' => 'superinstance_flux_runtime_1_0_0', 'gem' => 'superinstance-flux-runtime',
    'version' => '1.0.0', 'profile' => 'superinstance_1_0_0',
    'reader' => <<~RB
      Flux::OpcodeRegistry::OPCODE_CLASSES.map { |code, sym| { 'code' => code, 'mnemonic' => sym.to_s } }
    RB
  }
].freeze

def capture(spec, load_path)
  script = <<~RUBY
    require 'json'
    $LOAD_PATH.concat(JSON.parse($stdin.read))
    require 'flux_conformance'
    ok, detail = FluxConformance::Targets.activate(#{spec['gem'].inspect}, #{spec['version'].inspect}, #{spec['gem'].inspect})
    abort "unavailable: #{'#{detail}'}" unless ok
    ops = #{spec['reader']}
    print JSON.generate({
      'ops' => ops,
      'version' => (Flux::VERSION rescue nil),
      'spec' => Gem.loaded_specs[#{spec['gem'].inspect}]&.version.to_s,
      'loaded_from' => Gem.loaded_specs[#{spec['gem'].inspect}]&.full_gem_path
    })
  RUBY
  out = IO.popen([RbConfig.ruby, '-e', script], 'r+') do |io|
    io.write(JSON.generate(load_path))
    io.close_write
    io.read
  end
  unless $?.success? && !out.strip.empty?
    warn "#{spec['name']}: capture failed (#{$?.exitstatus}): #{out.lines.last.to_s.strip[0, 200]}"
    return nil
  end

  JSON.parse(out)
end

any = false
SPECS.each do |spec|
  data = capture(spec, $LOAD_PATH)
  next if data.nil?

  ops = data['ops'].sort_by { |o| o['code'] }
  doc = {
    'kind' => 'target opcode table capture',
    'target' => spec['name'],
    'gem' => spec['gem'],
    'gem_version' => data['version'] || data['spec'],
    'installed_path' => data['loaded_from'],
    'profile_label' => spec['profile'],
    'capture_method' => "#{spec['reader'].strip.lines.first.to_s.strip[0, 60]}... (live read of the installed artifact)",
    'entry_count' => ops.length,
    'codes_distinct' => ops.map { |o| o['code'] }.uniq.length,
    'status' => 'as published - this is the table the artifact actually ships',
    'ops' => ops
  }
  path = File.join(OUT, "#{spec['name']}.json")
  JsonStable.write(path, doc)
  puts "captured #{spec['name']}: #{ops.length} entries -> #{path}"
  any = true
end
abort 'no target could be captured' unless any
