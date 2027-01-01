# frozen_string_literal: true

require_relative 'test_helper'

# Tier 0 has to hold before anything else can be trusted: the tables this gem ships
# are the basis of every verdict, so they are pinned by sha256 and re-hashed.
# The three table pins are the same values the flux-asm 0.2.0 lane carries, which is
# what keeps the ecosystem on one definition of "canonical".
class TestDataIntegrity < Minitest::Test
  PINS = {
    'tables/system_b.json' => 'feb79ef587df7ace38c4d2d754d22168c57b53846f39739ccfeeeff5ca3ed790',
    'tables/system_a.json' => '54c305bf7973588356f318e4ef9a6729fa1aa9270b9a0f0806614e4f20d1de90',
    'tables/v3_legacy.json' => '41327b637f6c81678a5283bf128e38036cd71717fa42a8eeee42142d8032025b'
  }.freeze

  def setup
    @manifest = FluxConformance::Manifest.instance
  end

  def test_manifest_verifies_every_pinned_file
    rows = @manifest.verify
    refute_empty rows
    bad = rows.reject { |r| r[:ok] }
    assert_empty bad, "pinned data files that no longer hash to their pin: #{bad.map { |b| b[:path] }.join(', ')}"
  end

  def test_verify_bang_raises_on_tamper
    Dir.mktmpdir do |dir|
      FileUtils.cp_r(File.join(DATA_DIR, '.'), dir)
      File.write(File.join(dir, 'tables', 'system_b.json'), '{"tampered": true}')
      m = FluxConformance::Manifest.instance(dir)
      err = assert_raises(FluxConformance::ManifestError) { m.verify! }
      assert_match(/tables\/system_b\.json/, err.message)
      assert_match(/expected feb79ef5/, err.message)
    end
  end

  def test_ecosystem_pins_match
    PINS.each do |rel, want|
      path = File.join(DATA_DIR, rel)
      assert File.file?(path), "missing #{rel}"
      assert_equal want, Digest::SHA256.file(path).hexdigest, "#{rel} drifted from the ecosystem pin"
    end
  end

  def test_no_unpinned_data_files
    on_disk = Dir.glob(File.join(DATA_DIR, '**', '*.json')).map { |p| p.sub("#{DATA_DIR}/", '') }
    unpinned = on_disk.reject { |rel| @manifest.entry(rel) || rel == 'manifest.json' }
    assert_empty unpinned, "data files not covered by the manifest: #{unpinned.join(', ')}"
  end

  def test_every_pinned_file_records_provenance_and_generator
    @manifest.entries.each do |e|
      refute_nil e.role, "#{e.path} has no role"
      refute_nil e.source, "#{e.path} has no source"
      refute_nil e.generator, "#{e.path} has no generator"
    end
  end

  def test_tables_load_with_expected_shapes
    b = FluxConformance.tables['system_b']
    a = FluxConformance.tables['system_a']
    v3 = FluxConformance.tables['v3_legacy']
    assert_equal 256, b.entry_count
    assert_equal 131, a.entry_count
    assert_equal 36, v3.entry_count
    assert b.canonical?, 'system_b must be flagged canonical'
    refute a.canonical?
    refute v3.canonical?
    assert_equal({ 'A' => 1, 'B' => 2, 'C' => 2, 'D' => 3, 'E' => 4, 'F' => 4, 'G' => 5 }, b.format_sizes)
    assert_match(/big-endian/, b.endianness)
  end

  def test_goldens_and_receipts_are_committed_and_parseable
    %w[goldens/system_b_probes.json goldens/system_a_probes.json
       receipts/verdicts.json receipts/golden_cross_validation.json
       fixtures/v3_harm.json].each do |rel|
      path = File.join(DATA_DIR, rel)
      assert File.file?(path), "missing committed data: #{rel}"
      JSON.parse(File.read(path))
    end
  end
end
