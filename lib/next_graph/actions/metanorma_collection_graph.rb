# frozen_string_literal: true

module NextGraph
  # metanorma.collection-graph — the collection graph of a descriptor tree:
  # Metanorma::Document::Collection::Graph built from the collection's
  # Relaton record (optional), its parts' Relaton records and each part's
  # parsed document set (ceradoc document models), scoped to the collection
  # and edition the rendering configuration declares.
  class MetanormaCollectionGraph < GraphProcessAction
    include CollectionAction

    method_name "collection-graph"

    # loading every member's attached document model to build the graph
    # grows this process by gigabytes Ruby keeps resident; the graph is
    # built in an isolated child that exits with its heap
    process_isolated true

    def call
      require_metanorma!

      configuration = configuration(inputs.fetch("configuration").path)
      load_profile_flavors!(configuration)
      collection = configuration.collection.to_s
      edition = configuration.edition.to_s
      bibdata = inputs.key?("bibdata") ? relaton_record(inputs["bibdata"]) : nil
      parts = inputs.key?("parts") ? Array(inputs["parts"]).map { |model| relaton_record(model) } : []
      schema_sets = %w[schema_sets schema_documents schema_html plain_schemas]
                    .flat_map do |port|
                      inputs.key?(port) ? Array(inputs[port]) : []
                    end
      graph = MetanormaProcessor::CollectionGraph.new(
        bibdata: bibdata,
        parts: parts,
        documents: Array(inputs.fetch("documents")),
        schema_sets: schema_sets,
        collection: collection, edition: edition,
      ).build
      GraphModel.new(id: result_id, kind: result_kind,
                     content: graph, provenance: provenance)
    end
  end
end
