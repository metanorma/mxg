# frozen_string_literal: true

module NextGraph
  module Validation
    # The outcome of the coverage gate, carrying the rendered PR comment
    # (nil when the coverage meets the threshold) and the threshold.
    class CoverageOutcome < Outcome
      attr_reader :comment, :threshold

      def initialize(comment: nil, threshold: 100, **outcome)
        super(**outcome)
        @comment = comment
        @threshold = threshold
      end

      def meets_threshold?
        comment.nil? || comment.coverage_meets_threshold?
      end
    end

    # The documentation-coverage gate (#96): `expressir coverage` with the
    # gate's exclusion list and ignore-file patterns, the threshold
    # (default 100) and the PR-comment behaviour of
    # `documentation-coverage.yml`.
    class CoverageGate
      attr_reader :manifest, :exclude, :ignore_files, :threshold, :max_files,
                  :comment_style, :fail_on_low_coverage

      def initialize(manifest:, exclude: COVERAGE_EXCLUDES, ignore_files: nil,
                     threshold: 100, max_files: 20,
                     comment_style: "detailed",
                     fail_on_low_coverage: true)
        @manifest = manifest
        @exclude = exclude
        @ignore_files = ignore_files
        @threshold = threshold
        @max_files = max_files
        @comment_style = comment_style
        @fail_on_low_coverage = fail_on_low_coverage != false
      end

      def call
        analysis = CoverageAnalysis.new(
          manifest: manifest, exclude: exclude, ignore_files: ignore_files,
        )
        report = analysis.call
        comment = CoverageComment.new(
          report, max_files: max_files, comment_style: comment_style,
                  coverage_threshold: threshold,
        )
        diagnostics = analysis.warnings.map { |message| warning_diagnostic(message) }
        diagnostics.concat(file_diagnostics(report))
        diagnostics.concat(threshold_diagnostics(comment))

        CoverageOutcome.new(
          report: report,
          diagnostics: diagnostics,
          comment: comment,
          threshold: threshold,
          summary: summary_for(report, comment),
          details: undocumented_details(report),
          failure_message: failure_message(comment),
        )
      end

      private

      def summary_for(report, comment)
        overall = report.overall
        status = comment.coverage_meets_threshold? ? "met" : "not met"
        "Documentation coverage: #{format('%.2f', overall.coverage_percentage)}% " \
          "(#{overall.documented_entities}/#{overall.total_entities}); " \
          "threshold #{threshold}% — #{status}"
      end

      def undocumented_details(report)
        Array(report.files)
          .reject { |file| file.ignored == true }
          .select { |file| file.undocumented && file.undocumented.any? }
          .map do |file|
            elements = file.undocumented.map { |item| "#{item.type} #{item.name}" }.join(", ")
            "#{file.file}: #{elements}"
          end
      end

      def warning_diagnostic(message)
        GraphDiagnostic.warning(
          message,
          code: "mxg:coverage/ignore-file-warning",
          channel: "coverage",
        )
      end

      def file_diagnostics(report)
        Array(report.files)
          .reject { |file| file.ignored == true }
          .select { |file| file.undocumented && file.undocumented.any? }
          .map do |file|
            GraphDiagnostic.warning(
              "#{file.undocumented.size} undocumented EXPRESS element(s) in #{file.file}",
              code: "mxg:coverage/undocumented",
              channel: "coverage",
              origin: GraphOrigin.new(path: file.file.to_s),
              params: GraphRecord.from(
                "file" => file.file,
                "undocumented" => file.undocumented.size,
                "coverage" => file.coverage,
              ),
            )
          end
      end

      def threshold_diagnostics(comment)
        return [] if comment.coverage_meets_threshold?

        message = "Documentation coverage #{format('%.2f', comment.coverage_percentage)}% " \
                  "is below the required threshold #{threshold}%"
        params = GraphRecord.from(
          "coverage_percentage" => comment.coverage_percentage,
          "threshold" => threshold,
        )
        if fail_on_low_coverage
          [GraphDiagnostic.error(message, code: "mxg:coverage/below-threshold",
                                          channel: "coverage", params: params)]
        else
          [GraphDiagnostic.warning(message, code: "mxg:coverage/below-threshold",
                                            channel: "coverage", params: params)]
        end
      end

      def failure_message(comment)
        return nil if comment.coverage_meets_threshold? || !fail_on_low_coverage

        "Documentation coverage #{format('%.2f', comment.coverage_percentage)}% " \
          "is below the required threshold #{threshold}%"
      end
    end
  end
end
