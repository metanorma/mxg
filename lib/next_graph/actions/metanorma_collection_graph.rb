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

    def call
      require_metanorma!

      configuration = configuration(inputs.fetch("configuration").path)
      load_profile_flavors!(configuration)
      collection = configuration.collection.to_s
      edition = configuration.edition.to_s
      bibdata = inputs.key?("bibdata") ? relaton_record(inputs["bibdata"]) : nil
      parts = inputs.key?("parts") ? Array(inputs["parts"]).map { |model| relaton_record(model) } : []
      graph = MetanormaProcessor::CollectionGraph.new(
        bibdata: bibdata,
        parts: parts,
        documents: Array(inputs.fetch("documents")),
        collection: collection, edition: edition,
      ).build
      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     content: graph, provenance: provenance)
    end
  end
end
