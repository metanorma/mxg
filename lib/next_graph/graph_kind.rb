# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # A model kind — one information-unit definition from models.yml: the
  # kind reference, its namespace, name, version, category, description,
  # where the model is defined, and the media type of a file model.
  class GraphKind < Lutaml::Model::Serializable
    attribute :kind, :string
    attribute :namespace, :string
    attribute :name, :string
    attribute :version, :string
    attribute :category, :string
    attribute :description, :string
    attribute :defined_in, :string
    attribute :mime, :string

    key_value do
      map "kind", to: :kind
      map "namespace", to: :namespace
      map "name", to: :name
      map "version", to: :version
      map "category", to: :category
      map "description", to: :description
      map "defined_in", to: :defined_in
      map "mime", to: :mime
    end
  end
end
