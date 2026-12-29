# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Projection
    # A typed projection parameter (#22): a name, a type (string | integer |
    # boolean | enum), an optional default and enum constraints. Bindings
    # resolve against the graph (variant fields such as edition or locale
    # filter the selected nodes).
    class Parameter < Lutaml::Model::Serializable
      include NextGraph::Config::Originated

      TYPES = %w[string integer boolean enum].freeze
      INTEGER = /\A-?\d+\z/.freeze

      attribute :name, :string
      attribute :type, :string, default: "string"
      attribute :default, :string
      attribute :allowed_values, :string, collection: true, default: -> { [] }
      attribute :description, :string

      key_value do
        map "name", to: :name
        map "type", to: :type
        map "default", to: :default
        map "values", to: :allowed_values
        map "description", to: :description
      end

      def type_valid?
        TYPES.include?(type.to_s)
      end

      # the binding value: explicit binding, else the default, else nil
      def resolve(binding)
        return binding unless binding.nil? || binding.to_s.empty?

        default_value = default
        default_value.nil? || default_value.to_s.empty? ? nil : default_value
      end

      # the constraint diagnostic for a value (nil when valid)
      def constraint_error(value)
        return nil if value.nil?
        return "parameter #{name.inspect} has unsupported type #{type.inspect}" unless type_valid?

        case type.to_s
        when "integer"
          value.to_s.match?(INTEGER) ? nil : "parameter #{name.inspect} expects an integer, got #{value.inspect}"
        when "boolean"
          %w[true false].include?(value.to_s) ? nil : "parameter #{name.inspect} expects a boolean, got #{value.inspect}"
        when "enum"
          allowed = Array(allowed_values).map(&:to_s)
          allowed.include?(value.to_s) ? nil : "parameter #{name.inspect} must be one of #{allowed.join(', ')}, got #{value.inspect}"
        end
      end
    end
  end
end
