# frozen_string_literal: true

module NextGraph
  # terminology.term-reference-gate — the STANDOC_27 term-reference
  # integrity gate over the compile log: the dataset baselines at 1
  # residual miss, the gate fails when more than 100 term references are
  # unresolved.
  class TerminologyTermReferenceGate < TerminologyAction
    method_name "term-reference-gate"

    def call
      log = inputs.fetch("log")
      log_path = model_path(log, "compile log")
      baseline = arg("baseline") || Terminology::TermReferenceGate::DEFAULT_BASELINE
      max = arg("max") || Terminology::TermReferenceGate::DEFAULT_MAX
      report = Terminology::TermReferenceGate.new(
        log_path, baseline: baseline, max: max,
      ).check
      report_path = write_report(report)
      unless report.passed?
        message = report.violations.first ||
          "term-reference flood: #{report.count} unresolved references"
        diagnostics = [
          gate_diagnostic(message, code: "mxg:terminology/term-reference-flood"),
        ]
        fail_gate(message, diagnostics,
                  code: "mxg:terminology/term-reference-flood")
      end

      GraphModel.new(id: result_id, kind: result_kind, path: report_path,
                     content: report, provenance: provenance)
    end
  end
end
