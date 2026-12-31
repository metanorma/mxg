# frozen_string_literal: true

require "json"
require "fileutils"

module NextGraph
  # The machine-readable build report (build/report.json): node counts,
  # cache hits/misses/built/uncacheable, per-target timing and memory, the
  # selected/omitted nodes with their reasons, the artifacts written, the
  # diagnostic summary, the policy, the optional budget evaluation and the
  # link/lineage locations.
  class GraphBuildReport
    attr_reader :config_paths, :strict, :status, :steps, :artifacts, :cache,
                :diagnostic_report, :duration_ms, :memory_kb, :error,
                :selection, :budget, :projections, :slice, :incremental,
                :staged

    def initialize(config_paths:, strict: false, status: "ok", steps: [],
                   artifacts: [], cache: {}, diagnostic_report: nil,
                   duration_ms: nil, memory_kb: nil, error: nil,
                   selection: nil, budget: nil, projections: [], slice: nil,
                   incremental: nil, staged: nil)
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
      @selection = selection
      @budget = budget
      @projections = Array(projections)
      @slice = slice
      @incremental = incremental
      @staged = staged
    end

    def report
      data = {
        "schema_version" => SCHEMA_VERSION,
        "engine" => engine_report,
        "config" => @config_paths,
        "strict" => @strict,
        "status" => @status,
        "duration_ms" => @duration_ms,
        "memory_kb" => @memory_kb,
        "summary" => summary,
        "cache" => @cache,
        "selection" => report_value(@selection),
        "budget" => report_value(@budget),
        "projections" => projection_reports,
        "incremental" => report_value(@incremental),
        "steps" => @steps.map(&:report),
        "artifacts" => @artifacts.map(&:report),
        "diagnostics" => @diagnostic_report.report,
        "error" => @error,
      }
      # a staged reinflate shard records its slice (index, total, members)
      data["slice"] = report_value(@slice) unless @slice.nil?
      # a staged render shard or isolate leg records its selection
      data["staged"] = report_value(@staged) unless @staged.nil?
      data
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

    # the evaluated projections: one summary per (definition, graph) with
    # the OutputModel checksum, entry/emission counts, fidelity and
    # diagnostics (the full OutputModel records are written as sidecars)
    def projection_reports
      @projections.map { |evaluation| GraphCanonical.value(evaluation.summary) }
    end

    def report_value(value)
      return nil if value.nil?
      return selection_report(value) if value.is_a?(GraphSelection)
      return GraphCanonical.value(value.report) if value.is_a?(GraphBudgetEvaluation)

      GraphCanonical.value(value)
    end

    # the selection with every list present (lutaml omits empty collections
    # from to_hash; consumers get [] instead of a missing key)
    def selection_report(selection)
      report = GraphCanonical.value(selection.to_hash)
      %w[requested selected omitted outputs_selected outputs_omitted].each do |key|
        report[key] ||= []
      end
      report
    end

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
      uncacheable = @steps.count(&:uncacheable?)
      {
        "targets" => @steps.size,
        "sources" => sources,
        "built" => built,
        "cached" => cached,
        "uncacheable" => uncacheable,
        "failed" => failed,
        "artifacts" => @artifacts.size,
        "files" => @artifacts.sum { |artifact| artifact.files.size },
        "diagnostics" => @diagnostic_report.counts,
      }
    end
  end
end
