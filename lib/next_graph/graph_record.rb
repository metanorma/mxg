# frozen_string_literal: true

require "json"

module NextGraph
  # A config record — an ordered key → value record. The YAML loader turns
  # every config mapping into a GraphRecord (a mapping → a record, a
  # sequence → an array of converted values), so the configuration stays
  # classes all the way through the graph: no hashes in NextGraph.
  #
  # A GraphRecord is the one generic record for config-shaped data: a data
  # source entry, a `models:` entry, a processor method declaration, an arg
  # map, an arg schema, an input port binding map, a set of counts.
  class GraphRecord
    include Enumerable

    def initialize(pairs = [])
      @pairs = pairs
    end

    # recursively convert a parsed YAML value into records
    def self.from(value)
      case value
      when GraphRecord then value
      when Array then value.map { |v| from(v) }
      when Hash then new(value.map { |k, v| [k, from(v)] })
      else value
      end
    end

    def [](key)
      pair = @pairs.find { |k, _| k == key }
      pair && pair[1]
    end

    def fetch(key, *default)
      if key?(key)
        self[key]
      elsif default.any?
        default.first
      else
        raise KeyError, "key not found: #{key.inspect}"
      end
    end

    def key?(key)
      @pairs.any? { |k, _| k == key }
    end

    def keys
      @pairs.map(&:first)
    end

    def values
      @pairs.map(&:last)
    end

    # a new record with the other record's pairs overriding this record's
    def merge(other)
      return self if other.nil?

      pairs = @pairs.dup
      other.each do |key, value|
        index = pairs.index { |k, _| k == key }
        if index
          pairs[index] = [key, value]
        else
          pairs << [key, value]
        end
      end
      self.class.new(pairs)
    end

    def size
      @pairs.size
    end

    def empty?
      @pairs.empty?
    end

    def each(&block)
      @pairs.each { |k, v| block.call(k, v) }
    end

    def each_key(&block)
      @pairs.each { |k, _| block.call(k) }
    end

    def to_json(*args)
      "{" + @pairs.map { |k, v| "#{k.to_s.to_json}: #{v.to_json(*args)}" }.join(", ") + "}"
    end
  end
end
