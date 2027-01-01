# frozen_string_literal: true

module FluxConformance
  # Target implementations the arbiter can be pointed at.
  #
  # A target is a capability bundle: a table (live or captured), optionally a VM,
  # a disassembler, an assembler. Any capability a target lacks is recorded as
  # not_run with the reason - a missing capability never becomes a pass, and the
  # tiers that DO run stay meaningful on their own.
  module Targets
    Target = Struct.new(
      :name,            # CLI name, e.g. "flux-asm-0.2.0"
      :summary,         # one line for --list
      :dialect,         # which numbering this implementation actually ships
      :profile,         # pinned profile whose probes it is judged against
      :declared_profile,# pinned profile it CLAIMS to implement (nil = none)
      :version,         # implementation version, when known
      :live,            # true when the real implementation was loaded
      :reason,          # why not live (or why a tier is limited)
      :table,           # Table (live or captured) or nil
      :table_source,    # 'live' | 'pinned-capture' | nil
      :sp_contract,     # does SP parity form part of this VM's contract?
      :vm,              # callable(bytes) -> state hash, or nil
      :disassembler,    # callable(bytes) -> {mnemonic:}, or nil
      :assembler,       # callable(source) -> bytes, or nil
      :notes,
      keyword_init: true
    ) do
      def live?
        live == true
      end

      def capabilities
        { table: !table.nil?, vm: !vm.nil?, disassembler: !disassembler.nil?, assembler: !assembler.nil? }
      end

      def to_h
        { name: name, summary: summary, dialect: dialect, profile: profile,
          declared_profile: declared_profile, version: version, live: live?,
          reason: reason, table_source: table_source, table_entries: table&.entry_count,
          sp_contract: sp_contract, capabilities: capabilities, notes: notes }
      end
    end

    # name => module responding to .build(opts) -> Target
    REGISTRY = {}

    class << self
      def register(name, mod)
        REGISTRY[name] = mod
      end

      def build(name, opts = {})
        mod = REGISTRY[name] or
          raise Error, "unknown target #{name.inspect} (known: #{REGISTRY.keys.sort.join(', ')})"

        mod.build(opts.merge(name: name))
      end

      # Activate a specific gem version in this process. Returns [ok, detail]:
      # a missing gem is a normal not_run condition (the shipped gem has zero
      # dependencies and does not require any target to be installed).
      def activate(gem_name, version = nil, feature = gem_name)
        found = Gem::Specification.find_all_by_name(gem_name, version).first
        return [false, "gem #{gem_name}#{version ? " #{version}" : ''} is not installed on this load path"] if found.nil?

        gem gem_name, version
        require feature
        [true, found.version.to_s]
      rescue Gem::LoadError, LoadError => e
        [false, "#{gem_name}: #{e.class}: #{e.message}"]
      end

      # Normalize an exception raised by a target VM into the shape goldens use.
      def normalize_error(e)
        "#{e.class.name.split('::').last}: #{e.message}"
      end

      # Parse a disassembler's textual output into a mnemonic.
      #
      # Both shapes seen in the wild are handled: flux-asm prints
      # "ADD       R3, R1, R2", superinstance-flux-runtime prints
      # "    00000000: IMov R3, R5". A target whose output cannot be parsed is
      # reported as unrecognised rather than as agreement.
      def mnemonic_from_line(line)
        return nil if line.nil?

        first = line.to_s.lines.first.to_s.strip
        return nil if first.empty?

        first = first.sub(/\A[0-9A-Fa-f]+:\s*/, '')
        first = first.sub(/\A[0-9A-Fa-f]{2}\s+/, '') # some printers lead with the raw byte
        tok = first.split(/\s+/).first
        return nil if tok.nil? || tok.empty?

        tok
      end
    end
  end
end
