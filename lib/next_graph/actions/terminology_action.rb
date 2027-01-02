# frozen_string_literal: true

require "fileutils"

module NextGraph
  # Shared helpers for the terminology processor actions: argument and
  # path resolution against the workspace, directory-backed model lookup
  # and gate report writing.
  class TerminologyAction < GraphProcessAction
    private

    def arg(name)
      value = process.args[name]
      value.is_a?(String) && value.empty? ? nil : value
    end

    def required_arg(name)
      value = arg(name)
      raise GraphActionError, "terminology: missing required arg #{name}" if value.nil?

      value
    end

    def resolve_path(value)
      File.expand_path(value, workspace.sample)
    end

    def model_path(model, what = "model")
      path = model.path || model.root
      return path.to_s unless path.to_s.empty?

      raise GraphActionError, "terminology: #{what} has no path"
    end

    def directory_of(model, what = "model")
      candidates = [model.root, model.path].compact.map(&:to_s)
      directory = candidates.find { |path| File.directory?(path) }
      return directory if directory

      raise GraphActionError, "terminology: #{what} has no directory"
    end

    def output_directory(default: step_dir)
      value = arg("out")
      value ? resolve_path(value) : default
    end

    def write_report(report, filename: "gate_report.json")
      path = arg("out") ? resolve_path(arg("out")) : File.join(step_dir, filename)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, report.render_json)
      path
    end

    def fail_gate(message, diagnostics, code:)
      error = GraphActionError.new(message, code: code)
      error.diagnostics = diagnostics
      raise error
    end

    def gate_diagnostic(message, code:)
      GraphDiagnostic.error(message, code: code, channel: "terminology")
    end

    def parse_time(value)
      return nil if value.nil?

      require "time"
      Time.iso8601(value)
    end
  end
end
