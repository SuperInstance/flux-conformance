# frozen_string_literal: true

module FluxConformance
  module Checks
    # One assertion outcome. `pass` is true/false; nil means the check could not
    # be run against this target (no VM, no decoder, wrong version) - recorded as
    # not_run so a missing capability never looks like a conformance pass.
    Result = Struct.new(:tier, :name, :pass, :detail, :evidence, keyword_init: true) do
      def self.passed(tier, name, detail = nil, evidence = nil)
        new(tier: tier, name: name, pass: true, detail: detail, evidence: evidence)
      end

      def self.failed(tier, name, detail, evidence = nil)
        new(tier: tier, name: name, pass: false, detail: detail, evidence: evidence)
      end

      def self.not_run(tier, name, reason, evidence = nil)
        new(tier: tier, name: name, pass: nil, detail: reason, evidence: evidence)
      end

      def not_run?
        pass.nil?
      end

      def to_h
        h = { tier: tier, name: name, result: (not_run? ? 'not_run' : (pass ? 'pass' : 'fail')), detail: detail }
        h[:evidence] = evidence unless evidence.nil?
        h
      end
    end
  end
end
