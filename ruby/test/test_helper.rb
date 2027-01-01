# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))

require 'minitest/autorun'
require 'json'
require 'digest'
require 'tmpdir'
require 'fileutils'
require 'stringio'
require 'flux_conformance'

DATA_DIR = File.expand_path('../data', __dir__)

# Shared helpers: the suite must pass on a box with nothing installed beyond Ruby,
# so anything that needs a target gem is exercised through the committed captures
# and marked as a live check when the gem happens to be present.
module SuiteHelpers
  def capture(path)
    FluxConformance::Table.load(File.join(DATA_DIR, path), name: File.basename(path, '.json'))
  end

  def sifrt_capture
    capture('targets/superinstance_flux_runtime_1_0_0.json')
  end

  def flux_asm_010_capture
    capture('targets/flux_asm_0_1_0.json')
  end

  def canonical
    FluxConformance.canonical_table
  end

  def capture_io_lines
    out = StringIO.new
    old = $stdout
    $stdout = out
    yield
    out.string.lines
  ensure
    $stdout = old
  end
end

Minitest::Test.include(SuiteHelpers)
