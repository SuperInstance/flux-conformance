# frozen_string_literal: true

module FluxConformance
  module Checks
    # Tier 0: is the arbiter's own evidence intact?
    #
    # Every verdict rests on the pinned tables, so the pinned files are re-hashed
    # before anything is asserted. A manifest pin that no longer matches its file
    # fails the run regardless of which target is being checked.
    module DataIntegrity
      TIER = 'data-integrity'

      class << self
        def run(manifest)
          rows = manifest.verify
          out = rows.map do |r|
            if r[:ok]
              Result.passed(TIER, "sha256 #{r[:path]}", "#{r[:expected][0, 12]}... #{r[:bytes]}B")
            elsif r[:actual].nil?
              Result.failed(TIER, "sha256 #{r[:path]}", 'file missing but pinned in manifest')
            else
              Result.failed(TIER, "sha256 #{r[:path]}", "pinned #{r[:expected]}, got #{r[:actual]}")
            end
          end
          unpinned = Dir.glob(File.join(manifest.data_dir, '**', '*.json')).map do |p|
            p.sub("#{manifest.data_dir}/", '')
          end.reject { |rel| manifest.entry(rel) || rel == 'manifest.json' }
          out << Result.failed(TIER, 'no unpinned data files',
                               "#{unpinned.length} data file(s) not pinned in manifest: #{unpinned.sort.join(', ')}") unless unpinned.empty?
          out << Result.passed(TIER, 'no unpinned data files',
                               "#{rows.length} file(s) pinned and verified") if unpinned.empty?
          out
        rescue ManifestError => e
          [Result.failed(TIER, 'manifest readable', e.message)]
        end
      end
    end
  end
end
