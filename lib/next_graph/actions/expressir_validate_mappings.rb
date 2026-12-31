# frozen_string_literal: true

module NextGraph
  # expressir.validate-mappings — the module mapping-drift gate (#95):
  # validate every module mapping.yaml's `<<express:...>>` links and
  # reference paths against the parsed module corpus, with the committed
  # baseline flooring standing drift (only new drift fails).
  class ExpressirValidateMappings < GraphProcessAction
    include ValidationActionSupport
    method_name "validate-mappings"

    def call
      documents = model_path(inputs.fetch("documents"))
      write_baseline = process.args["write_baseline"] == true
      outcome = Validation::MappingDriftGate.new(
        documents: documents,
        baseline: arg_path("baseline"),
        write_baseline: write_baseline,
        stepmod: arg_path("stepmod"),
      ).call
      path = write_report(outcome, "mapping_drift_report.json")
      write_sarif(outcome)
      fail_on(outcome, "mxg:mappings/failed")
      report_model(outcome, path)
    end
  end
end
