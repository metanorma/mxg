# frozen_string_literal: true

module NextGraph
  # expressir.validate-load — `expressir validate load` parity (#96) over
  # the schema manifests: every schema parses and declares a version string.
  # Writes the load report JSON and optional SARIF diagnostics, and fails
  # the step with the typed findings on parse or version errors.
  class ExpressirValidateLoad < GraphProcessAction
    include ValidationActionSupport
    method_name "validate-load"

    def call
      manifests = manifest_paths(inputs.fetch("manifest"))
      outcome = Validation::LoadValidation.new(manifests: manifests).call
      path = write_report(outcome, "load_report.json")
      write_sarif(outcome)
      fail_on(outcome, "mxg:expressir/load-failed")
      report_model(outcome, path)
    end
  end
end
