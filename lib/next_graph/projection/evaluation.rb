# frozen_string_literal: true

module NextGraph
  module Projection
    # The build-level evaluation of one declaration against one graph
    # model: the declaration, the graph target id and the pure evaluator
    # Result (OutputModel + Diagnostics + Lineage).
    class Evaluation
      SCHEMA_VERSION = "1"

      attr_reader :declaration, :graph_id, :result

      def initialize(declaration:, graph_id:, result:)
        @declaration = declaration
        @graph_id = graph_id.to_s
        @result = result
      end

      def name
        declaration.name
      end

      def output_model
        result.output_model
      end

      def diagnostics
        result.diagnostics
      end

      def lineage
        result.lineage
      end

      # the projection cache key (#17): content-addressed over the
      # definition, bindings, profiles, selected nodes and engine version
      def cache_key
        lineage["cache_key"]
      end

      def valid?
        result.valid?
      end

      # the full evaluation record: definition, OutputModel (entries,
      # emissions, label, presentations, parameters, fidelity, stages),
      # diagnostics and lineage
      def report
        {
          "schema_version" => SCHEMA_VERSION,
          "name" => name,
          "source" => declaration.source,
          "graph" => graph_id,
          "definition" => declaration.definition.report,
          "output_model" => output_model.report,
          "diagnostics" => GraphDiagnosticReport.diagnostic_reports(diagnostics),
          "lineage" => lineage,
        }
      end

      # the compact build-report record: identity, checksum, entry and
      # emission counts and the fidelity contract
      def summary
        {
          "name" => name,
          "source" => declaration.source,
          "graph" => graph_id,
          "checksum" => output_model.checksum,
          "cache_key" => cache_key,
          "entries" => output_model.entries.size,
          "emissions" => output_model.emissions.map do |emission|
            {
              "kind" => emission.kind,
              "layout" => emission.layout,
              "destination" => emission.destination,
              "routes" => emission.routes.size,
            }
          end,
          "fidelity" => output_model.fidelity,
          "diagnostics" => GraphDiagnosticReport.diagnostic_reports(diagnostics),
        }.compact
      end
    end
  end
end
