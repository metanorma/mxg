# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::ConformanceDaemon do
  def kit
    NextGraph::ConformanceRunner::Kit.new(
      id: "kit-1",
      modalities: [NextGraph::ConformanceRunner::Modality.new(id: "evaluation")],
      requirements: [
        NextGraph::ConformanceRunner::Requirement.new(
          id: "req-1", modality: "evaluation",
        ),
      ],
      tests: [
        NextGraph::ConformanceRunner::Test.new(
          id: "test-1", requirement_id: "req-1", evaluator: "status",
        ),
      ],
    )
  end

  def evidence_source
    NextGraph::ConformanceRunner::StaticEvidenceSource.new(
      evidence: [
        NextGraph::ConformanceRunner::Evidence.new(
          id: "ev-1", test_id: "test-1", requirement_id: "req-1",
          status: "pass", produced_at: "2026-12-30T01:00:00Z",
        ),
      ],
    )
  end

  def service
    NextGraph::ConformanceRunner::Service.new(
      kits: [kit],
      schedules: [
        NextGraph::ConformanceRunner::Schedule.new(
          id: "s1", kit_id: "kit-1", every_seconds: 3600,
        ),
      ],
      evidence_source: evidence_source,
    )
  end

  it "ticks synchronously, persists state and invokes the on_tick callback" do
    Dir.mktmpdir("mxg-conformance-daemon") do |dir|
      state_path = File.join(dir, "state", "conformance-state.yml")
      seen = []
      daemon = described_class.new(
        service: service, state_path: state_path, poll_seconds: 0,
        on_tick: lambda do |item, runs, time|
          seen << [item.ticks, runs.size, time.iso8601]
        end,
      )
      expect(daemon.ticks).to eq(0)
      runs = daemon.tick_once(now: Time.utc(2026, 12, 30, 6, 0, 0))
      expect(runs.size).to eq(1)
      expect(runs.first).to be_conformant
      expect(daemon.ticks).to eq(1)
      expect(daemon.last_runs).to eq(runs)
      expect(seen).to eq([[1, 1, "2026-12-30T06:00:00Z"]])
      expect(File.file?(state_path)).to be(true)
      saved = NextGraph::ConformanceRunner::ServiceState.load_file(state_path)
      expect(saved.state_for("s1").last_status).to eq("conformant")

      # not due before the cadence elapses; the persisted state is reused
      second = daemon.tick_once(now: Time.utc(2026, 12, 30, 6, 30, 0))
      expect(second).to eq([])
      expect(daemon.ticks).to eq(2)
    end
  end

  it "runs the tick loop on an in-process background thread and stops after max_ticks" do
    Dir.mktmpdir("mxg-conformance-daemon-thread") do |dir|
      state_path = File.join(dir, "state.yml")
      ticks = []
      daemon = described_class.new(
        service: service, state_path: state_path, poll_seconds: 0,
        on_tick: lambda do |item, _runs, time|
          ticks << [item.ticks, time.iso8601]
        end,
      )
      daemon.start(max_ticks: 2).wait(timeout: 10)
      expect(daemon.running?).to be(false)
      expect(daemon.failed?).to be(false)
      expect(daemon.ticks).to eq(2)
      expect(ticks.map(&:first)).to eq([1, 2])
      expect(File.file?(state_path)).to be(true)
    end
  end

  it "stops a running loop and reports a tick error" do
    Dir.mktmpdir("mxg-conformance-daemon-stop") do |dir|
      state_path = File.join(dir, "state.yml")
      daemon = described_class.new(
        service: service, state_path: state_path, poll_seconds: 0.01,
      )
      expect(daemon.stopped?).to be(false)
      daemon.stop
      expect(daemon.stopped?).to be(true)
      daemon.start(max_ticks: 1).wait(timeout: 10)
      expect(daemon.running?).to be(false)
      expect(daemon.ticks).to eq(1)

      broken = Class.new(NextGraph::ConformanceRunner::Service) do
        def tick(now: Time.now.utc)
          raise "tick failed"
        end
      end.new(kits: [kit], schedules: [])
      failing = described_class.new(service: broken, poll_seconds: 0)
      failing.start(max_ticks: 1).wait(timeout: 10)
      expect(failing.failed?).to be(true)
      expect(failing.error.message).to eq("tick failed")
    end
  end
end
