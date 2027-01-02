# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "stringio"
require "tmpdir"

# Test actions for the GraphExecutor parallel scheduler: echo reads the
# source file in a worker Ractor; fallback raises a Ractor error in a
# worker and succeeds on the caller Ractor.
class ParallelSpecEchoAction < NextGraph::GraphProcessAction
  ractor_parallel true
  method_name "echo"

  def call
    source = inputs.fetch("source")
    NextGraph::GraphModel.new(id: result_id, kind: result_kind,
                   content: "built:#{File.read(source.path)}")
  end
end

class ParallelSpecFallbackAction < NextGraph::GraphProcessAction
  ractor_parallel true
  method_name "echo"

  def call
    unless Ractor.current.equal?(Ractor.main)
      raise Ractor::IsolationError, "simulated worker isolation failure"
    end

    source = inputs.fetch("source")
    NextGraph::GraphModel.new(id: result_id, kind: result_kind,
                   content: "main:#{File.read(source.path)}")
  end
end

class ParallelSpecProcessor < NextGraph::Processor
  processor_name "parallel-spec"
  actions ParallelSpecEchoAction
end

class ParallelSpecFallbackProcessor < NextGraph::Processor
  processor_name "parallel-fallback-spec"
  actions ParallelSpecFallbackAction
end

RSpec.describe "NextGraph GraphExecutor parallel DAG scheduling" do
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

  def build_dag(dir, processor)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: demo
      data_sources: []
    YAML
    write(dir, "a.yml", "A\n")
    write(dir, "b.yml", "B\n")
    resolver = NextGraph::GraphResolver.new([input])
    source_root = File.expand_path(resolver.source_root || dir, dir)
    workspace = NextGraph::GraphWorkspace.new(sample: dir, source_root: source_root,
                                              out_root: dir)
    method = NextGraph::ProcessorMethod.new(
      processor: processor, name: "echo",
      output: NextGraph::ProcessorOutput.new(name: "out", kinds: ["file:yaml"]),
    )
    nodes = %w[a b].map do |name|
      target = NextGraph::GraphTarget.new(name, "file:yaml")
      target.input = NextGraph::GraphInput.new(
        id: name, kind: "file:yaml", file: "#{name}.yml",
      )
      NextGraph::GraphDagNode.new(target, nil, [])
    end
    %w[a b].each do |name|
      process = NextGraph::GraphProcess.new(
        id: "emit-#{name}", processor: processor, method: method,
        input: NextGraph::GraphRecord.new([["source", name]]),
        args: NextGraph::GraphRecord.new, output: "out-#{name}",
      )
      target = NextGraph::GraphTarget.new("out-#{name}", "file:yaml")
      target.add_producer(process)
      nodes << NextGraph::GraphDagNode.new(target, process, [name])
    end
    dag = NextGraph::GraphDag.new(nodes)
    [resolver, workspace, dag]
  end

  def with_env(values)
    previous = values.keys.to_h { |key| [key, ENV[key]] }
    values.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  def run_executor(dir, dag, processor, cache: nil, env: {})
    resolver, workspace, = build_dag(dir, processor)
    executor = NextGraph::GraphExecutor.new(resolver, workspace, cache: cache)
    with_env(env) { quiet { executor.run(dag) } }
    executor
  end

  it "runs independent ready nodes in the Ractor pool with DAG-order results" do
    skip "Ractors are unavailable on this runtime" unless NextGraph::RactorPool.available?

    Dir.mktmpdir("mxg-parallel-dag") do |dir|
      _, _, dag = build_dag(dir, ParallelSpecProcessor.new(name: "parallel-spec"))
      executor = run_executor(
        dir, dag, ParallelSpecProcessor.new(name: "parallel-spec"),
        cache: NextGraph::GraphCache.new(File.join(dir, "cache")),
        env: { "MXG_RACTOR_WORKERS" => "2",
               "MXG_RACTOR_DAG" => "1",
               "MXG_RACTOR_GRAPH_WORKER_MB" => "256" },
      )

      expect(executor.steps.map(&:target))
        .to eq(%w[a b out-a out-b])
      expect(executor.store["out-a"].content).to eq("built:A\n")
      expect(executor.store["out-b"].content).to eq("built:B\n")
      expect(executor.ractor_stats).to include(
        "mode" => "parallel", "items" => 2,
      )
    end
  end

  it "keeps the DAG walk sequential unless MXG_RACTOR_DAG is enabled" do
    Dir.mktmpdir("mxg-parallel-dag-sequential") do |dir|
      _, _, dag = build_dag(dir, ParallelSpecProcessor.new(name: "parallel-spec"))
      executor = run_executor(
        dir, dag, ParallelSpecProcessor.new(name: "parallel-spec"),
        env: { "MXG_RACTOR_WORKERS" => "2", "MXG_RACTOR_DAG" => nil },
      )

      expect(executor.steps.map(&:target)).to eq(%w[a b out-a out-b])
      expect(executor.store["out-a"].content).to eq("built:A\n")
      expect(executor.ractor_stats).to be_nil
    end
  end

  it "falls back to the caller Ractor when a worker raises a Ractor error" do
    skip "Ractors are unavailable on this runtime" unless NextGraph::RactorPool.available?

    Dir.mktmpdir("mxg-parallel-dag-fallback") do |dir|
      _, _, dag = build_dag(dir, ParallelSpecFallbackProcessor.new(name: "parallel-fallback-spec"))
      executor = run_executor(
        dir, dag, ParallelSpecFallbackProcessor.new(name: "parallel-fallback-spec"),
        env: { "MXG_RACTOR_WORKERS" => "2",
               "MXG_RACTOR_DAG" => "1",
               "MXG_RACTOR_GRAPH_WORKER_MB" => "256" },
      )

      expect(executor.steps.map(&:target))
        .to eq(%w[a b out-a out-b])
      expect(executor.store["out-a"].content).to eq("main:A\n")
      expect(executor.store["out-b"].content).to eq("main:B\n")
      expect(executor.ractor_stats["mode"]).to eq("fallback")
      expect(executor.ractor_stats["fallback_reason"])
        .to include("Ractor::IsolationError")
    end
  end

  it "serves a warm cache from the parallel scheduler without rebuilding" do
    skip "Ractors are unavailable on this runtime" unless NextGraph::RactorPool.available?

    Dir.mktmpdir("mxg-parallel-dag-cache") do |dir|
      _, _, dag = build_dag(dir, ParallelSpecProcessor.new(name: "parallel-spec"))
      cache = NextGraph::GraphCache.new(File.join(dir, "cache"))
      first = run_executor(
        dir, dag, ParallelSpecProcessor.new(name: "parallel-spec"), cache: cache,
        env: { "MXG_RACTOR_WORKERS" => "2", "MXG_RACTOR_DAG" => "1" },
      )
      expect(first.steps.map(&:status)).to include("built")

      second = run_executor(
        dir, dag, ParallelSpecProcessor.new(name: "parallel-spec"), cache: cache,
        env: { "MXG_RACTOR_WORKERS" => "2", "MXG_RACTOR_DAG" => "1" },
      )
      expect(second.steps.map(&:cache_status)).to eq(%w[source source hit hit])
      expect(second.store["out-a"].content).to eq("built:A\n")
      expect(second.store["out-b"].content).to eq("built:B\n")
      expect(second.cache_stats).to include("hits" => 2, "misses" => 0)
      expect(second.ractor_stats).to be_nil
    end
  end
end
