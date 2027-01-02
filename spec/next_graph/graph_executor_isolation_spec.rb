# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

# Test actions for process-isolated targets: the upper action is a plain
# cacheable producer; the collect action declares process_isolated and
# records the process that ran it together with its input's content (the
# "fail" tag raises inside the isolated child).
class IsolationSpecUpperAction < NextGraph::GraphProcessAction
  method_name "upper"

  def call
    content = File.read(inputs.fetch("source").path)
    NextGraph::GraphModel.new(id: result_id, kind: result_kind,
                              content: "input:#{content}")
  end
end

class IsolationSpecCollectAction < NextGraph::GraphProcessAction
  process_isolated true
  method_name "collect"

  def call
    tag = process.args["tag"].to_s
    raise NextGraph::GraphActionError, "isolated action failed" if tag == "fail"

    source = inputs.fetch("input")
    $stdout.puts "isolated collect in pid #{Process.pid}"
    NextGraph::GraphModel.new(id: result_id, kind: result_kind,
                              content: "collected:#{source.content}:" \
                                       "pid=#{Process.pid}:tag=#{tag}")
  end
end

class IsolationSpecProcessor < NextGraph::Processor
  processor_name "isolation-spec"
  actions IsolationSpecUpperAction, IsolationSpecCollectAction
end

RSpec.describe "GraphExecutor process-isolated targets" do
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
    $stdout.string
  ensure
    $stdout = original
  end

  # data (source) -> mid (upper) -> out (process-isolated collect)
  def build_dag(dir, tag: "one")
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: isolation
      data_sources: []
    YAML
    write(dir, "data.yml", "A\n")
    resolver = NextGraph::GraphResolver.new([input])
    workspace = NextGraph::GraphWorkspace.new(sample: dir, source_root: dir,
                                              out_root: dir)
    processor = IsolationSpecProcessor.new(name: "isolation-spec")
    upper = NextGraph::ProcessorMethod.new(
      processor: processor, name: "upper",
      output: NextGraph::ProcessorOutput.new(name: "mid", kinds: ["file:metanorma+adoc"]),
    )
    collect = NextGraph::ProcessorMethod.new(
      processor: processor, name: "collect",
      output: NextGraph::ProcessorOutput.new(name: "out", kinds: ["file:metanorma+adoc"]),
    )
    data = NextGraph::GraphTarget.new("data", "file:yaml")
    data.input = NextGraph::GraphInput.new(id: "data", kind: "file:yaml",
                                           file: "data.yml")
    nodes = [NextGraph::GraphDagNode.new(data, nil, [])]

    mid_process = NextGraph::GraphProcess.new(
      id: "build-mid", processor: processor, method: upper,
      input: NextGraph::GraphRecord.new([["source", "data"]]),
      args: NextGraph::GraphRecord.new, output: "mid",
    )
    mid_target = NextGraph::GraphTarget.new("mid", "file:metanorma+adoc")
    mid_target.add_producer(mid_process)
    nodes << NextGraph::GraphDagNode.new(mid_target, mid_process, ["data"])

    out_process = NextGraph::GraphProcess.new(
      id: "collect-input", processor: processor, method: collect,
      input: NextGraph::GraphRecord.new([["input", "mid"]]),
      args: NextGraph::GraphRecord.new([["tag", tag]]), output: "out",
    )
    out_target = NextGraph::GraphTarget.new("out", "file:metanorma+adoc")
    out_target.add_producer(out_process)
    nodes << NextGraph::GraphDagNode.new(out_target, out_process, ["mid"])

    [resolver, workspace, NextGraph::GraphDag.new(nodes)]
  end

  def run_executor(resolver:, workspace:, dag:, cache:)
    executor = NextGraph::GraphExecutor.new(resolver, workspace, cache: cache,
                                            retain: :live)
    output = quiet { executor.run(dag) }
    [executor, output]
  end

  it "builds an isolated target in a forked child and reloads it from the cache" do
    Dir.mktmpdir("mxg-isolation") do |dir|
      resolver, workspace, dag = build_dag(dir)
      cache = NextGraph::GraphCache.new(File.join(dir, "cache"))
      executor, output = run_executor(resolver: resolver, workspace: workspace,
                                      dag: dag, cache: cache)

      content = executor.store["out"].content
      expect(content).to match(/\Acollected:input:A\n:pid=(\d+):tag=one\z/)
      expect(Regexp.last_match(1).to_i).not_to eq(Process.pid)
      expect(output).to include("isolated collect in pid")
      expect(executor.steps.find { |step| step.target == "out" }).to have_attributes(
        status: "built", cache_status: "miss",
      )
      expect(executor.steps.find { |step| step.target == "out" }.memory_kb)
        .to be_a(Integer)
      expect(executor.cache_stats).to include("misses" => 2, "built" => 2)
      entries = Dir[File.join(dir, "cache", "*.json")].map do |path|
        JSON.parse(File.read(path))
      end
      out_entry = entries.find { |entry| entry["target"] == "out" }
      expect(out_entry).not_to be_nil
      # the parent adopted the index entry the child flushed
      expect(cache.read_meta(out_entry["key"])).to include("target" => "out")
    end
  end

  it "skips decoding a cached input of an uncached isolated target" do
    Dir.mktmpdir("mxg-isolation-skip") do |dir|
      resolver, workspace, dag = build_dag(dir)
      cache = NextGraph::GraphCache.new(File.join(dir, "cache"))
      first, = run_executor(resolver: resolver, workspace: workspace,
                            dag: dag, cache: cache)
      expect(first.store["out"].content).to include("tag=one")

      # a changed isolated step arg invalidates only the isolated target:
      # its cached input is read back by the child, not by this process
      resolver2, workspace2, dag2 = build_dag(dir, tag: "two")
      second, = run_executor(resolver: resolver2, workspace: workspace2,
                             dag: dag2, cache: cache)
      expect(second.store["out"].content).to end_with("tag=two")
      expect(second.skipped_targets).to include("mid")
      expect(second.store.key?("mid")).to be(false)
      expect(second.steps.find { |step| step.target == "mid" })
        .to have_attributes(status: "cached", cache_status: "hit")
      expect(second.steps.find { |step| step.target == "out" })
        .to have_attributes(status: "built", cache_status: "miss")
    end
  end

  it "runs the action in-process when no cache is available" do
    Dir.mktmpdir("mxg-isolation-nocache") do |dir|
      resolver, workspace, dag = build_dag(dir)
      executor, = run_executor(resolver: resolver, workspace: workspace,
                               dag: dag, cache: nil)

      expect(executor.store["out"].content)
        .to match(/pid=#{Process.pid}:tag=one\z/)
    end
  end

  it "propagates the failure the isolated child raised" do
    Dir.mktmpdir("mxg-isolation-fail") do |dir|
      resolver, workspace, dag = build_dag(dir, tag: "fail")
      cache = NextGraph::GraphCache.new(File.join(dir, "cache"))
      executor = NextGraph::GraphExecutor.new(resolver, workspace, cache: cache,
                                              retain: :live)
      expect { quiet { executor.run(dag) } }
        .to raise_error(NextGraph::GraphActionError, /isolated action failed/)
      expect(executor.steps.find { |step| step.target == "out" })
        .to have_attributes(status: "failed")
    end
  end
end
