# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # One precedence layer of flavor declarations: its level (engine, flavor,
  # taste, document, invocation) and its value record.
  class FlavorLayer
    attr_reader :level, :values

    def initialize(level:, values:)
      @level = level.to_sym
      @values = values
    end
  end

  # The result of resolving one declaration key across the precedence
  # layers: the winning layer, the value (nil when absent or shadowed) and
  # every layer that declared the key, lowest precedence first.
  class FlavorResolution
    attr_reader :key, :layer, :value, :candidates

    def initialize(key:, layer:, value:, candidates: [])
      @key = key
      @layer = layer
      @value = value
      @candidates = candidates
    end

    def found?
      !@layer.nil?
    end
  end

  # The flavor declaration precedence (mxg #32): engine < flavor < taste <
  # document < invocation. A higher layer always wins over every lower
  # layer; a layer that does not declare a key falls through to the next
  # lower layer. Values are GraphRecord trees (or hashes / a FlavorPackage,
  # whose declaration paths become the layer); nested keys resolve by
  # dotted path ("site.title") or key array.
  class FlavorPrecedence
    LEVELS = %i[engine flavor taste document invocation].freeze

    def initialize(engine: nil, flavor: nil, taste: nil, document: nil,
                   invocation: nil)
      values = {
        engine: engine,
        flavor: flavor,
        taste: taste,
        document: document,
        invocation: invocation,
      }
      @layers = LEVELS.map do |level|
        FlavorLayer.new(level: level, values: layer_record(values[level]))
      end
    end

    # the layers in precedence order, lowest precedence first
    attr_reader :layers

    def layer(level)
      @layers.find { |entry| entry.level == level.to_sym }
    end

    # resolve a key from the highest-precedence layer that declares it
    def resolve(key)
      resolution(key).value
    end

    def [](key)
      resolve(key)
    end

    # the level that supplies the resolved value (nil when absent)
    def source(key)
      resolution(key).layer
    end

    def resolution(key)
      path = key_path(key)
      candidates = []
      @layers.each do |entry|
        state, value = lookup(entry.values, path)
        candidates << [entry.level, value] if state == :found && !value.nil?
      end

      winner = nil
      winner_value = nil
      LEVELS.reverse_each do |level|
        state, value = lookup(layer(level).values, path)
        if state == :found
          next if value.nil?

          winner = level
          winner_value = value
          break
        elsif state == :shadowed
          winner = level
          winner_value = nil
          break
        end
      end

      FlavorResolution.new(
        key: path.join("."),
        layer: winner,
        value: winner_value,
        candidates: candidates
      )
    end

    # the deep merge of every layer, lowest precedence first
    def merged
      @layers.reduce(GraphRecord.new) do |result, entry|
        merge_records(result, entry.values)
      end
    end

    private

    def key_path(key)
      case key
      when Array then key.map(&:to_s)
      when String then key.split(".")
      when Symbol then key.to_s.split(".")
      else [key.to_s]
      end
    end

    # [state, value] for a path in one record: :found / :shadowed / :missing;
    # an explicit nil is treated as absent (it does not clobber a lower
    # layer), and a scalar parent hides lower layers' nested values
    def lookup(record, path)
      current = record
      path.each_with_index do |key, index|
        return [:missing, nil] unless current.is_a?(GraphRecord) && current.key?(key)

        current = current[key]
        next unless index < path.length - 1

        return [:missing, nil] if current.nil?
        return [:shadowed, nil] unless current.is_a?(GraphRecord)
      end
      current.nil? ? [:missing, nil] : [:found, current]
    end

    def layer_record(value)
      case value
      when nil then GraphRecord.new
      when GraphRecord then value
      when Hash then record_from_hash(value)
      when FlavorPackage then value.declaration_values
      when Lutaml::Model::Serializable then record_from_hash(value.to_hash)
      else
        raise FlavorPackageError,
              "precedence layer must be a record, hash or FlavorPackage " \
              "(got #{value.class})"
      end
    end

    def record_from_hash(value)
      GraphRecord.new(value.map { |key, entry| [key.to_s, record_value(entry)] })
    end

    def record_value(value)
      case value
      when GraphRecord then value
      when Hash then record_from_hash(value)
      when Array then value.map { |entry| record_value(entry) }
      else value
      end
    end

    def merge_records(base, override)
      return override unless base.is_a?(GraphRecord) && override.is_a?(GraphRecord)

      result = base
      override.each do |key, value|
        existing = result[key]
        merged = if existing.is_a?(GraphRecord) && value.is_a?(GraphRecord)
                   merge_records(existing, value)
                 else
                   value
                 end
        result = result.merge(GraphRecord.new([[key, merged]]))
      end
      result
    end
  end
end
