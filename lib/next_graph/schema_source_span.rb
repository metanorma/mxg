# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # A resolved reference span inside a schema's source text: byte offsets
  # relative to the schema source and the resolved document link (nil
  # when the reference stays plain source text).
  class SchemaSourceSpan < Lutaml::Model::Serializable
    attribute :start, :integer
    attribute :length, :integer
    attribute :link, SchemaDocumentLink

    def finish
      start + length
    end
  end
end
