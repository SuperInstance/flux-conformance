# frozen_string_literal: true

require 'json'

# Byte-stable JSON writing for every committed data file: keys sorted
# recursively, fixed indent, no timestamps, trailing newline. Determinism here is
# what makes the manifest pins meaningful - a data file that reorders itself on
# every regeneration cannot be pinned, and an unpinnable table cannot arbitrate.
module JsonStable
  class << self
    def deep_sort(obj)
      case obj
      when Hash
        obj.map { |k, v| [k.to_s, deep_sort(v)] }.sort_by { |k, _| k }.to_h
      when Array
        obj.map { |v| deep_sort(v) }
      else
        obj
      end
    end

    def write(path, obj)
      require 'fileutils'
      FileUtils.mkdir_p(File.dirname(path))
      text = JSON.pretty_generate(deep_sort(obj)) + "\n"
      File.write(path, text)
      text.bytesize
    end

    def text(obj)
      JSON.pretty_generate(deep_sort(obj)) + "\n"
    end
  end
end
