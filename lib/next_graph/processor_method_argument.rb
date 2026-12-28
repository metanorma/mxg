# frozen_string_literal: true

module NextGraph
  # An argument of a graph processor method — the declared args schema: the
  # arg name, its type (string | boolean | integer | path | object | enum
  # with values), whether it is a collection, the nested property schema of
  # an object arg, optional default and description. The contract an
  # action's args are checked against, validated recursively.
  class ProcessorMethodArgument
    attr_reader :name, :type, :default, :values, :description, :properties

    def initialize(name:, type:, default: nil, values: nil, description: nil,
                   collection: false, properties: nil)
      @name = name
      @type = type
      @default = default
      @values = Array(values)
      @description = description
      @collection = collection == true
      @properties = (properties || {}).each_with_object({}) do |(key, value), map|
        map[key.to_s] = value
      end
    end

    def collection?
      @collection
    end

    def default?
      !@default.nil?
    end

    # does a given value satisfy the declared type
    def accepts?(value)
      validate(value).empty?
    end

    # the validation errors for a value, with the schema path of each
    # failing fragment (nav.groups[0].name, …)
    def validate(value, path = @name.to_s)
      if collection?
        unless value.is_a?(Array)
          return ["#{path}: expected a collection, got #{describe(value)}"]
        end

        return value.each_with_index.flat_map do |item, index|
          validate_single(item, "#{path}[#{index}]")
        end
      end
      validate_single(value, path)
    end

    def expectation
      base = case @type.to_s
             when "enum" then "one of #{@values.join(', ')}"
             when "object"
               @properties.empty? ? "object" : "object {#{@properties.keys.join(', ')}}"
             else @type.to_s
             end
      collection? ? "collection of #{base}" : base
    end

    private

    def validate_single(value, path)
      case @type.to_s
      when "boolean"
        (value == true || value == false) ? [] : ["#{path}: expected boolean, got #{describe(value)}"]
      when "integer"
        value.is_a?(Integer) ? [] : ["#{path}: expected integer, got #{describe(value)}"]
      when "string", "path"
        value.is_a?(String) ? [] : ["#{path}: expected #{@type}, got #{describe(value)}"]
      when "enum"
        @values.include?(value) ? [] : ["#{path}: expected #{expectation}, got #{describe(value)}"]
      when "object"
        validate_object(value, path)
      else
        []
      end
    end

    def validate_object(value, path)
      pairs = object_pairs(value)
      return ["#{path}: expected object, got #{describe(value)}"] if pairs.nil?
      return [] if @properties.empty?

      pairs.flat_map do |key, item|
        property = @properties[key]
        if property.nil?
          ["#{path}: unknown property #{key.inspect} (declared: #{@properties.keys.join(', ')})"]
        else
          property.validate(item, "#{path}.#{key}")
        end
      end
    end

    def object_pairs(value)
      case value
      when GraphRecord
        value.map { |key, item| [key.to_s, item] }
      when Hash
        value.map { |key, item| [key.to_s, item] }
      end
    end

    def describe(value)
      case value
      when GraphRecord, Hash then "object"
      when Array then "array"
      when nil then "null"
      when String then value.inspect
      else value.inspect
      end
    end
  end
end
