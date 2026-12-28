# frozen_string_literal: true

require "liquid"
require "lutaml/model"

module NextGraph
  # A graph drop — the Liquid view of a GraphRecord (config-shaped data
  # with class values). Lutaml models already carry their own Liquid
  # drops, so they are exposed directly rather than wrapped again.
  class GraphDrop < Liquid::Drop
    def self.wrap(value)
      case value
      when GraphRecord then new(value)
      when Lutaml::Model::Serializable then value.to_liquid
      when Array then value.map { |item| wrap(item) }
      else value
      end
    end

    def initialize(record)
      super()
      @record = record
    end

    def invoke_drop(key)
      GraphDrop.wrap(@record[key])
    end
    alias [] invoke_drop
  end
end
