# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # An arbitrary scalar config value (an arg default) — kept as it is
    # (boolean, integer, string) rather than cast.
    class Value < Lutaml::Model::Type::Value
      def self.cast(value, _options = {})
        value
      end

      def self.serialize(value)
        value
      end
    end
  end
end
