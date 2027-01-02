# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Terminology
    # The metadata.yaml `statistics` block.
    class GcrStatistics < Lutaml::Model::Serializable
      attribute :total_concepts, :integer
      attribute :languages, :string, collection: true
      attribute :concepts_with_definitions, :integer
      attribute :concepts_with_sources, :integer
      attribute :concepts_by_status, :hash

      key_value do
        map "total_concepts", to: :total_concepts
        map "languages", to: :languages
        map "concepts_with_definitions", to: :concepts_with_definitions
        map "concepts_with_sources", to: :concepts_with_sources
        map "concepts_by_status", to: :concepts_by_status
      end
    end

    # The GCR archive's metadata.yaml model: dataset identity, statistics
    # and schema version in the field order of the browser package
    # contract (and Suma's GcrPackage).
    class GcrMetadata < Lutaml::Model::Serializable
      attribute :shortname, :string
      attribute :version, :string
      attribute :title, :string
      attribute :description, :string
      attribute :glossarist_version, :string
      attribute :created_at, :string
      attribute :created_by, :string
      attribute :concept_count, :integer
      attribute :languages, :string, collection: true
      attribute :uri, :string
      attribute :uri_aliases, :string, collection: true
      attribute :statistics, GcrStatistics
      attribute :schema_version, :string

      key_value do
        map "shortname", to: :shortname
        map "version", to: :version
        map "title", to: :title
        map "description", to: :description
        map "glossarist_version", to: :glossarist_version
        map "created_at", to: :created_at
        map "created_by", to: :created_by
        map "concept_count", to: :concept_count
        map "languages", to: :languages
        map "uri", to: :uri
        map "uri_aliases", to: :uri_aliases
        map "statistics", to: :statistics
        map "schema_version", to: :schema_version
      end
    end

    # One designation entry of a canonical concept language block.
    class GcrTerm < Lutaml::Model::Serializable
      attribute :type, :string
      attribute :designation, :string
      attribute :normative_status, :string

      key_value do
        map "type", to: :type
        map "designation", to: :designation
        map "normative_status", to: :normative_status
      end
    end

    # One definition entry of a canonical concept language block.
    class GcrDefinition < Lutaml::Model::Serializable
      attribute :content, :string

      key_value do
        map "content", to: :content
      end
    end

    # A concept source's citation reference.
    class GcrRef < Lutaml::Model::Serializable
      attribute :source, :string
      attribute :version, :string

      key_value do
        map "source", to: :source
        map "version", to: :version
      end
    end

    class GcrOrigin < Lutaml::Model::Serializable
      attribute :ref, GcrRef

      key_value do
        map "ref", to: :ref
      end
    end

    class GcrSource < Lutaml::Model::Serializable
      attribute :type, :string
      attribute :origin, GcrOrigin

      key_value do
        map "type", to: :type
        map "origin", to: :origin
      end
    end

    # The browser's canonical flat concept language block: terms, optional
    # definition/notes/sources and language_code, in contract key order.
    class GcrLanguageBlock < Lutaml::Model::Serializable
      attribute :terms, GcrTerm, collection: true
      attribute :definition, GcrDefinition, collection: true
      attribute :notes, :string, collection: true
      attribute :sources, GcrSource, collection: true
      attribute :language_code, :string

      key_value do
        map "terms", to: :terms
        map "definition", to: :definition
        map "notes", to: :notes
        map "sources", to: :sources
        map "language_code", to: :language_code
      end
    end
  end
end
