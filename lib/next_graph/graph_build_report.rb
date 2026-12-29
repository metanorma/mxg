# frozen_string_literal: true

require "json"
require "fileutils"

module NextGraph
  # The machine-readable build report (build/report.json): node counts,
  # cache hits/misses, per-target timing and memory, the artifacts written,
  # the diagnostic summary, the policy and the link/lineage locations.
  class GraphBuildReport
    attr_reader :config_paths, :strict, :status, :steps, :artifacts, :cache,
                :diagnostic_report, :duration_ms, :memory_kb, :error

    def initialize(config_paths:, strict: false, status: "ok", steps: [],
                   artifacts: [], cache: {}, diagnostic_report: nil,
                   duration_ms: nil, memory_kb: nil, error: nil)
      @config_paths = Array(config_paths).map { |path| File.expand_path(path) }
      @strict = strict == true
      @status = status
      @steps = Array(steps)
      @artifacts = Array(artifacts)
      @cache = cache || {}
      @diagnostic_report = diagnostic_report ||
        GraphDiagnosticReport.new(config_paths: @config_paths, strict: @strict)
      @duration_ms = duration_ms
      @memory_kb = memory_kb
      @error = error
    end

    def report
      {
        "schema_version" => SCHEMA_VERSION,
        "engine" => engine_report,
        "config" => @config_paths,
        "strict" => @strict,
        "status" => @status,
        "duration_ms" => @duration_ms,
        "memory_kb" => @memory_kb,
        "summary" => summary,
        "cache" => @cache,
        "steps" => @steps.map(&:report),
        "artifacts" => @artifacts.map(&:report),
        "diagnostics" => @diagnostic_report.report,
        "error" => @error,
      }
    end

    def render_json
      JSON.pretty_generate(report)
    end

    # write the report at path (creating its directory)
    def write(path)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, render_json)
      path
    end

    private

    def engine_report
      {
        "name" => "mxg",
        "version" => VERSION,
        "schema_version" => SCHEMA_VERSION,
      }
    end

    def summary
      built = @steps.count { |step| step.status == "built" }
      cached = @steps.count(&:cached?)
      sources = @steps.count(&:source?)
      failed = @steps.count(&:failed?)
      {
        "targets" => @steps.size,
        "sources" => sources,
        "built" => built,
        "cached" => cached,
        "failed" => failed,
        "artifacts" => @artifacts.size,
        "files" => @artifacts.sum { |artifact| artifact.files.size },
        "diagnostics" => @diagnostic_report.counts,
      }
    end
  end
end
