# frozen_string_literal: true

require 'json'

module FluxConformance
  # Committed build-time goldens.
  #
  # Each record holds the arbiter-encoded canonical bytes for one probe program
  # and the post-execution state the flux-runtime Python oracle produced for
  # those exact bytes, plus the arbiter's own recomputation. Both must agree
  # (data/receipts/golden_cross_validation.json records that they do) before any
  # target is judged.
  #
  # Nothing in this class runs Python. Check-time expectations come from the
  # arbiter VM, cross-checked against these committed records.
  class Goldens
    FLOAT_TOLERANCE = 1e-9

    attr_reader :profile, :provenance, :records

    def self.load(path)
      raise ManifestError, "golden file missing: #{path}" unless File.file?(path)

      doc = JSON.parse(File.read(path))
      new(doc)
    end

    def initialize(doc)
      @doc = doc
      @profile = doc['profile']
      @provenance = doc['provenance']
      @records = doc['probes'].to_h { |p| [p['id'], p] }.freeze
    end

    def ids
      @doc['probes'].map { |p| p['id'] }
    end

    def record(id)
      @records[id]
    end

    def bytes_for(id)
      r = @records[id] or raise Error, "no golden for probe #{id}"

      [r['bytes_hex'].split(/\s+/).map { |h| h.to_i(16) }.pack('C*')].first
    end

    def expectation(id)
      r = @records[id] or raise Error, "no golden for probe #{id}"

      r['expectation']
    end

    def oracle_expectation(id)
      r = @records[id] or raise Error, "no golden for probe #{id}"

      r['oracle']
    end

    def arbiter_expectation(id)
      r = @records[id] or raise Error, "no golden for probe #{id}"

      r['arbiter']
    end

    # Compare a target's post-run state with the committed expectation.
    #
    # Only what the target actually exposes is compared, and the comparison reports
    # the coverage it achieved so a VM with a smaller register bank or fewer flags
    # cannot look better than it is. Hard assertions (never skipped): halt parity,
    # "no error where the golden expects none", gp/fp over the overlapping bank,
    # every flag the target exposes, and SP when the target's model declares SP
    # parity as part of its contract.
    def self.compare(expected, actual, assert_sp: true, tolerance: FLOAT_TOLERANCE)
      issues = []
      coverage = {}

      want_gp = expected['gp'] || []
      got_gp = actual['gp'] || []
      n_gp = [want_gp.length, got_gp.length].min
      n_gp.times do |i|
        want = want_gp[i]
        got = got_gp[i]
        issues << "gp[#{i}] expected #{want}, got #{got.inspect}" unless got == want
      end
      coverage['gp'] = n_gp
      issues << "target exposes #{got_gp.length} gp registers, the canonical bank is #{want_gp.length}" if got_gp.length != want_gp.length

      want_fp = expected['fp'] || []
      got_fp = actual['fp'] || []
      n_fp = [want_fp.length, got_fp.length].min
      n_fp.times do |i|
        want = want_fp[i]
        got = got_fp[i]
        ok = got.is_a?(Numeric) && (got.to_f - want.to_f).abs <= tolerance
        issues << "fp[#{i}] expected #{want}, got #{got.inspect}" unless ok
      end
      coverage['fp'] = n_fp

      want_flags = expected['flags'] || {}
      got_flags = actual['flags'] || {}
      compared = []
      want_flags.each do |k, want|
        next unless got_flags.key?(k)

        compared << k
        issues << "flag #{k} expected #{want}, got #{got_flags[k].inspect}" unless got_flags[k] == want
      end
      coverage['flags'] = compared

      issues << "halted expected #{expected['halted']}, got #{actual['halted'].inspect}" if actual['halted'] != expected['halted']
      issues << "error expected #{expected['error'].inspect}, got #{actual['error'].inspect}" if actual['error'] != expected['error']
      issues << "sp expected #{expected['sp']}, got #{actual['sp'].inspect}" if assert_sp && actual['sp'] != expected['sp']
      [issues, coverage]
    end
  end
end
