# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "stringio"
require "tmpdir"

# Phase 1 of the memory/streaming architecture: GraphExecutor last-consumer
# eviction (retain: :live). A model is removed from the GraphStore when its
# last DAG/artifact consumer has consumed it; requested/leaf targets with no
# consumers and output-referenced targets (until write_artifacts) stay
# readable; the default retain: :all behavior is unchanged.
RSpec.describe "GraphExecutor last-consumer eviction" do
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

  def write_config(dir, outputs: true, fail_second: false)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: retention
      data_sources:
        - {id: shared, file: shared.yaml, kind: file:yaml}
    YAML
    template = fail_second ? "missing-template.liquid" : ""
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: retention-processes
      models:
        - {id: out-a, kind: file:metanorma+adoc}
        - {id: out-b, kind: file:metanorma+adoc}
      processes:
        - id: render-a
          processor: datastruct
          method: data2text
          input:
            data: shared
          output: out-a
        - id: render-b
          processor: datastruct
          method: data2text
          input:
            data: shared
          output: out-b
          args:
            template: "#{template}"
    YAML
    if outputs
      write(dir, "output.yml", <<~YAML)
        schema_version: "1"
        id: retention-output
        outputs:
          - id: out-a
            processor: files
            method: write
            input:
              model: out-a
            args:
              destination: out-a
          - id: out-b
            processor: files
            method: write
            input:
              model: out-b
            args:
              destination: out-b
      YAML
    end
    write(dir, "shared.yaml", "title: Shared\nvalue: 1\n")
    input
  end

  def executor_for(input, retain: :live, cache: nil)
    dir = File.dirname(input)
    resolver = NextGraph::GraphResolver.new([input])
    workspace = NextGraph::GraphWorkspace.new(
      sample: dir, source_root: dir, out_root: dir,
    )
    NextGraph::GraphExecutor.new(resolver, workspace, retain: retain,
                                                          cache: cache)
  end

  it "releases a node's model after its last consumer and preserves requested leaves" do
    Dir.mktmpdir("mxg-retention") do |dir|
      input = write_config(dir, outputs: false)
      executor = executor_for(input)
      dag = executor.resolver.dag(["out-a"])
      quiet { executor.run(dag) }

      expect(executor.retain).to eq(:live)
      expect(executor.store.key?("shared")).to be(false)
      expect(executor.store.key?("out-a")).to be(true)
      expect(executor.store.ids).to eq(["out-a"])
      expect(executor.remaining_consumers).to eq({})
      expect(executor.store["out-a"]).to be_a(NextGraph::GraphModel)
    end
  end

  it "keeps a shared input until both consumers have consumed it" do
    Dir.mktmpdir("mxg-retention-shared") do |dir|
      input = write_config(dir, fail_second: true)
      executor = executor_for(input)
      dag = executor.resolver.dag(nil)

      expect do
        quiet { executor.run(dag) }
      end.to raise_error(NextGraph::GraphActionError, /template not found/)

      # render-a consumed shared (2 -> 1); render-b failed before consuming,
      # so shared survives and is still readable
      expect(executor.store.key?("shared")).to be(true)
      expect(executor.remaining_consumers["shared"]).to eq(1)
      expect(executor.store.key?("out-a")).to be(true)
      expect(executor.store.key?("out-b")).to be(false)
    end
  end

  it "evicts a shared input after both consumers and keeps output-referenced targets until write_artifacts" do
    Dir.mktmpdir("mxg-retention-outputs") do |dir|
      input = write_config(dir)
      executor = executor_for(input)
      quiet { executor.run(executor.resolver.dag(nil)) }

      expect(executor.store.key?("shared")).to be(false)
      expect(executor.store.ids.sort).to eq(%w[out-a out-b])
      expect(executor.remaining_consumers).to eq("out-a" => 1, "out-b" => 1)

      artifacts = quiet { executor.write_artifacts }
      expect(artifacts.map(&:id)).to eq(%w[out-a out-b])
      expect(executor.store.empty?).to be(true)
      expect(executor.remaining_consumers).to eq({})
    end
  end

  it "releases inputs on cache hits too" do
    Dir.mktmpdir("mxg-retention-cache") do |dir|
      input = write_config(dir)
      cache_dir = File.join(dir, "cache")
      first = executor_for(input, cache: NextGraph::GraphCache.new(cache_dir))
      quiet { first.run(first.resolver.dag(nil)) }
      expect(first.store.ids.sort).to eq(%w[out-a out-b])

      second = executor_for(input, cache: NextGraph::GraphCache.new(cache_dir))
      quiet { second.run(second.resolver.dag(nil)) }
      expect(second.cache_hits).to eq(2)
      expect(second.store.key?("shared")).to be(false)
      expect(second.store.ids.sort).to eq(%w[out-a out-b])
      quiet { second.write_artifacts }
      expect(second.store.empty?).to be(true)
    end
  end

  it "keeps the default retain: :all behavior and validates the policy" do
    Dir.mktmpdir("mxg-retention-all") do |dir|
      input = write_config(dir, outputs: false)
      executor = executor_for(input, retain: :all)
      quiet { executor.run(executor.resolver.dag(["out-a"])) }
      expect(executor.retain).to eq(:all)
      expect(executor.store.ids.sort).to eq(%w[out-a shared])

      expect do
        executor_for(input, retain: :unknown)
      end.to raise_error(ArgumentError, /unknown retain policy/)
    end
  end

  it "supports delete/remove on GraphStore while staying Enumerable" do
    store = NextGraph::GraphStore.new
    first = NextGraph::GraphModel.new(id: "first", kind: "file:yaml")
    second = NextGraph::GraphModel.new(id: "second", kind: "file:yaml")
    store << first << second

    expect(store["first"]).to eq(first)
    expect(store.delete("first")).to eq(first)
    expect(store["first"]).to be_nil
    expect(store.key?("first")).to be(false)
    expect(store.ids).to eq(["second"])
    expect(store.map(&:id)).to eq(["second"])
    expect(store.size).to eq(1)
    expect(store.fetch("second")).to eq(second)
    expect(store.delete("missing")).to be_nil

    expect(store.remove("second")).to eq(second)
    expect(store.empty?).to be(true)
  end
end
