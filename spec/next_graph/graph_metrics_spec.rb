# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "tmpdir"

RSpec.describe NextGraph::GraphMetrics do
  def now
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  it "samples the process RSS and refreshes on demand" do
    described_class.refresh_rss!
    sample = described_class.rss_kb
    expect(sample).to be_nil.or be_a(Integer)
    expect(sample).to be_nil.or be_positive

    refreshed = described_class.sample_rss!
    expect(refreshed).to be_nil.or be_a(Integer)
    expect(refreshed).to be_nil.or be_positive
  end

  it "probes RSS fresh on each call instead of caching a process-start value" do
    before = described_class.rss_kb
    expect(before).to be_nil.or be_positive

    held = Array.new(64) { "x" * 524_288 }
    after = described_class.rss_kb
    expect(after).to be_nil.or be_positive
    expect(after).to be > before if before && after

    held.clear
  end

  it "samples peak RSS at or above the current RSS" do
    current = described_class.rss_kb
    peak = described_class.peak_rss_kb
    expect(peak).to be_nil.or be_a(Integer)
    expect(peak).to be_nil.or be_positive
    expect(peak).to be >= current if current && peak
  end

  it "probes RSS cheaply without spawning ps per call" do
    started = now
    200.times { described_class.rss_kb }
    elapsed = now - started

    # a ps(1) probe per call takes seconds for 200 calls on macOS; the
    # native /proc or Fiddle probe is a plain read
    expect(elapsed).to be < 0.5
  end
end

class MetricsSpecAllocateAction < NextGraph::GraphProcessAction
  class << self
    attr_accessor :held
  end

  method_name "emit"

  def call
    self.class.held ||= []
    self.class.held.concat(Array.new(24) { "m" * 1_048_576 })
    NextGraph::GraphModel.new(id: result_id, kind: result_kind,
                              content: "ok")
  end
end

class MetricsSpecProcessor < NextGraph::Processor
  processor_name "metrics-spec"
  actions MetricsSpecAllocateAction
end

RSpec.describe "GraphExecutor per-step memory sampling" do
  def quiet
    original = $stdout
    $stdout = StringIO.new
    yield
  ensure
    $stdout = original
  end

  it "records a fresh RSS/peak sample for every step" do
    Dir.mktmpdir("mxg-step-metrics") do |dir|
      input = File.join(dir, "input.yml")
      File.write(input, <<~YAML)
        schema_version: "1"
        id: metrics
        data_sources: []
      YAML
      resolver = NextGraph::GraphResolver.new([input])
      source_root = File.expand_path(resolver.source_root || dir, dir)
      workspace = NextGraph::GraphWorkspace.new(
        sample: dir, source_root: source_root, out_root: dir,
      )
      processor = MetricsSpecProcessor.new(name: "metrics-spec")
      method = NextGraph::ProcessorMethod.new(
        processor: processor, name: "emit",
        output: NextGraph::ProcessorOutput.new(
          name: "out", kinds: ["file:yaml"],
        ),
      )
      nodes = %w[out-a out-b].each_with_index.map do |target_id, index|
        process = NextGraph::GraphProcess.new(
          id: "alloc-#{index}", processor: processor, method: method,
          input: NextGraph::GraphRecord.new, args: NextGraph::GraphRecord.new,
          output: target_id,
        )
        target = NextGraph::GraphTarget.new(target_id, "file:yaml")
        target.add_producer(process)
        NextGraph::GraphDagNode.new(target, process, [])
      end
      dag = NextGraph::GraphDag.new(nodes)
      executor = NextGraph::GraphExecutor.new(resolver, workspace)
      quiet { executor.run(dag) }

      expect(executor.steps.size).to eq(2)
      values = executor.steps.map(&:memory_kb)
      expect(values).to all(be_a(Integer).and(be_positive))
      expect(values.last).to be > values.first
    end
  ensure
    MetricsSpecAllocateAction.held = nil
  end
end
