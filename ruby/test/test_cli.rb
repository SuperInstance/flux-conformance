# frozen_string_literal: true

require_relative 'test_helper'

# The CLI is part of the deliverable (`gem install flux-conformance &&
# flux-conformance check`), so it is tested in-process, with the target limited to
# the arbiter itself - the only target that needs nothing installed.
class TestCLI < Minitest::Test
  def cli(*argv)
    out = StringIO.new
    old = $stdout
    $stdout = out
    code = FluxConformance::CLI.run(argv)
    [code, out.string]
  ensure
    $stdout = old
  end

  def test_version
    code, out = cli('version')
    assert_equal FluxConformance::CLI::EXIT_OK, code
    assert_equal FluxConformance::VERSION, out.strip
  end

  def test_help_and_usage_exit_codes
    assert_equal FluxConformance::CLI::EXIT_OK, cli('help').first
    assert_equal FluxConformance::CLI::EXIT_USAGE, cli('bogus-command').first
    assert_equal FluxConformance::CLI::EXIT_USAGE, cli('check', '--target', 'not-a-target').first
  end

  def test_tables_lookup
    _code, out = cli('tables', '--code', '0x20')
    assert_match(/ADD/, out)
    assert_match(/format E/, out)
    _code, out2 = cli('tables', '--profile', 'system_a', '--code', '0x80')
    assert_match(/HALT/, out2)
    _code, out3 = cli('tables')
    assert_match(/256 entries/, out3)
    assert_match(/0x00 +HALT/, out3)
  end

  def test_decode_names_canonical_bytes
    code, out = cli('decode', '18 01 03 20 03 01 02 00')
    assert_equal FluxConformance::CLI::EXIT_OK, code
    assert_match(/MOVI/, out)
    assert_match(/ADD/, out)
    assert_match(/HALT/, out)
  end

  def test_decode_flags_a_foreign_dialect_byte
    # 0x31 is FSUB in canonical System B; flux-asm 0.1.0 called it MOVI and
    # superinstance-flux-runtime calls it INot. That one byte is the harm fixture's
    # first instruction, so decoding it both ways shows the whole problem.
    _code, out = cli('decode', '31 00 05 00')
    assert_match(/FSUB/, out)
    _code, v3out = cli('decode', '31 00 05 00', '--profile', 'v3_legacy')
    assert_match(/MOVI/, v3out)
  end

  def test_decode_rejects_bad_input
    assert_equal FluxConformance::CLI::EXIT_USAGE, cli('decode', 'zz').first
    assert_equal FluxConformance::CLI::EXIT_USAGE, cli('decode', '1').first
  end

  def test_selftest_command
    code, out = cli('selftest')
    assert_equal FluxConformance::CLI::EXIT_OK, code
    assert_match(/canonical probe bytes reproduce from the pinned table/, out)
    assert_match(/arbiter VM reproduces the committed goldens/, out)
  end

  def test_check_arbiter_passes
    code, out = cli('check', '--target', 'arbiter-self')
    assert_equal FluxConformance::CLI::EXIT_OK, code
    assert_match(/^verdict PASS/, out)
    assert_match(/VERDICT MATRIX/, out)
  end

  def test_check_json_is_machine_readable
    code, out = cli('check', '--target', 'arbiter-self', '--json')
    assert_equal FluxConformance::CLI::EXIT_OK, code
    doc = JSON.parse(out)
    assert_equal FluxConformance::VERSION, doc['gem_version']
    assert_equal 'PASS', doc['reports'][0]['verdict']
    assert_equal 'arbiter-self', doc['reports'][0]['target']['name']
  end

  def test_tier_filter
    code, out = cli('check', '--target', 'arbiter-self', '--tier', 'refusal')
    assert_equal FluxConformance::CLI::EXIT_OK, code
    assert_match(/\[refusal\]/, out)
    refute_match(/\[behavior\]/, out)
  end

  def test_verdicts_command_prints_committed_matrix
    code, out = cli('verdicts')
    assert_equal FluxConformance::CLI::EXIT_OK, code
    assert_match(/superinstance-flux-runtime-1\.0\.0/, out)
    assert_match(/FAIL/, out)
  end
end
