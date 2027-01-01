Gem::Specification.new do |s|
  s.name = 'flux-conformance'
  s.version = '0.1.1'
  s.summary = 'Neutral Ruby arbiter for FLUX ISA dialect conformance: pinned canonical tables, committed goldens, witnessed deviations'
  s.description = <<~DESC
    Independent conformance arbiter for the FLUX bytecode ISA dialects.

    Carries the canonical System B table (and legacy System A, and the
    non-canonical flux-asm 0.1.0 v3 table) as committed DATA with sha256 pins,
    then checks any target implementation against them with its own Ruby
    encoder, VM, and probe harness. Expectations are computed by this gem from
    its own tables and pinned against goldens that were cross-validated against
    the flux-runtime Python oracle at build time - no Python runs at check time.

    Ships committed verdicts for the four known implementations (flux-runtime
    unified + system_a modes, flux-asm 0.1.0 / 0.2.0, superinstance-flux-runtime
    1.0.0), including the flagship witnessed negative: superinstance-flux-runtime
    1.0.0's dialect deviations, enumerated with byte-level evidence.

    Zero runtime dependencies. `flux-conformance check --target NAME`.
  DESC
  s.authors = ['SuperInstance']
  s.email = 'engineering@superinstance.dev'
  s.license = 'MIT'
  s.homepage = 'https://github.com/SuperInstance/flux-conformance'
  s.metadata = {
    'source_code_uri' => 'https://github.com/SuperInstance/flux-conformance',
    'bug_tracker_uri' => 'https://github.com/SuperInstance/flux-conformance/issues',
    'changelog_uri' => 'https://github.com/SuperInstance/flux-conformance/blob/ruby-arbiter-gem/CHANGELOG.md'
  }
  # test/ and scripts/ ship on purpose: the suite must be runnable from the
  # installed copy (test_helper puts the gem's own lib on the load path), and the
  # regeneration path is part of the evidence, not build trivia.
  s.files = Dir['lib/**/*.rb'] + Dir['exe/*'] + Dir['data/**/*.json'] +
            Dir['test/**/*.rb'] + Dir['scripts/*'] +
            ['README.md', 'CHANGELOG.md', 'LICENSE']
  s.executables = ['flux-conformance']
  s.bindir = 'exe'
  s.required_ruby_version = '>= 3.0'
end
