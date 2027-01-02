# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::ConformanceRunner do
  CONFORMANCE_KIT_YAML = <<~YAML
    schema_version: "1"
    id: kit-1
    title: Baseline kit
    modalities:
      - id: evaluation
        name: Evaluation
        description: Observed evaluation of an artifact
    requirements:
      - id: req-1
        title: Requirement one
        class: baseline
        statement: The artifact is present and matches its digest.
        modality: evaluation
      - id: req-2
        title: Requirement two
        class: baseline
        statement: The artifact is validated.
        modality: evaluation
    tests:
      - id: test-1
        requirement: req-1
        kit: kit-1
        evaluator: status
      - id: test-2
        requirement: req-1
        kit: kit-1
        evaluator: artifact-digest
        input: "sha256:abc123"
      - id: test-3
        requirement: req-2
        kit: kit-1
  YAML

  def kit
    NextGraph::ConformanceRunner::Kit.from_yaml(CONFORMANCE_KIT_YAML)
  end

  def evidence(id:, test:, status: "pass", artifact_sha256: nil,
               produced_at: "2026-12-30T01:00:00Z", requirement: nil)
    NextGraph::ConformanceRunner::Evidence.new(
      id: id, test_id: test, requirement_id: requirement, status: status,
      artifact_sha256: artifact_sha256, produced_at: produced_at,
    )
  end

  let(:passing_evidence) do
    [
      evidence(id: "ev-1b", test: "test-1", status: "fail",
               produced_at: "2026-12-29T00:00:00Z"),
      evidence(id: "ev-1", test: "test-1", status: "pass",
               produced_at: "2026-12-30T01:00:00Z"),
      evidence(id: "ev-2", test: "test-2", status: "pass",
               artifact_sha256: "abc123", produced_at: "2026-12-30T01:00:00Z"),
    ]
  end

  def node(id:, kind:, attributes:)
    NextGraph::NodeContract.new(
      id: id, kind: kind, family: "data", address: "node:#{kind}/#{id}",
      attributes: attributes,
    )
  end

  it "loads a kit from YAML and reports per-requirement status" do
    runner = described_class.new(kit: kit)
    run = runner.run(evidence: passing_evidence, now: Time.utc(2026, 12, 30, 2, 0, 0))

    expect(run.kit_id).to eq("kit-1")
    expect(run.id).to eq("kit-1@2026-12-30T02:00:00Z")
    expect(run.status).to eq("incomplete")
    expect(run).not_to be_conformant

    req1 = run.requirement_status("req-1")
    expect(req1).to be_pass
    expect(req1.tests.map(&:outcome)).to eq(%w[pass pass])
    # the latest evidence (by produced_at) wins: the failing older record
    # does not override the later passing one
    expect(req1.tests.first.evidence.id).to eq("ev-1")

    req2 = run.requirement_status("req-2")
    expect(req2).to be_incomplete
    expect(req2.tests.map(&:outcome)).to eq(["missing"])
    expect(req2.diagnostics.map(&:code)).to include("mxg:conformance/missing-evidence")

    report = run.to_report
    expect(report["requirements"].map { |item| item["status"] }).to eq(%w[pass incomplete])
    expect(report["kit"]).to eq("kit-1")
  end

  it "reports failed tests, digest mismatches and nonconformant requirements" do
    bad_evidence = [
      evidence(id: "ev-1", test: "test-1", status: "pass"),
      evidence(id: "ev-2", test: "test-2", status: "pass",
               artifact_sha256: "wrong-digest"),
      evidence(id: "ev-3", test: "test-3", status: "pass"),
    ]
    run = described_class.new(kit: kit).run(
      evidence: bad_evidence, now: Time.utc(2026, 12, 30, 2, 0, 0),
      run_id: "run-custom",
    )
    expect(run.id).to eq("run-custom")
    expect(run.status).to eq("nonconformant")

    req1 = run.requirement_status("req-1")
    expect(req1).to be_fail
    codes = req1.diagnostics.map(&:code)
    expect(codes).to include("mxg:conformance/test-failed")
    expect(codes).to include("mxg:conformance/requirement-failed")
    failed = req1.tests.find { |item| item.test.id == "test-2" }
    expect(failed.outcome).to eq("fail")
    expect(failed.detail).to include("artifact digest mismatch")

    expect(run.requirement_status("req-2")).to be_pass
  end

  it "reports a failing evidence status and unknown evaluators as errors" do
    failing = [evidence(id: "ev-1", test: "test-1", status: "fail"),
               evidence(id: "ev-2", test: "test-2", status: "pass", artifact_sha256: "abc123"),
               evidence(id: "ev-3", test: "test-3", status: "pass")]
    run = described_class.new(kit: kit).run(evidence: failing)
    expect(run.requirement_status("req-1")).to be_fail
    expect(run.requirement_status("req-1").diagnostics.map(&:code))
      .to include("mxg:conformance/test-failed")

    custom = NextGraph::ConformanceRunner::Kit.new(
      id: "kit-unknown",
      modalities: [NextGraph::ConformanceRunner::Modality.new(id: "evaluation")],
      requirements: [
        NextGraph::ConformanceRunner::Requirement.new(
          id: "req-x", modality: "evaluation",
        ),
      ],
      tests: [
        NextGraph::ConformanceRunner::Test.new(
          id: "test-x", requirement_id: "req-x", evaluator: "no-such-evaluator",
        ),
      ],
    )
    unknown = described_class.new(kit: custom).run(evidence: [])
    status = unknown.requirement_status("req-x")
    expect(status).to be_fail
    expect(status.tests.first.outcome).to eq("error")
    expect(status.diagnostics.map(&:code)).to include("mxg:conformance/unknown-evaluator")
  end

  it "reports requirements without tests and unknown modalities" do
    custom = NextGraph::ConformanceRunner::Kit.new(
      id: "kit-incomplete",
      modalities: [NextGraph::ConformanceRunner::Modality.new(id: "evaluation")],
      requirements: [
        NextGraph::ConformanceRunner::Requirement.new(
          id: "req-none", modality: "evaluation",
        ),
        NextGraph::ConformanceRunner::Requirement.new(
          id: "req-modality", modality: "simulation",
          tests: ["test-m"],
        ),
      ],
      tests: [
        NextGraph::ConformanceRunner::Test.new(
          id: "test-m", requirement_id: "req-modality",
        ),
      ],
    )
    evidence_list = [evidence(id: "ev-m", test: "test-m", status: "pass")]
    run = described_class.new(kit: custom).run(evidence: evidence_list)

    no_tests = run.requirement_status("req-none")
    expect(no_tests).to be_incomplete
    expect(no_tests.diagnostics.map(&:code)).to include("mxg:conformance/no-tests")
    expect(no_tests.diagnostics.first).to be_warning

    modality = run.requirement_status("req-modality")
    expect(modality).to be_fail
    expect(modality.diagnostics.map(&:code)).to include("mxg:conformance/unknown-modality")
    expect(modality.tests.first.outcome).to eq("pass")
  end

  it "traverses typed conformance nodes in the graph" do
    nodes = [
      node(kind: "modality", id: "evaluation", attributes: {
        "id" => "evaluation", "name" => "Evaluation",
      }),
      node(kind: "requirement", id: "req-g", attributes: {
        "id" => "req-g", "title" => "Graph requirement", "class" => "graph",
        "statement" => "From the graph.", "modality" => "evaluation",
      }),
      node(kind: "test", id: "test-g", attributes: {
        "id" => "test-g", "requirement" => "req-g", "evaluator" => "status",
      }),
      NextGraph::GraphObject.new(
        id: "ev-g", kind: "evidence",
        attributes: NextGraph::GraphRecord.from(
          "id" => "ev-g", "test" => "test-g", "status" => "pass",
          "produced_at" => "2026-12-30T04:00:00Z",
        ),
      ),
    ]
    run = described_class.new.run(nodes: nodes, now: Time.utc(2026, 12, 30, 5, 0, 0))
    status = run.requirement_status("req-g")
    expect(status).to be_pass
    expect(status.tests.first.evidence.id).to eq("ev-g")
    expect(run).to be_conformant
    expect(run.kit_id).to eq("")
  end

  it "merges graph nodes with the kit and records graph evidence alongside kit evidence" do
    nodes = [
      node(kind: "requirement", id: "req-g", attributes: {
        "id" => "req-g", "title" => "Graph requirement", "modality" => "evaluation",
      }),
      node(kind: "test", id: "test-g", attributes: {
        "id" => "test-g", "requirement" => "req-g", "evaluator" => "presence",
      }),
      node(kind: "evidence", id: "ev-g", attributes: {
        "id" => "ev-g", "test" => "test-g", "status" => "pass",
        "produced_at" => "2026-12-30T04:00:00Z",
      }),
    ]
    run = described_class.new(kit: kit).run(
      evidence: passing_evidence, nodes: nodes,
      now: Time.utc(2026, 12, 30, 5, 0, 0),
    )
    expect(run.requirement_status("req-g")).to be_pass
    expect(run.requirement_status("req-1")).to be_pass
    expect(run.requirement_status("req-2")).to be_incomplete
    expect(run.statuses.map { |item| item.requirement.id })
      .to eq(%w[req-1 req-2 req-g])
  end

  it "evaluates builder/parity diagnostics with the diagnostics-clean evaluator" do
    parity_kit = NextGraph::ConformanceRunner::Kit.new(
      id: "kit-parity",
      modalities: [NextGraph::ConformanceRunner::Modality.new(id: "evaluation")],
      requirements: [
        NextGraph::ConformanceRunner::Requirement.new(
          id: "req-parity", title: "Parity", conformance_class: "parity",
          modality: "evaluation",
        ),
      ],
      tests: [
        NextGraph::ConformanceRunner::Test.new(
          id: "test-parity", requirement_id: "req-parity",
          evaluator: "diagnostics-clean", input: "mxg:parity/",
        ),
      ],
    )
    runner = described_class.new(kit: parity_kit)

    clean = runner.run(diagnostics: [])
    expect(clean.requirement_status("req-parity")).to be_pass

    warning_only = runner.run(
      diagnostics: [
        NextGraph::GraphDiagnostic.warning("warn", code: "mxg:parity/route-warning"),
      ],
    )
    expect(warning_only.requirement_status("req-parity")).to be_pass

    failing = runner.run(
      diagnostics: [
        NextGraph::GraphDiagnostic.error("missing route", code: "mxg:parity/missing-route"),
        NextGraph::GraphDiagnostic.error("other", code: "mxg:other/failure"),
      ],
    )
    status = failing.requirement_status("req-parity")
    expect(status).to be_fail
    expect(status.diagnostics.map(&:code)).to include("mxg:conformance/test-failed")
    expect(status.tests.first.detail).to include("mxg:parity/missing-route")
    expect(failing.diagnostics.map(&:code)).to include("mxg:parity/missing-route")

    expect { runner.run(diagnostics: ["not a diagnostic"]) }
      .to raise_error(ArgumentError, /GraphDiagnostic/)
  end

  describe NextGraph::ConformanceRunner::Cron do
    it "matches minutes, hours, lists, ranges, steps and weekdays" do
      expect(described_class.parse("0 6 * * *").matches?(Time.utc(2026, 12, 30, 6, 0))).to eq(true)
      expect(described_class.parse("0 6 * * *").matches?(Time.utc(2026, 12, 30, 6, 1))).to eq(false)
      fifteen = described_class.parse("*/15 * * * *")
      expect(fifteen.matches?(Time.utc(2026, 12, 30, 6, 45))).to eq(true)
      expect(fifteen.matches?(Time.utc(2026, 12, 30, 6, 46))).to eq(false)
      weekday = described_class.parse("0 6 * * 1-5")
      expect(weekday.matches?(Time.utc(2026, 1, 5, 6, 0))).to eq(true) # Monday
      expect(weekday.matches?(Time.utc(2026, 1, 3, 6, 0))).to eq(false) # Saturday
      sunday = described_class.parse("30 5 * * 7")
      expect(sunday.matches?(Time.utc(2026, 1, 4, 5, 30))).to eq(true)
    end

    it "finds the next matching minute after a time" do
      every_15 = described_class.parse("*/15 * * * *")
      expect(every_15.next_after(Time.utc(2026, 12, 30, 6, 1)))
        .to eq(Time.utc(2026, 12, 30, 6, 15))
      daily = described_class.parse("0 6 * * *")
      expect(daily.next_after(Time.utc(2026, 12, 30, 6, 0)))
        .to eq(Time.utc(2026, 12, 31, 6, 0))
    end

    it "rejects invalid cron expressions" do
      expect { described_class.parse("0 6 * *") }.to raise_error(ArgumentError, /5 fields/)
      expect { described_class.parse("60 * * * *") }.to raise_error(ArgumentError, /out of bounds/)
      expect { described_class.parse("*/0 * * * *") }.to raise_error(ArgumentError, /positive/)
      expect { described_class.parse("0 6 * * 8") }.to raise_error(ArgumentError, /out of bounds/)
    end
  end

  describe NextGraph::ConformanceRunner::Schedule do
    def schedule(**attributes)
      described_class.new(**attributes)
    end

    it "evaluates interval schedules" do
      interval = schedule(id: "s1", kit_id: "kit-1", every_seconds: 3600)
      expect(interval.cadence?).to eq(true)
      expect(interval.due?(now: Time.utc(2026, 12, 30, 6, 0, 0))).to eq(true)
      expect(interval.due?(now: Time.utc(2026, 12, 30, 6, 59, 59),
                           last_run_at: "2026-12-30T06:00:00Z")).to eq(false)
      expect(interval.due?(now: Time.utc(2026, 12, 30, 7, 0, 0),
                           last_run_at: "2026-12-30T06:00:00Z")).to eq(true)
      expect(interval.next_run_after(Time.utc(2026, 12, 30, 6, 0, 0)))
        .to eq(Time.utc(2026, 12, 30, 7, 0, 0))
    end

    it "evaluates cron schedules and records the last run" do
      cron = schedule(id: "s2", kit_id: "kit-1", cron: "0 6 * * *")
      expect(cron.due?(now: Time.utc(2026, 12, 30, 6, 0, 0))).to eq(true)
      expect(cron.due?(now: Time.utc(2026, 12, 30, 6, 0, 30),
                       last_run_at: "2026-12-30T06:00:00Z")).to eq(false)
      expect(cron.due?(now: Time.utc(2026, 12, 30, 6, 0, 0),
                       last_run_at: "2026-12-29T06:00:00Z")).to eq(true)
      expect(cron.due?(now: Time.utc(2026, 12, 30, 7, 0, 0))).to eq(false)
      expect(cron.next_run_after(Time.utc(2026, 12, 30, 5, 30, 0)))
        .to eq(Time.utc(2026, 12, 30, 6, 0, 0))

      recorded = schedule(id: "s3", kit_id: "kit-1", cron: "0 6 * * *",
                          last_run_at: "2026-12-30T06:00:00Z")
      expect(recorded.due?(now: Time.utc(2026, 12, 30, 6, 0, 0))).to eq(false)
    end

    it "treats schedules without a cadence as on-demand only" do
      manual = schedule(id: "s4", kit_id: "kit-1")
      expect(manual.cadence?).to eq(false)
      expect(manual.due?(now: Time.utc(2026, 12, 30, 6, 0, 0))).to eq(false)
      expect(manual.next_run_after).to be_nil
    end
  end

  describe NextGraph::ConformanceRunner::Service do
    it "runs due schedules on tick and records their state" do
      conformance_kit = kit
      schedules = [
        NextGraph::ConformanceRunner::Schedule.new(
          id: "s1", kit_id: "kit-1", every_seconds: 3600,
        ),
        NextGraph::ConformanceRunner::Schedule.new(
          id: "s2", kit_id: "kit-1", cron: "0 6 * * *",
        ),
        NextGraph::ConformanceRunner::Schedule.new(id: "s3", kit_id: "kit-1"),
      ]
      service = described_class.new(
        kits: [conformance_kit],
        schedules: schedules,
        evidence_source: NextGraph::ConformanceRunner::StaticEvidenceSource.new(
          evidence: passing_evidence + [evidence(id: "ev-3", test: "test-3", status: "pass")],
        ),
      )

      t0 = Time.utc(2026, 12, 30, 6, 0, 0)
      expect(service.due_schedules(now: t0).map(&:id)).to eq(%w[s1 s2])
      runs = service.tick(now: t0)
      expect(runs.size).to eq(2)
      expect(runs.map { |item| item.schedule.id }).to eq(%w[s1 s2])
      expect(runs.all?(&:conformant?)).to eq(true)
      expect(runs.first.run.schedule_id).to eq("s1")
      expect(runs.first.run.started_at).to eq("2026-12-30T06:00:00Z")
      expect(service.state_for("s1").last_status).to eq("conformant")
      expect(service.state_for("s1").last_run_id).to eq(runs.first.run.id)
      expect(service.state_for("s1").last_run_at).to eq("2026-12-30T06:00:00Z")
      expect(service.state_for("s3")).to be_nil

      expect(service.tick(now: t0)).to be_empty

      next_runs = service.tick(now: Time.utc(2026, 12, 30, 7, 0, 0))
      expect(next_runs.map { |item| item.schedule.id }).to eq(["s1"])
      expect(service.state_for("s1").last_run_at).to eq("2026-12-30T07:00:00Z")

      next_day = service.tick(now: Time.utc(2026, 12, 31, 6, 0, 0))
      expect(next_day.map { |item| item.schedule.id }).to eq(%w[s1 s2])
      expect(service.state_for("s2").last_run_at).to eq("2026-12-31T06:00:00Z")
    end

    it "feeds service diagnostics into the run and validates kit resolution" do
      parity_kit = NextGraph::ConformanceRunner::Kit.new(
        id: "kit-parity",
        modalities: [NextGraph::ConformanceRunner::Modality.new(id: "evaluation")],
        requirements: [
          NextGraph::ConformanceRunner::Requirement.new(
            id: "req-parity", modality: "evaluation",
          ),
        ],
        tests: [
          NextGraph::ConformanceRunner::Test.new(
            id: "test-parity", requirement_id: "req-parity",
            evaluator: "diagnostics-clean", input: "mxg:parity/",
          ),
        ],
      )
      schedule = NextGraph::ConformanceRunner::Schedule.new(
        id: "s-parity", kit_id: "kit-parity", every_seconds: 60,
      )
      service = described_class.new(
        kits: [parity_kit], schedules: [schedule],
        diagnostics: [
          NextGraph::GraphDiagnostic.error("broken link", code: "mxg:parity/broken-link"),
        ],
      )
      runs = service.tick(now: Time.utc(2026, 12, 30, 6, 0, 0))
      expect(runs.first.run).not_to be_conformant
      expect(runs.first.run.diagnostics.map(&:code))
        .to include("mxg:parity/broken-link")
      expect(service.state_for("s-parity").last_status).to eq("nonconformant")

      expect { service.kit_for("missing") }
        .to raise_error(ArgumentError, /unknown conformance kit/)
      expect { NextGraph::ConformanceRunner::EvidenceSource.new.evidence_for(kit: nil) }
        .to raise_error(NotImplementedError)
      source = NextGraph::ConformanceRunner::StaticEvidenceSource.new(
        evidence: [evidence(id: "ev-1", test: "test-1", status: "pass")],
      )
      expect(source.evidence_for(kit: kit).map(&:id)).to eq(["ev-1"])
    end
  end

  it "validates typed conformance statuses" do
    expect { NextGraph::ConformanceRunner::Outcome.new(outcome: :maybe) }
      .to raise_error(ArgumentError, /unknown test outcome/)
    expect { NextGraph::ConformanceRunner::TestStatus.new(test: nil, evidence: nil, outcome: :maybe) }
      .to raise_error(ArgumentError, /unknown test status/)
    expect { NextGraph::ConformanceRunner::RequirementStatus.new(requirement: nil, status: :maybe) }
      .to raise_error(ArgumentError, /unknown requirement status/)
    expect(kit.to_report["modalities"].first["id"]).to eq("evaluation")
    expect(kit.to_report["tests"].map { |item| item["evaluator"] })
      .to eq(%w[status artifact-digest status])
  end
end
