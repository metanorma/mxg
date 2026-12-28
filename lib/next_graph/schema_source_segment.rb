# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # One segment of a schema source listing: plain EXPRESS source text or
  # a source identifier carrying the graph-resolved link for that
  # reference. Liquid templates decide how to render linked segments.
  class SchemaSourceSegment < Lutaml::Model::Serializable
    attribute :text, :string
    attribute :link, SchemaDocumentLink
  end
end
