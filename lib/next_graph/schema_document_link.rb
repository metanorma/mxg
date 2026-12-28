# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # A resolved schema-document link: either an anchor inside the current
  # schema document or an external relative HTML href to the provider
  # schema document. The Liquid template decides how each link is
  # rendered in the document.
  class SchemaDocumentLink < Lutaml::Model::Serializable
    attribute :anchor, :string
    attribute :href, :string
    attribute :target_schema_id, :string
    attribute :same_document, :boolean
  end
end
