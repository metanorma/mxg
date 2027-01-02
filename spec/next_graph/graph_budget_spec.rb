# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe "NextGraph performance budgets" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def quiet
    original = $stdout
    $stdout = StringIO.new
    yield
  ensure
    $stdout = original
  end

  def step(target, duration_ms, status: "built")
    NextGraph::GraphStep.new(
      target: target, kind: "file:metanorma+adoc", processor: "datastruct",
      method: "data2text", status: status, duration_ms: duration_ms,
    )
  end

  def write_config(dir)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: demo
      data_sources:
        - {id: data-a, file: a.yaml, kind: file:yaml}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: demo-processes
      models:
        - {id: out-a, kind: file:metanorma+adoc}
      processes:
        - id: render-a
          processor: datastruct
          method: data2text
          input:
            data: data-a
          output: out-a
    YAML
    write(dir, "output.yml", <<~YAML)
      schema_version: "1"
      id: demo-output
      outputs:
        - id: out-a
          processor: files
          method: write
          input:
            model: out-a
          args:
            destination: out-a
    YAML
    write(dir, "a.yaml", "title: A\nvalue: 1\n")
    input
  end

  it "loads a typed budget policy from YAML" do
    Dir.mktmpdir("mxg-budget-load") do |dir|
      path = write(dir, "budget.yml", <<~YAML)
        schema_version: "1"
        cold_build_ms: 2000
        incremental_ms: 200
        memory_mb: 2048
        targets:
          - target: out-a
            max_ms: 1500
      YAML
      budget = NextGraph::GraphBudget.load(path)
      expect(budget.schema_version).to eq("1")
      expect(budget.cold_build_ms).to eq(2000)
      expect(budget.incremental_ms).to eq(200)
      expect(budget.memory_mb).to eq(2048.0)
      expect(budget.targets.first.target).to eq("out-a")
      expect(budget.target_budget("out-a").max_ms).to eq(1500)
      expect(budget.configured?).to be(true)
      expect(budget.to_hash).to include(
        "cold_build_ms" => 2000, "incremental_ms" => 200,
        "memory_mb" => 2048.0
      )

      bad = write(dir, "bad-budget.yml", "schema_version: \"9\"\ncold_build_ms: 1\n")
      expect { NextGraph::GraphBudget.load(bad) }
        .to raise_error(NextGraph::GraphConfigError, /unsupported schema_version/)
      expect { NextGraph::GraphBudget.load(File.join(dir, "missing.yml")) }
        .to raise_error(NextGraph::GraphConfigError, /cannot be read/)
    end
  end

  it "evaluates duration, memory and per-target budgets with warning diagnostics" do
    budget = NextGraph::GraphBudget.new(
      schema_version: "1", cold_build_ms: 100, incremental_ms: 20,
      memory_mb: 1, targets: [
        NextGraph::GraphBudgetTarget.new(target: "out-a", max_ms: 10),
      ],
    )
    harness = NextGraph::GraphBudgetHarness.new(budget: budget)

    within = harness.evaluate(
      duration_ms: 50.0, memory_kb: 512,
      steps: [step("data-a", 1.0), step("out-a", 5.0)],
      incremental: false,
    )
    expect(within.passed?).to be(true)
    expect(within.result.status).to eq("ok")
    expect(within.result.violations).to be_empty
    expect(within.result.memory_mb).to eq(0.5)
    expect(within.result.targets.map(&:target)).to eq(["data-a", "out-a"])
    expect(within.result.targets.last.limit_ms).to eq(10)
    expect(within.diagnostics).to be_empty

    exceeded = harness.evaluate(
      duration_ms: 250.0, memory_kb: 4096,
      steps: [step("out-a", 50.0)],
      incremental: false,
    )
    expect(exceeded.exceeded?).to be(true)
    expect(exceeded.result.status).to eq("exceeded")
    expect(exceeded.result.violations.map(&:code)).to eq([
      "mxg:budget/cold-build-exceeded",
      "mxg:budget/memory-exceeded",
      "mxg:budget/target-exceeded",
    ])
    expect(exceeded.diagnostics.map(&:severity)).to eq(%w[warning warning warning])
    expect(exceeded.diagnostics.map(&:code)).to eq(exceeded.result.violations.map(&:code))
    report = exceeded.report
    expect(report["policy"]).to include("cold_build_ms" => 100)
    expect(report["result"]).to include("status" => "exceeded")
    expect(report["diagnostics"].size).to eq(3)
  end

  it "uses the incremental limit for warm builds and promotes violations when strict" do
    budget = NextGraph::GraphBudget.new(
      schema_version: "1", cold_build_ms: 1, incremental_ms: 20,
      targets: [NextGraph::GraphBudgetTarget.new(target: "out-a", max_ms: 30)],
    )
    harness = NextGraph::GraphBudgetHarness.new(budget: budget)
    warm = harness.evaluate(
      duration_ms: 15.0, memory_kb: 512,
      steps: [step("out-a", 5.0, status: "cached")], incremental: true,
    )
    expect(warm.passed?).to be(true)
    expect(warm.result.incremental).to be(true)
    expect(warm.result.targets.first.status).to eq("cached")

    over = harness.evaluate(
      duration_ms: 25.0, memory_kb: 512,
      steps: [step("out-a", 5.0, status: "built")], incremental: true,
    )
    expect(over.result.violations.map(&:code)).to eq(["mxg:budget/incremental-exceeded"])

    strict_budget = NextGraph::GraphBudget.new(
      schema_version: "1", cold_build_ms: 1, strict: true,
    )
    strict = NextGraph::GraphBudgetHarness.new(budget: strict_budget).evaluate(
      duration_ms: 10.0, memory_kb: 512, steps: [], incremental: false,
    )
    expect(strict.diagnostics.map(&:severity)).to eq(["error"])
    expect(strict.passed?).to be(false)
  end

  it "evaluates a GraphBuildReport as incremental when cache hits were served" do
    budget = NextGraph::GraphBudget.new(
      schema_version: "1", cold_build_ms: 1, incremental_ms: 1000,
    )
    harness = NextGraph::GraphBudgetHarness.new(budget: budget)
    diagnostic_report = NextGraph::GraphDiagnosticReport.new(config_paths: [])
    report = NextGraph::GraphBuildReport.new(
      config_paths: [], steps: [step("out-a", 5.0, status: "cached")],
      cache: { "enabled" => true, "hits" => 1, "misses" => 0 },
      diagnostic_report: diagnostic_report, duration_ms: 10.0, memory_kb: 512,
    )
    evaluation = harness.evaluate_build(report)
    expect(evaluation.passed?).to be(true)
    expect(evaluation.result.incremental).to be(true)
  end

  it "evaluates the build against a budget policy and records it in the build report" do
    Dir.mktmpdir("mxg-build-budget") do |dir|
      input = write_config(dir)
      policy = write(dir, "budget.yml", <<~YAML)
        schema_version: "1"
        cold_build_ms: 0
        incremental_ms: 600000
        targets:
          - target: out-a
            max_ms: 0
      YAML

      cold = NextGraph::Build.new([input], budget: policy)
      quiet { cold.run }

      expect(cold.budget).to be_a(NextGraph::GraphBudget)
      expect(cold.budget_evaluation).not_to be_nil
      expect(cold.budget_evaluation.exceeded?).to be(true)
      expect(cold.budget_evaluation.result.violations.map(&:code))
        .to include("mxg:budget/cold-build-exceeded", "mxg:budget/target-exceeded")
      expect(cold.all_diagnostics.map(&:code))
        .to include("mxg:budget/cold-build-exceeded", "mxg:budget/target-exceeded")
      expect(cold.all_diagnostics.map(&:severity)).to all(eq("warning"))

      report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
      expect(report["budget"]["policy"]).to include(
        "cold_build_ms" => 0, "incremental_ms" => 600000,
      )
      expect(report["budget"]["result"]["status"]).to eq("exceeded")
      expect(report["budget"]["result"]["violations"].map { |item| item["code"] })
        .to include("mxg:budget/cold-build-exceeded", "mxg:budget/target-exceeded")
      expect(report["diagnostics"]["diagnostics"].map { |item| item["code"] })
        .to include("mxg:budget/cold-build-exceeded")
      expect(report["selection"]["selected"].map { |item| item["target"] })
        .to include("out-a")

      # the warm rebuild serves cache hits, so the incremental limit applies
      warm_policy = write(dir, "warm-budget.yml", <<~YAML)
        schema_version: "1"
        cold_build_ms: 0
        incremental_ms: 600000
      YAML
      warm = NextGraph::Build.new([input], budget: warm_policy)
      quiet { warm.run }
      expect(warm.budget_evaluation.passed?).to be(true)
      expect(warm.budget_evaluation.result.incremental).to be(true)
      warm_report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
      expect(warm_report["budget"]["result"]["status"]).to eq("ok")
      expect(warm_report["diagnostics"]["diagnostics"].map { |item| item["code"] })
        .not_to include("mxg:budget/cold-build-exceeded")
    end
  end

  it "fails a build whose strict budget is exceeded" do
    Dir.mktmpdir("mxg-build-budget-strict") do |dir|
      input = write_config(dir)
      budget = NextGraph::GraphBudget.new(
        schema_version: "1", cold_build_ms: 0, strict: true,
      )
      build = NextGraph::Build.new([input], budget: budget)
      expect { quiet { build.run } }.to raise_error(
        NextGraph::GraphValidationError, /1 error\(s\)/
      )

      report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
      expect(report["status"]).to eq("failed")
      expect(report["budget"]["result"]["status"]).to eq("exceeded")
      expect(report["budget"]["result"]["violations"].map { |item| item["code"] })
        .to include("mxg:budget/cold-build-exceeded")
      expect(report["diagnostics"]["summary"]["error"]).to be >= 1
      expect(build.build_report.diagnostic_report.errors.map(&:code))
        .to include("mxg:budget/cold-build-exceeded")
    end
  end

  it "attaches a budget evaluation to a build report through the report API" do
    Dir.mktmpdir("mxg-budget-report") do |dir|
      input = write_config(dir)
      build = NextGraph::Build.new([input])
      quiet { build.run }

      budget = NextGraph::GraphBudget.new(
        schema_version: "1", cold_build_ms: 0,
        targets: [NextGraph::GraphBudgetTarget.new(target: "out-a", max_ms: 0)],
      )
      evaluation = NextGraph::GraphBudgetHarness.new(budget: budget)
                                                .evaluate_build(build.build_report)
      diagnostics = build.all_diagnostics + evaluation.diagnostics
      report = NextGraph::GraphBuildReport.new(
        config_paths: [input], steps: build.executor.steps,
        artifacts: build.artifacts, cache: build.executor.cache_stats,
        diagnostic_report: NextGraph::GraphDiagnosticReport.new(
          diagnostics: diagnostics, config_paths: [input],
        ),
        duration_ms: build.build_report.duration_ms,
        memory_kb: build.build_report.memory_kb,
        selection: NextGraph::GraphSelection.build(
          resolver: build.resolver, dag: build.resolver.dag(nil), targets: nil,
        ),
        budget: evaluation,
      ).report
      expect(report["budget"]["result"]["status"]).to eq("exceeded")
      expect(report["budget"]["result"]["violations"].map { |item| item["code"] })
        .to include("mxg:budget/cold-build-exceeded", "mxg:budget/target-exceeded")
      expect(report["diagnostics"]["diagnostics"].map { |item| item["code"] })
        .to include("mxg:budget/cold-build-exceeded")
      expect(report["selection"]["selected"].map { |item| item["target"] })
        .to include("out-a")
    end
  end
end
