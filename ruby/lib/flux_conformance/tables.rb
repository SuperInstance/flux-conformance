# frozen_string_literal: true

require 'json'

module FluxConformance
  # One opcode-table entry, as carried in the committed dumps.
  Entry = Struct.new(:code, :mnemonic, :format, :operands, :category, :reserved,
                     :confidence, :desc, keyword_init: true) do
    def reserved?
      reserved == true
    end
  end

  # A pinned opcode table plus the analysis the arbiter needs: name<->byte
  # bijectivity, collisions, gaps, format-class consistency, and diffs against
  # another table. Tables are pure data: this class never executes anything.
  #
  # Canonical format classes (from flux-runtime isa_unified.py FormatType, pinned
  # in data/tables/system_b.json "formats"): A=1 B=2 C=2 D=3 E=4 F=4 G=5 bytes.
  # Operand strings the canonical table uses, and the byte widths their fields
  # occupy after the opcode byte:
  #   "-"                -> none
  #   "rd"               -> u8
  #   "imm8"             -> i8
  #   "rd, imm8"         -> u8 + i8
  #   "rd, rs1, rs2"     -> u8 + u8 + u8
  #   "rd, rs1, -"       -> u8 + u8 + pad
  #   "rd, imm16"        -> u8 + i16 (big-endian)
  #   "rd, rs1, imm16"   -> u8 + u8 + i16 (big-endian)
  class Table
    # Format size map. Only the canonical profile declares one; others inherit
    # it as a question, never as an assertion (nil => "this table does not
    # declare instruction widths").
    FORMAT_SIZES = { 'A' => 1, 'B' => 2, 'C' => 2, 'D' => 3, 'E' => 4, 'F' => 4, 'G' => 5 }.freeze

    # operand string -> [fields], where a field is [name, width_bytes]
    OPERAND_CLASSES = {
      '-' => [],
      'rd' => [['rd', 1]],
      'imm8' => [['imm8', 1]],
      'rd, imm8' => [['rd', 1], ['imm8', 1]],
      'rd, rs1, rs2' => [['rd', 1], ['rs1', 1], ['rs2', 1]],
      'rd, rs1, -' => [['rd', 1], ['rs1', 1], ['pad', 1]],
      'rd, imm16' => [['rd', 1], ['imm16', 2]],
      'rd, rs1, imm16' => [['rd', 1], ['rs1', 1], ['imm16', 2]]
    }.freeze

    # Which operand strings are legal per canonical format class.
    FORMAT_OPERANDS = {
      'A' => ['-'],
      'B' => ['rd'],
      'C' => ['imm8'],
      'D' => ['rd, imm8'],
      'E' => ['rd, rs1, rs2', 'rd, rs1, -'],
      'F' => ['rd, imm16', '-'],
      'G' => ['rd, rs1, imm16', '-']
    }.freeze

    attr_reader :name, :profile, :canonical, :status, :provenance, :format_sizes,
                :endianness, :entries, :raw

    def self.load(path, name: nil)
      raise ManifestError, "table file missing: #{path}" unless File.file?(path)

      from_h(JSON.parse(File.read(path)), name: name || File.basename(path, '.json'), path: path)
    end

    def self.from_h(doc, name:, path: nil)
      entries = doc.fetch('ops').map do |o|
        Entry.new(code: o.fetch('code'), mnemonic: o.fetch('mnemonic'),
                  format: o['format'], operands: o['operands'], category: o['category'],
                  reserved: o['reserved'] == true, confidence: o['confidence'] == true,
                  desc: o['desc'])
      end
      new(name: name, profile: doc['profile'] || name, canonical: doc['canonical'] == true,
          status: doc['status'], provenance: doc['provenance'],
          format_sizes: doc['formats'], endianness: doc['endianness'],
          entries: entries, raw: doc, path: path)
    end

    def initialize(name:, profile:, canonical:, status:, provenance:, format_sizes:,
                   endianness:, entries:, raw:, path: nil)
      @name = name
      @profile = profile
      @canonical = canonical
      @status = status
      @provenance = provenance
      @format_sizes = format_sizes && format_sizes.transform_keys(&:to_s).transform_values(&:to_i)
      @endianness = endianness
      @entries = entries
      @raw = raw
      @path = path
      index!
    end

    def canonical?
      canonical
    end

    def entry_count
      entries.length
    end

    def code_counts
      @code_counts
    end

    def mnemonic_counts
      @mnemonic_counts
    end

    # code -> first entry (nil when the code is unclaimed)
    def entry_for(code)
      @by_code[code]
    end

    def code_for(mnemonic)
      @by_mnemonic[mnemonic]
    end

    # Mnemonic lookup that refuses instead of returning nil - the encoder and VM
    # use this so an absent mnemonic is a loud error, never a silent 0-byte.
    def entry_for_mnemonic(mnemonic)
      entry_for(@by_mnemonic[mnemonic]) ||
        raise(EncodeError, "#{name} table has no mnemonic #{mnemonic}".dup)
    end

    # Alias kept for readability at call sites in Encoder/VM.
    alias entry_for_code_or_raise entry_for_mnemonic

    def size_for(format)
      return nil if format.nil?

      (format_sizes || Table::FORMAT_SIZES)[format.to_s]
    end

    # code -> mnemonic, first-wins. Use #code_collisions to see the duplicates.
    def code_to_mnemonic
      @by_code.each_with_object({}) { |(c, e), h| h[c] = e.mnemonic }
    end

    def mnemonic_to_code
      @by_mnemonic.dup
    end

    def defined_entries
      entries.reject(&:reserved?)
    end

    def reserved_entries
      entries.select(&:reserved?)
    end

    # Entries claiming a code more than once, as [code, [mnemonics]].
    def code_collisions
      code_counts.select { |_c, n| n > 1 }.map { |c, _| [c, entries.select { |e| e.code == c }.map(&:mnemonic)] }
    end

    # Mnemonics claiming more than one code, as [mnemonic, [codes]].
    def mnemonic_collisions
      mnemonic_counts.select { |_m, n| n > 1 }.map { |m, _| [m, entries.select { |e| e.mnemonic == m }.map(&:code)] }
    end

    # 1:1 name<->byte? Both directions must be collision-free.
    def bijective?
      code_collisions.empty? && mnemonic_collisions.empty?
    end

    # Contiguous unclaimed code ranges, given the table's own address space.
    def gaps(limit = nil)
      limit ||= (entries.map(&:code).max || 0)
      claimed = @by_code.keys
      out = []
      run = nil
      (0..limit).each do |c|
        if claimed.include?(c)
          out << run if run
          run = nil
        else
          run ||= [c, c]
          run[1] = c
        end
      end
      out << run if run
      out
    end

    def gap_count(limit = nil)
      gaps(limit).sum { |a, b| b - a + 1 }
    end

    def claims?(code)
      !@by_code.key?(code)
    end

    # Per-entry format/operand-class consistency, as a list of issue strings.
    # Only meaningful for tables that declare formats; callers gate on
    # #declares_formats?.
    def format_class_issues
      issues = []
      entries.each do |e|
        issues << "0x#{fmt_hex(e.code)} #{e.mnemonic}: no format declared" if e.format.nil? || e.format.to_s.empty?
        next if e.format.nil?

        fmt = e.format.to_s
        unless FORMAT_SIZES.key?(fmt)
          issues << "0x#{fmt_hex(e.code)} #{e.mnemonic}: format #{fmt} is not a canonical format class (A-G)"
          next
        end
        next if e.operands.nil? # target exposes format classes but not operand strings

        ops = e.operands.to_s
        unless OPERAND_CLASSES.key?(ops)
          issues << "0x#{fmt_hex(e.code)} #{e.mnemonic}: operand string #{ops.inspect} is not a known operand class"
          next
        end
        allowed = FORMAT_OPERANDS[fmt]
        issues << "0x#{fmt_hex(e.code)} #{e.mnemonic}: operand string #{ops.inspect} is not used by format #{fmt} (#{allowed.join(' | ')})" unless allowed.include?(ops)
        next if e.reserved? # reserved slots carry a format tag with no operands by design

        width = 1 + OPERAND_CLASSES[ops].sum { |_f, w| w }
        issues << "0x#{fmt_hex(e.code)} #{e.mnemonic}: format #{fmt} declares #{FORMAT_SIZES[fmt]} bytes but its operands need #{width}" if FORMAT_SIZES[fmt] != width
      end
      issues
    end

    # Entries whose operand class carries an imm16 field (endianness-sensitive).
    def imm16_entries
      entries.select { |e| OPERAND_CLASSES[e.operands.to_s]&.any? { |f, _| f == 'imm16' } } || []
    end

    # Same entries, same names, same bytes, same order-independent content.
    def equal_table?(other)
      mine = entries.map { |e| [e.code, e.mnemonic] }.sort
      theirs = other.entries.map { |e| [e.code, e.mnemonic] }.sort
      mine == theirs
    end

    def declares_formats?
      !format_sizes.nil?
    end

    # Does this table tell an auditor anything about instruction WIDTHS? Either a
    # format-size map (canonical dumps) or per-entry format classes (a live gem
    # capture). A table that carries neither cannot be graded on format classes,
    # and saying so is the honest result - not a pass, not a fail.
    def declares_format_classes?
      return true unless format_sizes.nil?

      entries.any? { |e| e.format && !e.format.to_s.empty? }
    end

    def operand_strings_exposed?
      entries.any? { |e| e.operands && !e.operands.to_s.empty? }
    end

    # Per-code format-class disagreements with another table (shared codes only).
    def format_class_diff(other)
      mine = @by_code
      theirs = other.instance_variable_get(:@by_code)
      (mine.keys & theirs.keys).sort.filter_map do |c|
        a = mine[c].format.to_s
        b = theirs[c].format.to_s
        next if a.empty? || b.empty? || a == b

        { code: format('0x%02X', c), self: a, other: b, mnemonic: mine[c].mnemonic }
      end
    end

    # Structured diff against another table (self = this, other = theirs).
    # shared   : codes both claim
    # only_self / only_other : codes one side claims
    # renamed  : codes both claim with different mnemonics
    def diff(other)
      mine = @by_code
      theirs = other.instance_variable_get(:@by_code)
      shared = (mine.keys & theirs.keys).sort
      {
        shared: shared.length,
        only_self: (mine.keys - theirs.keys).sort,
        only_other: (theirs.keys - mine.keys).sort,
        renamed: shared.reject { |c| mine[c].mnemonic == theirs[c].mnemonic }
                  .map { |c| { code: c, self: mine[c].mnemonic, other: theirs[c].mnemonic } }
      }
    end

    def to_h
      { name: name, profile: profile, canonical: canonical?, entry_count: entry_count,
        defined_count: defined_entries.length, reserved_count: reserved_entries.length,
        bijective: bijective?, provenance: provenance }
    end

    private

    def index!
      @by_code = {}
      @code_counts = Hash.new(0)
      @mnemonic_counts = Hash.new(0)
      @by_mnemonic = {}
      entries.sort_by(&:code).each do |e|
        @code_counts[e.code] += 1
        @mnemonic_counts[e.mnemonic] += 1
        @by_code[e.code] ||= e
        @by_mnemonic[e.mnemonic] ||= e.code
      end
    end

    def fmt_hex(c)
      format('%02X', c)
    end
  end
end
