# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # One line of a schema source listing, made of source segments.
  class SchemaSourceLine < Lutaml::Model::Serializable
    attribute :segments, SchemaSourceSegment, collection: true
  end
end
