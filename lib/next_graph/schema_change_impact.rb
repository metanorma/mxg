# frozen_string_literal: true

require "expressir"
require "lutaml/model"

module NextGraph
  # The corpus impact of a changed schema: the transitively affected
  # schema ids and the application protocol publications whose dependency
  # closure contains the changed schema.
  class SchemaChangeImpactReport < Lutaml::Model::Serializable
    attribute :schema, :string
    attribute :affected_schemas, :string, collection: true
    attribute :affected_publications, :string, collection: true

    key_value do
      map "schema", to: :schema
      map "affected_schemas", to: :affected_schemas
      map "affected_publications", to: :affected_publications
    end
  end

  # Change-impact analysis: given a changed schema, which schemas and AP
  # publications are affected?
  #
  # Walks the reverse interface closure of the CorpusGraph, so the answer
  # is transitive: every schema that USEs FROM the changed schema directly
  # or through other schemas is reported, and every AP publication whose
  # dependency closure contains the changed schema is flagged.
  class SchemaChangeImpact
    attr_reader :graph, :schema_manifest_file, :profile

    def initialize(graph, schema_manifest_file, profile: nil)
      @graph = graph
      @schema_manifest_file = schema_manifest_file
      @profile = profile
    end

    # Transitive dependents of the changed schema.
    def affected_schemas(schema_id)
      graph.dependents_of(schema_id)
    end

    # Application protocol publications whose closure includes the changed
    # schema.
    def affected_publications(schema_id)
      target = schema_id.to_s.downcase
      application_protocol_ids.select do |lead|
        graph.dependency_closure(lead).include?(target)
      end.sort
    end

    def report(schema_id)
      SchemaChangeImpactReport.new(
        schema: schema_id,
        affected_schemas: affected_schemas(schema_id),
        affected_publications: affected_publications(schema_id),
      )
    end

    private

    # The application protocol publications under the schema profile: the
    # manifest entries whose path/id classify as application protocols
    # (ISO 10303's /applications/ paths by default).
    def application_protocol_ids
      manifest = Expressir::SchemaManifest.from_file(
        File.expand_path(schema_manifest_file),
      )
      manifest.schemas.select do |entry|
        SchemaCategory.for_schema(id: entry.id, path: entry.path,
                                  profile: profile) ==
          SchemaCategory::APPLICATION_PROTOCOLS
      end.map { |entry| entry.id.downcase }
    end
  end
end
