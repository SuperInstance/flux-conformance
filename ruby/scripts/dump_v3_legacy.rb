#!/usr/bin/env ruby
# frozen_string_literal: true

# Deterministic dump of the flux-asm 0.1.0 "FLUX ISA v3.0" opcode table.
#
# This is the SAME dump definition the flux-asm 0.2.0 lane pinned (data/v3_legacy.json,
# sha256 41327b637f6c81678a5283bf128e38036cd71717fa42a8eeee421422...), kept output-identical
# on purpose: `rake regenerate` on this gem must reproduce the bytes the rest of the
# ecosystem pinned, byte for byte, or the pins mean nothing. Only the repo-locating
# logic differs from the lane's copy (an optional checkout path argument).
#
# The table is NON-CANONICAL: it matches neither System A (opcodes.py) nor canonical
# System B (isa_unified.py). It is retained verbatim as evidence of the third dialect
# and for continuity with artifacts assembled by flux-asm 0.1.0.
#
# Usage (from the gem root):  ruby scripts/dump_v3_legacy.rb [FLUXASM_CHECKOUT]

require 'json'

FLUXASM = ARGV[0] || File.expand_path('../flux-asm', __dir__)
PINNED_COMMIT = '93e6c8b' # merge commit of PR #1; the tree the 0.1.0 gem was built from
SRC_FILE = 'lib/flux-asm/opcodes.rb'

def git(*args)
  out = IO.popen(['git', '-C', FLUXASM, *args], &:read)
  abort "git #{args.join(' ')} failed" unless $?.success?

  out.strip
end

src = git('show', "#{PINNED_COMMIT}:#{SRC_FILE}")
abort "git show failed for #{PINNED_COMMIT}:#{SRC_FILE}" if src.empty?
blob = git('rev-parse', "#{PINNED_COMMIT}:#{SRC_FILE}")
commit = git('rev-parse', PINNED_COMMIT)
url = git('config', '--get', 'remote.origin.url')

sandbox = Module.new
sandbox.module_eval(src, SRC_FILE, 1)
table = sandbox::Flux::OPCODES

ops = table.map do |code, (mnemonic, category, format)|
  { 'code' => code, 'mnemonic' => mnemonic, 'category' => category, 'format' => format }
end.sort_by { |o| o['code'] }

out = {
  'profile' => 'v3_legacy',
  'canonical' => false,
  'status' => 'NON-CANONICAL third dialect shipped as flux-asm 0.1.0 ("FLUX ISA v3.0"). ' \
              'Matches neither flux-runtime System A nor canonical System B. Bytes only ' \
              "execute on this gem's own reference VM; kept for continuity with flux-asm " \
              '0.1.0 artifacts.',
  'provenance' => {
    'repo' => url,
    'commit' => commit,
    'file' => SRC_FILE,
    'file_blob_sha1' => blob,
    'symbol' => 'Flux::OPCODES (flux-asm 0.1.0)'
  },
  'entry_count' => ops.length,
  'ops' => ops
}
puts JSON.pretty_generate(out.sort.to_h)
