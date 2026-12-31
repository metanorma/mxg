# frozen_string_literal: true

module NextGraph
  module Validation
    # The referential-closure gate (#93): parse the schema manifest into a
    # CorpusGraph, validate every EXPRESS-internal reference, optionally
    # merge the documentation-layer link failures, and expose the typed
    # report, diagnostics and verdict.
    #
    #   mxg validate closure SCHEMAS_MANIFEST [DOCUMENTS_PATH]
    class ClosureValidation
      attr_reader :manifest, :documents

      def initialize(manifest:, documents: nil)
        @manifest = File.expand_path(manifest.to_s)
        @documents = documents && File.expand_path(documents.to_s)
      end

      def call
        graph = CorpusGraph.from_manifest(manifest)
        violations = ClosureValidator.new(graph).validate_manifest(manifest)
        diagnostics = violations.map { |violation| diagnostic_for(violation) }
        merge_documentation_layer(violations, diagnostics) if documents

        report = ClosureReport.new(violations: violations)
        Outcome.new(
          report: report,
          diagnostics: diagnostics,
          summary: summary_for(violations),
          details: violations.map(&:report_line).sort,
          failure_message: "Referential closure failed: #{violations.size} unresolved reference(s)",
        )
      end

      private

      # Merge documentation-layer link failures into the closure report:
      # the same unresolved-reference predicate, applied by the doc-layer
      # extractor.
      def merge_documentation_layer(violations, diagnostics)
        link_outcome = LinkValidation.new(manifest: manifest,
                                          documents: documents).call
        link_outcome.report.issues.each do |issue|
          violation = documentation_violation(issue)
          violations << violation
          diagnostics << diagnostic_for(violation)
        end
      rescue StandardError => e
        diagnostics << GraphDiagnostic.warning(
          "documentation-layer validation skipped: #{e.message}",
          code: "mxg:closure/documentation-skipped",
          channel: "closure",
        )
      end

      def documentation_violation(issue)
        UnresolvedReference.new(
          file: issue.file.to_s,
          line: issue.line,
          schema_id: issue.link.to_s.split(".").first,
          owner_id: "(documentation)",
          kind: "documentation",
          reference: issue.link,
          reason: issue.reason,
        )
      end

      def summary_for(violations)
        if violations.empty?
          "Referential closure OK: all references resolve."
        else
          "Referential closure failed: #{violations.size} unresolved reference(s)"
        end
      end

      def diagnostic_for(violation)
        GraphDiagnostic.error(
          violation.report_line,
          code: "mxg:closure/unresolved-reference",
          channel: "closure",
          origin: GraphOrigin.new(path: violation.file.to_s, line: violation.line),
          params: GraphRecord.from(
            "schema_id" => violation.schema_id,
            "owner_id" => violation.owner_id,
            "kind" => violation.kind,
            "reference" => violation.reference,
            "reason" => violation.reason,
          ),
        )
      end
    end
  end
end
