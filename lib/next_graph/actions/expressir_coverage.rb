# frozen_string_literal: true

require "fileutils"

module NextGraph
  # expressir.coverage — the documentation-coverage gate (#96):
  # `expressir coverage` over a schema manifest with the gate's exclusion
  # list and ignore-file patterns, the threshold and the PR-comment
  # behaviour. Writes the coverage report JSON, the optional comment
  # markdown and SARIF diagnostics, and fails the step when coverage is
  # below the threshold.
  class ExpressirCoverage < GraphProcessAction
    include ValidationActionSupport
    method_name "coverage"

    def call
      manifest = manifest_path(inputs.fetch("manifest"))
      outcome = Validation::CoverageGate.new(
        manifest: manifest,
        exclude: process.args["exclude"] || Validation::COVERAGE_EXCLUDES,
        ignore_files: arg_path("ignore_files"),
        threshold: process.args["threshold"] || 100,
        max_files: process.args["max_files"] || 20,
        comment_style: process.args["comment_style"] || "detailed",
        fail_on_low_coverage: process.args["fail_on_low_coverage"] != false,
      ).call

      path = write_coverage_report(outcome)
      write_comment(outcome)
      write_sarif(outcome)
      fail_on(outcome, "mxg:coverage/below-threshold")
      report_model(outcome, path)
    end

    private

    def write_coverage_report(outcome)
      path = report_output_path("coverage_report.json")
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, outcome.report.render_json)
      path
    end

    def write_comment(outcome)
      path = arg_path("comment")
      return if path.nil? || outcome.comment.nil?

      content = outcome.comment.generate_comment
      return if content.nil?

      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
    end
  end
end
