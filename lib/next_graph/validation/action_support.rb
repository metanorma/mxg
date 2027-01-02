# frozen_string_literal: true

require "fileutils"

module NextGraph
  # Shared plumbing for the expressir validation-gate actions: resolve the
  # input model's directory/file path, write the typed report, write the
  # SARIF diagnostics channel, and fail the step with the typed diagnostics
  # when the gate does not pass.
  module ValidationActionSupport
    private

    def model_path(model)
      path = model.root || model.path
      if path.to_s.empty?
        raise GraphActionError,
              "#{process.processor.name}.#{process.method.name}: input model #{model.id} (#{model.kind}) has no path or root"
      end

      File.expand_path(path.to_s, workspace.sample)
    end

    def manifest_path(model)
      path = model.path or
        raise GraphActionError,
              "#{process.processor.name}.#{process.method.name}: manifest model #{model.id} has no file"
      File.expand_path(path.to_s, workspace.sample)
    end

    def manifest_paths(model)
      models = Array(model)
      models.map { |item| manifest_path(item) }
    end

    def arg_path(name)
      arg = process.args[name]
      return nil if arg.to_s.empty?

      File.expand_path(arg.to_s, workspace.sample)
    end

    def report_output_path(default_name)
      arg_path("out") || File.join(step_dir, default_name)
    end

    def write_report(outcome, default_name)
      path = report_output_path(default_name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, outcome.report.render_json)
      path
    end

    def write_sarif(outcome)
      path = arg_path("sarif")
      return if path.nil?

      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, diagnostics_report(outcome).render_sarif)
    end

    def diagnostics_report(outcome)
      GraphDiagnosticReport.new(diagnostics: outcome.diagnostics,
                                config_paths: [])
    end

    def fail_on(outcome, code)
      return if outcome.passed?

      error = GraphActionError.new(
        outcome.failure_message || "#{process.processor.name}.#{process.method.name} failed",
        code: code,
      )
      error.diagnostics = outcome.diagnostics
      raise error
    end

    def report_model(outcome, path)
      GraphModel.new(
        id: result_id, kind: result_kind, path: path,
        content: outcome.report,
        attributes: GraphRecord.new([
                                      ["report_path", path],
                                      ["passed", outcome.passed?]
                                    ]),
        provenance: provenance,
      )
    end
  end
end
