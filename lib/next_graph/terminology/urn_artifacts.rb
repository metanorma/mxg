# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Terminology
    # The typed URN artifact payloads: one Lutaml model per artifact kind
    # (schema, entity, type, attribute, concept, dataset, section). The
    # framework serializes them to the canonical JSON shape Suma's URN
    # resolver emits; the mapping keeps null and empty-collection keys so
    # the document contract is stable.
    module UrnArtifacts
      EMPTY = { to: { empty: :empty } }.freeze

      class AttributePayload < Lutaml::Model::Serializable
        attribute :id, :string
        attribute :kind, :string
        attribute :optional, :boolean
        attribute :type, :string

        key_value do
          map "id", to: :id
          map "kind", to: :kind
          map "optional", to: :optional, render_nil: true
          map "type", to: :type, render_nil: true
        end
      end

      class SchemaArtifact < Lutaml::Model::Serializable
        attribute :urn, :string
        attribute :kind, :string
        attribute :id, :string
        attribute :source, :string
        attribute :interface, :string, collection: true
        attribute :elements, :string, collection: true

        key_value do
          map "urn", to: :urn
          map "kind", to: :kind
          map "id", to: :id
          map "source", to: :source, render_nil: true
          map "interface", to: :interface, value_map: EMPTY, render_nil: true
          map "elements", to: :elements, value_map: EMPTY, render_nil: true
        end
      end

      class EntityArtifact < Lutaml::Model::Serializable
        attribute :urn, :string
        attribute :kind, :string
        attribute :schema, :string
        attribute :id, :string
        attribute :abstract, :boolean
        attribute :source, :string
        attribute :subtype_of, :string, collection: true
        attribute :attributes, AttributePayload, collection: true
        attribute :where_rules, :string, collection: true

        key_value do
          map "urn", to: :urn
          map "kind", to: :kind
          map "schema", to: :schema
          map "id", to: :id
          map "abstract", to: :abstract, render_nil: true
          map "source", to: :source, render_nil: true
          map "subtype_of", to: :subtype_of, value_map: EMPTY,
                                              render_nil: true
          map "attributes", to: :attributes, value_map: EMPTY,
                                             render_nil: true
          map "where_rules", to: :where_rules, value_map: EMPTY,
                                               render_nil: true
        end
      end

      class TypeArtifact < Lutaml::Model::Serializable
        attribute :urn, :string
        attribute :kind, :string
        attribute :schema, :string
        attribute :id, :string
        attribute :source, :string
        attribute :underlying, :string
        attribute :where_rules, :string, collection: true

        key_value do
          map "urn", to: :urn
          map "kind", to: :kind
          map "schema", to: :schema
          map "id", to: :id
          map "source", to: :source, render_nil: true
          map "underlying", to: :underlying, render_nil: true
          map "where_rules", to: :where_rules, value_map: EMPTY,
                                               render_nil: true
        end
      end

      class AttributeArtifact < Lutaml::Model::Serializable
        attribute :urn, :string
        attribute :kind, :string
        attribute :schema, :string
        attribute :entity, :string
        attribute :id, :string
        attribute :attribute_kind, :string
        attribute :optional, :boolean
        attribute :type, :string
        attribute :source, :string

        key_value do
          map "urn", to: :urn
          map "kind", to: :kind
          map "schema", to: :schema
          map "entity", to: :entity
          map "id", to: :id
          map "attribute_kind", to: :attribute_kind
          map "optional", to: :optional, render_nil: true
          map "type", to: :type, render_nil: true
          map "source", to: :source, render_nil: true
        end
      end

      class SourceArtifact < Lutaml::Model::Serializable
        attribute :id, :string
        attribute :type, :string
        attribute :source, :string
        attribute :version, :string
        attribute :sourced_from, :string, collection: true

        key_value do
          map "id", to: :id
          map "type", to: :type
          map "source", to: :source, render_nil: true
          map "version", to: :version, render_nil: true
          map "sourced_from", to: :sourced_from, value_map: EMPTY,
                                                 render_nil: true
        end
      end

      class LocalizationArtifact < Lutaml::Model::Serializable
        attribute :language, :string
        attribute :terms, :string, collection: true
        attribute :definitions, :string, collection: true
        attribute :notes, :string, collection: true
        attribute :sources, SourceArtifact, collection: true

        key_value do
          map "language", to: :language
          map "terms", to: :terms, value_map: EMPTY, render_nil: true
          map "definitions", to: :definitions, value_map: EMPTY,
                                                render_nil: true
          map "notes", to: :notes, value_map: EMPTY, render_nil: true
          map "sources", to: :sources, value_map: EMPTY, render_nil: true
        end
      end

      class ConceptArtifact < Lutaml::Model::Serializable
        attribute :urn, :string
        attribute :kind, :string
        attribute :id, :string
        attribute :uuid, :string
        attribute :domain, :string
        attribute :localizations, LocalizationArtifact, collection: true

        key_value do
          map "urn", to: :urn
          map "kind", to: :kind
          map "id", to: :id
          map "uuid", to: :uuid
          map "domain", to: :domain, render_nil: true
          map "localizations", to: :localizations, value_map: EMPTY,
                                                   render_nil: true
        end
      end

      class SectionArtifact < Lutaml::Model::Serializable
        attribute :id, :string
        attribute :name, :string
        attribute :children, self, collection: true

        key_value do
          map "id", to: :id
          map "name", to: :name
          map "children", to: :children, value_map: EMPTY, render_nil: true
        end
      end

      class DatasetArtifact < Lutaml::Model::Serializable
        attribute :urn, :string
        attribute :kind, :string
        attribute :id, :string
        attribute :ref, :string
        attribute :year, :integer
        attribute :supersedes, :string
        attribute :tags, :string, collection: true
        attribute :sections, SectionArtifact, collection: true

        key_value do
          map "urn", to: :urn
          map "kind", to: :kind
          map "id", to: :id
          map "ref", to: :ref
          map "year", to: :year, render_nil: true
          map "supersedes", to: :supersedes, render_nil: true
          map "tags", to: :tags, value_map: EMPTY, render_nil: true
          map "sections", to: :sections, value_map: EMPTY, render_nil: true
        end
      end
    end
  end
end
