# frozen_string_literal: true

module NextGraph
  # metanorma.collection-graph — the collection graph of a descriptor tree:
  # Metanorma::Document::Collection::Graph built from the collection's
  # Relaton record, its parts' Relaton records and each part's parsed
  # document set (ceradoc document models), scoped to the collection and
  # edition the rendering configuration declares.
  class MetanormaCollectionGraph < GraphProcessAction
    include CollectionAction

    method_name "collection-graph"

    def call
      require_metanorma!

      collection, edition = scope(inputs.fetch("configuration").path)
      graph = MetanormaProcessor::CollectionGraph.new(
        bibdata: relaton_record(inputs.fetch("bibdata")),
        parts: Array(inputs.fetch("parts")).map { |model| relaton_record(model) },
        documents: Array(inputs.fetch("documents")),
        collection: collection, edition: edition,
      ).build
      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     content: graph, provenance: provenance)
    end

    private

    # the collection and edition scope the rendering configuration declares
    def scope(path)
      data = YAML.safe_load(File.read(path)) || {}
      [data["collection"].to_s, data["edition"].to_s]
    end
  end
end
