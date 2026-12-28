# frozen_string_literal: true

module NextGraph
  # An argument of a graph processor method — the declared args schema: the
  # arg name, its type (string | boolean | integer | path | enum with
  # values), optional default and description. The contract an action's
  # args are checked against.
  class ProcessorMethodArgument
    attr_reader :name, :type, :default, :values, :description

    def initialize(name:, type:, default: nil, values: nil, description: nil)
      @name = name
      @type = type
      @default = default
      @values = Array(values)
      @description = description
    end

    def default?
      !@default.nil?
    end

    # does a given value satisfy the declared type
    def accepts?(value)
      case @type
      when "boolean" then value == true || value == false
      when "integer" then value.is_a?(Integer)
      when "string", "path" then value.is_a?(String)
      when "enum" then @values.include?(value)
      else true
      end
    end

    def expectation
      @type == "enum" ? "one of #{@values.join(', ')}" : @type.to_s
    end
  end
end
