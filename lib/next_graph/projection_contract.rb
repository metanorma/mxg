# frozen_string_literal: true

require "json"
require "metanorma/document"

module NextGraph
  # The runtime-neutral projection evaluation contract (#48): a portable JSON
  # bundle (projection definition + collection graph + parameters + profiles)
  # evaluated by the Ruby reference (Projection::Evaluator) and by the
  # generated TypeScript runtime (bindings/typescript/runtime.ts), producing
  # the same OutputModel and canonical checksum.
  class ProjectionContract
    SCHEMA_VERSION = "1"

    autoload :Bundle, "next_graph/projection_contract/bundle"
    autoload :Result, "next_graph/projection_contract/result"
    autoload :Serializer, "next_graph/projection_contract/serializer"
    autoload :SerializedFile, "next_graph/projection_contract/serialized_file"

    attr_reader :bundle

    def initialize(bundle)
      @bundle = bundle
    end

    def self.load(path)
      new(Bundle.from_json(File.read(path)))
    end

    def self.from_bundle(bundle)
      new(bundle)
    end

    # build a portable bundle from the typed models
    def self.bundle(definition:, graph:, parameters: {}, profiles: {})
      graph_data = if graph.is_a?(Metanorma::Document::Collection::Graph)
                     JSON.parse(graph.to_json)
                   else
                     graph
                   end
      Bundle.new(
        schema_version: SCHEMA_VERSION,
        definition: definition,
        graph: graph_data,
        parameters: parameters || {},
        profiles: profiles || {},
      )
    end

    def definition
      bundle.definition
    end

    def graph
      @graph ||= Metanorma::Document::Collection::Graph.from_hash(bundle.graph || {})
    end

    def parameters
      bundle.parameters || {}
    end

    def profiles
      bundle.profiles || {}
    end

    def evaluate
      evaluation = Projection::Evaluator.new(
        definition: definition,
        graph: graph,
        parameters: parameters,
        profiles: profiles,
      ).evaluate
      output_model = evaluation.output_model.report
      Result.new(
        output_model: output_model,
        checksum: evaluation.output_model.checksum,
        diagnostics: evaluation.diagnostics,
        serialized: Serializer.new(output_model).manifest,
      )
    end
  end
end
