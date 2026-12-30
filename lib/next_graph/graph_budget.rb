# frozen_string_literal: true

require "lutaml/model"
require "psych"

module NextGraph
  # One per-target time budget: a target name and its maximum duration in
  # milliseconds.
  class GraphBudgetTarget < Lutaml::Model::Serializable
    attribute :target, :string
    attribute :max_ms, :integer

    key_value do
      map "target", to: :target
      map "max_ms", to: :max_ms
    end
  end

  # The performance budget policy: the cold-build and incremental-edit
  # duration limits, the memory ceiling and per-target limits. A typed
  # lutaml-model loaded from YAML (GraphBudget.load) or constructed
  # directly; strict promotes budget violations from warnings to errors.
  class GraphBudget < Lutaml::Model::Serializable
    SCHEMA_VERSION = "1"

    attribute :schema_version, :string
    attribute :cold_build_ms, :integer
    attribute :incremental_ms, :integer
    attribute :memory_mb, :float
    attribute :targets, GraphBudgetTarget, collection: true
    attribute :strict, :boolean, default: false

    key_value do
      map "schema_version", to: :schema_version
      map "cold_build_ms", to: :cold_build_ms
      map "incremental_ms", to: :incremental_ms
      map "memory_mb", to: :memory_mb
      map "targets", to: :targets
      map "strict", to: :strict
    end

    class << self
      # load a budget policy from a YAML file
      def load(path)
        data = from_yaml(File.read(path))
        validate_version!(data, path)
        data
      rescue Psych::SyntaxError, Lutaml::Model::Error, ArgumentError => e
        raise GraphConfigError.new(
          "budget file #{path} is invalid: #{e.message}",
          origin: GraphOrigin.new(path: File.expand_path(path)),
        )
      rescue SystemCallError => e
        raise GraphConfigError, "budget file cannot be read: #{path}: #{e.message}"
      end

      def validate_version!(budget, path)
        version = budget.schema_version.to_s
        return if version.empty? || version == SCHEMA_VERSION

        raise GraphConfigError.new(
          "budget file #{path}: unsupported schema_version #{version.inspect} " \
          "(this runner supports #{SCHEMA_VERSION.inspect})",
          origin: GraphOrigin.new(path: File.expand_path(path)),
        )
      end
    end

    def target_budget(target)
      Array(targets).find { |item| item.target.to_s == target.to_s }
    end

    def configured?
      !cold_build_ms.nil? || !incremental_ms.nil? || !memory_mb.nil? ||
        Array(targets).any? { |item| !item.max_ms.nil? }
    end
  end

  # One budget violation: the code, metric, optional target, the limit and
  # the measured value.
  class GraphBudgetViolation < Lutaml::Model::Serializable
    attribute :code, :string
    attribute :metric, :string
    attribute :target, :string
    attribute :limit, :float
    attribute :actual, :float
    attribute :message, :string

    key_value do
      map "code", to: :code
      map "metric", to: :metric
      map "target", to: :target
      map "limit", to: :limit
      map "actual", to: :actual
      map "message", to: :message
    end
  end

  # One per-target measurement recorded by the budget harness.
  class GraphBudgetTargetMeasurement < Lutaml::Model::Serializable
    attribute :target, :string
    attribute :status, :string
    attribute :duration_ms, :float
    attribute :limit_ms, :integer

    key_value do
      map "target", to: :target
      map "status", to: :status
      map "duration_ms", to: :duration_ms
      map "limit_ms", to: :limit_ms
    end
  end

  # The budget evaluation result: the measured total duration, memory and
  # per-target timings against the policy, and the violations.
  class GraphBudgetResult < Lutaml::Model::Serializable
    attribute :schema_version, :string
    attribute :status, :string
    attribute :incremental, :boolean, default: false
    attribute :duration_ms, :float
    attribute :memory_kb, :integer
    attribute :memory_mb, :float
    attribute :violations, GraphBudgetViolation, collection: true
    attribute :targets, GraphBudgetTargetMeasurement, collection: true

    key_value do
      map "schema_version", to: :schema_version
      map "status", to: :status
      map "incremental", to: :incremental
      map "duration_ms", to: :duration_ms
      map "memory_kb", to: :memory_kb
      map "memory_mb", to: :memory_mb
      map "violations", to: :violations
      map "targets", to: :targets
    end
  end

  # The result of evaluating a build against a budget: the typed result,
  # the diagnostics produced for each violation and a machine-readable
  # report (policy + result + diagnostics).
  class GraphBudgetEvaluation
    attr_reader :budget, :result, :diagnostics

    def initialize(budget:, result:, diagnostics: [])
      @budget = budget
      @result = result
      @diagnostics = Array(diagnostics)
    end

    def passed?
      @result.violations.empty?
    end

    def exceeded?
      !passed?
    end

    def report
      {
        "policy" => GraphCanonical.value(@budget.to_hash),
        "result" => GraphCanonical.value(@result.to_hash),
        "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
      }
    end
  end

  # The performance budget harness: compares a completed build (duration,
  # memory and per-target step timings) against a GraphBudget policy and
  # emits warning (or error, when the budget is strict) diagnostics for
  # every exceeded limit.
  class GraphBudgetHarness
    COLD_BUILD_CODE = "mxg:budget/cold-build-exceeded"
    INCREMENTAL_CODE = "mxg:budget/incremental-exceeded"
    MEMORY_CODE = "mxg:budget/memory-exceeded"
    TARGET_CODE = "mxg:budget/target-exceeded"

    attr_reader :budget

    def initialize(budget:)
      @budget = budget
    end

    # evaluate a completed build's measurements
    def evaluate(duration_ms:, memory_kb: nil, steps: [], incremental: false)
      violations = []
      check_total_duration(violations, duration_ms, incremental)
      check_memory(violations, memory_kb)
      measurements = measure_targets(violations, steps)
      result = GraphBudgetResult.new(
        schema_version: GraphBudget::SCHEMA_VERSION,
        status: violations.empty? ? "ok" : "exceeded",
        incremental: incremental == true,
        duration_ms: duration_ms,
        memory_kb: memory_kb,
        memory_mb: memory_kb ? (memory_kb / 1024.0).round(2) : nil,
        violations: violations,
        targets: measurements,
      )
      GraphBudgetEvaluation.new(
        budget: @budget, result: result,
        diagnostics: violations.map { |violation| diagnostic_for(violation) },
      )
    end

    # evaluate a GraphBuildReport (or anything exposing duration_ms,
    # memory_kb, steps, cache): a build that served cache hits is an
    # incremental build, otherwise a cold build
    def evaluate_build(report)
      cache = report.cache || {}
      incremental = cache["enabled"] == true && cache["hits"].to_i.positive?
      evaluate(
        duration_ms: report.duration_ms,
        memory_kb: report.memory_kb,
        steps: report.steps,
        incremental: incremental,
      )
    end

    private

    def check_total_duration(violations, duration_ms, incremental)
      limit = incremental ? budget.incremental_ms : budget.cold_build_ms
      return if limit.nil? || duration_ms.nil? || duration_ms <= limit

      code = incremental ? INCREMENTAL_CODE : COLD_BUILD_CODE
      metric = incremental ? "incremental_ms" : "cold_build_ms"
      label = incremental ? "incremental edit" : "cold build"
      violations << GraphBudgetViolation.new(
        code: code, metric: metric, limit: limit.to_f, actual: duration_ms.to_f,
        message: "#{label} duration #{format_ms(duration_ms)} exceeds the " \
                 "#{format_ms(limit)} budget",
      )
    end

    def check_memory(violations, memory_kb)
      limit_mb = budget.memory_mb
      return if limit_mb.nil? || memory_kb.nil?

      limit_kb = limit_mb * 1024
      return if memory_kb <= limit_kb

      violations << GraphBudgetViolation.new(
        code: MEMORY_CODE, metric: "memory_mb", limit: limit_mb.to_f,
        actual: (memory_kb / 1024.0).round(2),
        message: "build memory #{(memory_kb / 1024.0).round(2)} MiB exceeds the " \
                 "#{limit_mb} MiB budget",
      )
    end

    def measure_targets(violations, steps)
      steps.map do |step|
        target, status, duration_ms = step_values(step)
        limit = budget.target_budget(target)&.max_ms
        if limit && duration_ms && duration_ms > limit
          violations << GraphBudgetViolation.new(
            code: TARGET_CODE, metric: "target_ms", target: target,
            limit: limit.to_f, actual: duration_ms.to_f,
            message: "target #{target} took #{format_ms(duration_ms)}, " \
                     "exceeding its #{format_ms(limit)} budget",
          )
        end
        GraphBudgetTargetMeasurement.new(
          target: target, status: status, duration_ms: duration_ms,
          limit_ms: limit,
        )
      end
    end

    def step_values(step)
      case step
      when GraphStep then [step.target.to_s, step.status.to_s, step.duration_ms]
      when GraphBudgetTargetMeasurement then [step.target.to_s, step.status.to_s, step.duration_ms]
      else
        raise ArgumentError, "budget harness steps are GraphStep or GraphBudgetTargetMeasurement, got #{step.class}"
      end
    end

    def diagnostic_for(violation)
      severity = budget.strict == true ? GraphDiagnostic::ERROR : GraphDiagnostic::WARNING
      GraphDiagnostic.new(
        severity: severity, code: violation.code, message: violation.message,
        channel: "budget",
        params: {
          "metric" => violation.metric, "target" => violation.target,
          "limit" => violation.limit, "actual" => violation.actual,
        }.compact,
        remediation: "reduce the step's work, raise the budget or use an incremental build",
      )
    end

    def format_ms(value)
      "#{value.round(2)} ms"
    end
  end
end
