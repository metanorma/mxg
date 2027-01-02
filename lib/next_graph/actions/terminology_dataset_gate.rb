# frozen_string_literal: true

module NextGraph
  # terminology.dataset-gate — the derived ISO 10303-2 concept dataset is
  # never committed: fail when any dataset path is tracked by git.
  class TerminologyDatasetGate < TerminologyAction
    method_name "dataset-gate"

    def call
      paths = gate_paths
      repo_root = arg("repo_root") ? resolve_path(arg("repo_root")) : workspace.sample
      report = Terminology::DatasetGate.new(paths: paths,
                                            repo_root: repo_root).check
      report_path = write_report(report)
      unless report.passed?
        diagnostics = report.violations.map do |violation|
          gate_diagnostic(violation, code: "mxg:terminology/dataset-committed")
        end
        fail_gate(report.violations.join("; "), diagnostics,
                  code: "mxg:terminology/dataset-committed")
      end

      GraphModel.new(id: result_id, kind: result_kind, path: report_path,
                     content: report, provenance: provenance)
    end

    private

    def gate_paths
      configured = Array(arg("paths")).map(&:to_s).reject(&:empty?)
      return configured unless configured.empty?

      model = inputs["dataset"]
      unless model
        raise GraphActionError,
              "terminology.dataset-gate: bind the dataset port or pass paths"
      end
      [model.root, model.path].compact.map(&:to_s).reject(&:empty?).uniq
    end
  end
end
