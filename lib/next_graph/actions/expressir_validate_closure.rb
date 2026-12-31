# frozen_string_literal: true

module NextGraph
  # expressir.validate-closure — the referential-closure gate (#93) over a
  # schema manifest: every EXPRESS-internal reference resolves; optionally
  # merge the documentation-layer link failures when a documents model is
  # bound. Writes the closure report JSON and optional SARIF diagnostics,
  # and fails the step with the typed findings on violations.
  class ExpressirValidateClosure < GraphProcessAction
    include ValidationActionSupport
    method_name "validate-closure"

    def call
      manifest = manifest_path(inputs.fetch("manifest"))
      documents = inputs["documents"]
      outcome = Validation::ClosureValidation.new(
        manifest: manifest,
        documents: documents && model_path(documents),
      ).call
      path = write_report(outcome, "closure_report.json")
      write_sarif(outcome)
      fail_on(outcome, "mxg:closure/failed")
      report_model(outcome, path)
    end
  end
end
