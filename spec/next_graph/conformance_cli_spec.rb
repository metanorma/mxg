# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe NextGraph::ConformanceCommand do
  def write_file(root, relative, content)
    path = File.join(root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def run_cli(*args)
    original = $stdout
    $stdout = StringIO.new
    error = nil
    begin
      NextGraph::CLI.start(args)
    rescue StandardError => e
      error = e
    end
    [$stdout.string, error]
  ensure
    $stdout = original
  end

  def kit_yaml(digest: nil)
    tests = <<~YAML
      - id: test-1
        requirement: req-1
        kit: kit-1
        evaluator: status
    YAML
    if digest
      tests += <<~YAML
        - id: test-2
          requirement: req-1
          kit: kit-1
          evaluator: artifact-digest
          input: "sha256:#{digest}"
      YAML
    end
    <<~YAML
      schema_version: "1"
      id: kit-1
      title: Baseline kit
      modalities:
        - id: evaluation
          name: Evaluation
      requirements:
        - id: req-1
          title: Requirement one
          class: baseline
          statement: The artifact passes.
          modality: evaluation
      tests:
      #{tests.lines.map { |line| "  #{line}" }.join}
    YAML
  end

  def schedules_yaml(every_seconds: 3600)
    <<~YAML
      schema_version: "1"
      schedules:
        - id: s1
          kit: kit-1
          every_seconds: #{every_seconds}
    YAML
  end

  def evidence_yaml(status: "pass")
    <<~YAML
      schema_version: "1"
      evidence:
        - id: ev-1
          test: test-1
          requirement: req-1
          status: #{status}
          produced_at: 2026-12-30T01:00:00Z
    YAML
  end

  def build_package(dir, id:, version:)
    FileUtils.mkdir_p(File.join(dir, "ladl"))
    FileUtils.mkdir_p(File.join(dir, "outputs", "site"))
    File.write(File.join(dir, "ladl", "#{id}.lml"), "label style\n")
    File.write(File.join(dir, "outputs", "site", "site.yaml"),
               "base_url: https://example.org/#{id}\n")
    package = NextGraph::FlavorPackage.new(
      schema_version: "1", id: id, version: version, name: id.upcase,
      authors: ["Metanorma"], license: "CC0", lifecycle: "active",
      capabilities: ["metanorma"],
      declarations: NextGraph::FlavorDeclarations.new(
        ladl: "ladl", site: "outputs/site",
      ),
      provenance: NextGraph::FlavorProvenance.new(
        source: "gem", gem: "metanorma-#{id}", version: version,
        path: "data/#{id}",
      ),
    )
    File.write(File.join(dir, "flavor.yaml"), package.to_yaml)
    dir
  end

  def input_files(dir, evidence: evidence_yaml)
    {
      kit: write_file(dir, "kit.yml", kit_yaml),
      schedule: write_file(dir, "schedules.yml", schedules_yaml),
      evidence: write_file(dir, "evidence.yml", evidence),
      state: File.join(dir, "state", "conformance-state.json"),
    }
  end

  it "runs due schedules from static evidence, persists state and reports JSON" do
    Dir.mktmpdir("mxg-conformance-cli") do |dir|
      files = input_files(dir)
      output, error = run_cli(
        "conformance", "tick",
        "--kit", files[:kit], "--schedule", files[:schedule],
        "--evidence", files[:evidence], "--state", files[:state],
        "--now", "2026-12-30T06:00:00Z", "--json",
      )
      expect(error).to be_nil
      report = JSON.parse(output)
      expect(report["now"]).to eq("2026-12-30T06:00:00Z")
      expect(report["runs"].size).to eq(1)
      run = report["runs"].first
      expect(run["schedule"]).to eq("s1")
      expect(run["run"]["status"]).to eq("conformant")
      expect(run["run"]["requirements"].map { |item| item["status"] })
        .to eq(["pass"])
      expect(report["states"].first).to include(
        "schedule" => "s1", "last_run_at" => "2026-12-30T06:00:00Z",
        "last_status" => "conformant",
      )
      expect(File.file?(files[:state])).to be(true)

      saved = NextGraph::ConformanceRunner::ServiceState.load_file(files[:state])
      expect(saved.state_for("s1").last_status).to eq("conformant")

      # the persisted last_run_at suppresses the next run until the cadence
      # elapses
      later, later_error = run_cli(
        "conformance", "tick",
        "--kit", files[:kit], "--schedule", files[:schedule],
        "--evidence", files[:evidence], "--state", files[:state],
        "--now", "2026-12-30T06:30:00Z", "--json",
      )
      expect(later_error).to be_nil
      expect(JSON.parse(later)["runs"]).to eq([])

      due, due_error = run_cli(
        "conformance", "tick",
        "--kit", files[:kit], "--schedule", files[:schedule],
        "--evidence", files[:evidence], "--state", files[:state],
        "--now", "2026-12-30T07:00:00Z", "--json",
      )
      expect(due_error).to be_nil
      expect(JSON.parse(due)["runs"].size).to eq(1)

      status_output, status_error = run_cli(
        "conformance", "status", "--state", files[:state], "--json",
      )
      expect(status_error).to be_nil
      status = JSON.parse(status_output)
      expect(status["states"].first["last_run_at"]).to eq("2026-12-30T07:00:00Z")
      text, text_error = run_cli(
        "conformance", "status", "--state", files[:state],
      )
      expect(text_error).to be_nil
      expect(text).to include("s1: conformant")
    end
  end

  it "fails a run on nonconformant evidence and reports text output" do
    Dir.mktmpdir("mxg-conformance-cli-fail") do |dir|
      files = input_files(dir, evidence: evidence_yaml(status: "fail"))
      output, error = run_cli(
        "conformance", "tick",
        "--kit", files[:kit], "--schedule", files[:schedule],
        "--evidence", files[:evidence], "--now", "2026-12-30T06:00:00Z",
      )
      expect(error).to be_a(NextGraph::GraphValidationError)
      expect(error.message).to include("nonconformant")
      expect(output).to include("schedule s1: nonconformant")
      expect(output).to include("req-1: fail")
    end
  end

  it "uses verified registry package evidence and reports resolution diagnostics" do
    Dir.mktmpdir("mxg-conformance-cli-registry") do |dir|
      source = build_package(File.join(dir, "source"), id: "iho",
                             version: "1.0.0")
      registry_root = File.join(dir, "registry")
      registry = NextGraph::PackageRegistry.new(registry_root)
      entry = registry.publish(source)
      kit_path = write_file(dir, "kit.yml", kit_yaml(digest: entry.checksum))
      schedule_path = write_file(dir, "schedules.yml", schedules_yaml)

      output, error = run_cli(
        "conformance", "tick",
        "--kit", kit_path, "--schedule", schedule_path,
        "--registry-root", registry_root, "--package", "iho",
        "--version", "1.0.0", "--now", "2026-12-30T06:00:00Z", "--json",
      )
      expect(error).to be_nil
      report = JSON.parse(output)
      run = report["runs"].first
      expect(run["run"]["status"]).to eq("conformant")
      expect(run["run"]["requirements"].flat_map { |item| item["tests"] }
        .map { |test| test["outcome"] }).to eq(%w[pass pass])
      expect(report["evidence"]).to include(
        "source" => "package-registry", "package" => "iho",
        "version" => "1.0.0", "diagnostics" => [],
      )

      missing, missing_error = run_cli(
        "conformance", "tick",
        "--kit", kit_path, "--schedule", schedule_path,
        "--registry-root", registry_root, "--package", "missing",
        "--now", "2026-12-30T06:00:00Z", "--json",
      )
      expect(missing_error).to be_a(NextGraph::GraphValidationError)
      missing_report = JSON.parse(missing)
      expect(missing_report["runs"].first["run"]["status"]).to eq("incomplete")
      expect(missing_report["evidence"]["diagnostics"].map { |item| item["code"] })
        .to eq(["mxg:registry/not-found"])
    end
  end

  it "traverses typed conformance nodes from a graph snapshot given by --nodes" do
    Dir.mktmpdir("mxg-conformance-cli-nodes") do |dir|
      files = input_files(dir)
      graph = write_file(dir, "graph.yml", <<~YAML)
        schema_version: "1"
        name: conformance-graph
        nodes:
          - id: req-graph
            kind: requirement
            address: node:requirement/req-graph
            attributes:
              id: req-graph
              title: Graph requirement
              statement: From the graph.
              modality: evaluation
          - id: test-graph
            kind: test
            address: node:test/test-graph
            attributes:
              id: test-graph
              requirement: req-graph
              evaluator: status
          - id: ev-graph
            kind: evidence
            address: node:evidence/ev-graph
            attributes:
              id: ev-graph
              test: test-graph
              status: pass
              produced_at: 2026-12-30T04:00:00Z
      YAML

      output, error = run_cli(
        "conformance", "tick",
        "--kit", files[:kit], "--schedule", files[:schedule],
        "--evidence", files[:evidence], "--nodes", graph,
        "--now", "2026-12-30T06:00:00Z", "--json",
      )
      expect(error).to be_nil
      run = JSON.parse(output)["runs"].first["run"]
      expect(run["status"]).to eq("conformant")
      statuses = run["requirements"].to_h do |item|
        [item["id"], item["status"]]
      end
      expect(statuses).to eq("req-1" => "pass", "req-graph" => "pass")
      graph_requirement = run["requirements"].find { |item| item["id"] == "req-graph" }
      expect(graph_requirement["tests"].first["evidence"]).to eq("ev-graph")
    end
  end

  it "runs a bounded daemon tick loop and supports schedule filters and force" do
    Dir.mktmpdir("mxg-conformance-cli-daemon") do |dir|
      files = input_files(dir)
      output, error = run_cli(
        "conformance", "daemon",
        "--kit", files[:kit], "--schedule", files[:schedule],
        "--evidence", files[:evidence], "--state", files[:state],
        "--poll-seconds", "0", "--max-ticks", "2",
      )
      expect(error).to be_nil
      expect(output.scan(/schedule s1: conformant/).size).to eq(1)
      expect(output).to include("conformance: no due schedules")

      forced, forced_error = run_cli(
        "conformance", "tick",
        "--kit", files[:kit], "--schedule", files[:schedule],
        "--evidence", files[:evidence], "--state", files[:state],
        "--schedule-id", "s1", "--force", "--now", "2026-12-30T06:10:00Z",
        "--json",
      )
      expect(forced_error).to be_nil
      expect(JSON.parse(forced)["runs"].size).to eq(1)
    end
  end

  it "validates the CLI inputs" do
    Dir.mktmpdir("mxg-conformance-cli-validate") do |dir|
      files = input_files(dir)
      _, missing_kit = run_cli(
        "conformance", "tick", "--schedule", files[:schedule],
      )
      expect(missing_kit).to be_a(NextGraph::GraphConfigError)
      expect(missing_kit.message).to include("--kit")

      _, missing_schedule = run_cli(
        "conformance", "tick", "--kit", files[:kit],
      )
      expect(missing_schedule).to be_a(NextGraph::GraphConfigError)
      expect(missing_schedule.message).to include("--schedule")

      _, both = run_cli(
        "conformance", "tick", "--kit", files[:kit],
        "--schedule", files[:schedule], "--evidence", files[:evidence],
        "--package", "iho",
      )
      expect(both).to be_a(NextGraph::GraphConfigError)
      expect(both.message).to include("not both")

      _, unknown = run_cli(
        "conformance", "tick", "--kit", files[:kit],
        "--schedule", files[:schedule], "--schedule-id", "nope",
      )
      expect(unknown).to be_a(NextGraph::GraphConfigError)
      expect(unknown.message).to include("unknown schedule id")

      _, no_state = run_cli("conformance", "status")
      expect(no_state).to be_a(NextGraph::GraphConfigError)
      expect(no_state.message).to include("--state")
    end
  end
end
