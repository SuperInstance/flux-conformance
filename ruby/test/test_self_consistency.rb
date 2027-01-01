# frozen_string_literal: true

require_relative 'test_helper'

# The independence claim, as a test: the arbiter re-encodes every probe program from
# its pinned tables, re-executes the committed bytes on its OWN VM, and must land on
# the states the Python oracle recorded at build time. If these tests ever fail, the
# gem is disagreeing with its own committed evidence and must not ship verdicts.
class TestSelfConsistency < Minitest::Test
  def test_selftest_passes_for_both_profiles
    %w[system_b system_a].each do |profile|
      results = FluxConformance::Checks::SelfTest.run(profile: profile)
      failures = results.select { |r| r.pass == false }
      assert_empty failures, "self-test failures for #{profile}: " +
                             failures.map { |f| "#{f.name}: #{f.detail}" }.join(' | ')
      assert_equal 3, results.length, 'encoder / VM / recorded-block checks'
    end
  end

  def test_arbiter_vm_reproduces_every_golden
    %w[system_b system_a].each do |profile|
      goldens = FluxConformance::Goldens.load(File.join(DATA_DIR, 'goldens', "#{profile}_probes.json"))
      FluxConformance::Probes.by_profile(profile).each do |probe|
        bytes = goldens.bytes_for(probe.id)
        vm = FluxConformance::VM.new(FluxConformance.tables.fetch(profile))
        vm.load(bytes)
        vm.run
        issues, coverage = FluxConformance::Goldens.compare(goldens.expectation(probe.id), vm.state_hash,
                                                            assert_sp: probe.assert_sp)
        assert_empty issues, "#{probe.id}: #{issues.join('; ')}"
        assert_operator coverage['gp'], :>=, 16, 'full gp bank compared'
        assert_equal %w[carry overflow sign zero].sort, coverage['flags'].sort
      end
    end
  end

  def test_cross_validation_receipt_says_agree
    doc = JSON.parse(File.read(File.join(DATA_DIR, 'receipts', 'golden_cross_validation.json')))
    assert_equal 'AGREE', doc['verdict']
    assert_equal false, doc['python_at_check_time']
    doc['profiles'].each do |s|
      assert_empty s['problems']
      assert_equal s['probes'], s['bytes_reproduced']
      assert_equal s['probes'], s['states_reproduced']
    end
  end

  def test_harm_fixture_is_reproduced_by_the_arbiter_vm
    doc = JSON.parse(File.read(File.join(DATA_DIR, 'fixtures', 'v3_harm.json')))
    bytes = [doc['bytes_hex'].gsub(/\s+/, '')].pack('H*')
    assert_equal '31 00 05 00 01 00 00 00 51 00 00 00', doc['bytes_hex']

    vm = FluxConformance::VM.new(canonical)
    vm.load(bytes)
    vm.run
    assert vm.halted?
    assert_nil vm.state_hash['error'], 'the canonical VM raises nothing: that is the harm'
    assert_equal 3, vm.state_hash['cycles'], 'FSUB / NOP / HALT'
    vm.state_hash['gp'].each_with_index do |v, i|
      next if i == 11 # R11 is the SP alias, base 65536

      assert_equal 0, v, "gp[#{i}] must be zero after the silent misexecution"
    end
  end
end
