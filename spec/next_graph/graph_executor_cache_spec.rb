# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

# A real action/processor pair whose produced model content is an arbitrary
# object (not representable in the cache), to exercise the uncacheable path.
class CacheSpecUncacheableAction < NextGraph::GraphProcessAction
  method_name "emit"

  def call
    NextGraph::GraphModel.new(id: result_id, kind: result_kind, content: Object.new)
  end
end

class CacheSpecProcessor < NextGraph::Processor
  processor_name "cache-spec"
  actions CacheSpecUncacheableAction
end

RSpec.describe "NextGraph incremental build cache" do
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

  def report(dir)
    JSON.parse(File.read(File.join(dir, "build", "report.json")))
  end

  def steps_by_target(document)
    document["steps"].each_with_object({}) { |step, map| map[step["target"]] = step }
  end

  def build(input, **options)
    build = NextGraph::Build.new([input], **options)
    quiet { build.run }
    build
  end

  def write_two_branch_config(dir, lockfile: nil)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: demo
      data_sources:
        - {id: data-a, file: a.yaml, kind: file:yaml}
        - {id: data-b, file: b.yaml, kind: file:yaml}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: demo-processes
      models:
        - {id: out-a, kind: file:metanorma+adoc}
        - {id: out-b, kind: file:metanorma+adoc}
      processes:
        - id: render-a
          processor: datastruct
          method: data2text
          input:
            data: data-a
          output: out-a
        - id: render-b
          processor: datastruct
          method: data2text
          input:
            data: data-b
          output: out-b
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
        - id: out-b
          processor: files
          method: write
          input:
            model: out-b
          args:
            destination: out-b
    YAML
    write(dir, "a.yaml", "title: A\nvalue: 1\n")
    write(dir, "b.yaml", "title: B\nvalue: 2\n")
    input
  end

  it "records built/cached/uncacheable counts, invalidates only dependents and reproduces clean artifacts" do
    Dir.mktmpdir("mxg-exec-cache") do |dir|
      input = write_two_branch_config(dir)

      build(input)
      cold = report(dir)
      expect(cold["cache"]).to include(
        "enabled" => true, "hits" => 0, "misses" => 2, "built" => 2,
        "uncacheable" => 0, "invalid" => 0
      )
      expect(cold["summary"]).to include(
        "built" => 2, "cached" => 0, "uncacheable" => 0
      )
      cold_steps = steps_by_target(cold)
      expect(cold_steps["out-a"]).to include(
        "status" => "built", "cache_status" => "miss"
      )
      expect(cold_steps["data-a"]).to include(
        "status" => "source", "cache_status" => "source"
      )

      build(input)
      warm = report(dir)
      expect(warm["cache"]).to include(
        "hits" => 2, "misses" => 0, "built" => 0, "uncacheable" => 0,
        "invalid" => 0
      )
      expect(warm["summary"]).to include("built" => 0, "cached" => 2)
      warm_steps = steps_by_target(warm)
      expect(warm_steps["out-a"]).to include(
        "status" => "cached", "cache_status" => "hit"
      )
      expect(warm["artifacts"].map { |item| item["checksum"] })
        .to eq(cold["artifacts"].map { |item| item["checksum"] })

      # a clean build (no cache) produces byte-identical artifacts
      clean_root = File.join(dir, "clean")
      clean = build(input, cache: false, out_root: clean_root)
      expect(clean.executor.cache_stats).to include(
        "enabled" => false, "built" => 2, "misses" => 0
      )
      expect(File.binread(File.join(clean_root, "out-a", "a.adoc")))
        .to eq(File.binread(File.join(dir, "out-a", "a.adoc")))
      expect(File.binread(File.join(clean_root, "out-b", "b.adoc")))
        .to eq(File.binread(File.join(dir, "out-b", "b.adoc")))

      File.write(File.join(dir, "a.yaml"), "title: A changed\nvalue: 3\n")
      build(input)
      changed = report(dir)
      expect(changed["cache"]).to include(
        "hits" => 1, "misses" => 1, "built" => 1, "uncacheable" => 0
      )
      changed_steps = steps_by_target(changed)
      expect(changed_steps["out-a"]).to include(
        "status" => "built", "cache_status" => "miss"
      )
      expect(changed_steps["out-b"]).to include(
        "status" => "cached", "cache_status" => "hit"
      )

      # a corrupt cache entry is ignored (never deleted) and rebuilt
      key = changed_steps["out-b"]["cache_key"]
      entry = File.join(dir, "build", "cache", "#{key}.json")
      File.write(entry, "{ corrupt")
      build(input)
      healed = report(dir)
      expect(healed["cache"]).to include(
        "hits" => 1, "misses" => 1, "built" => 1, "invalid" => 1,
        "uncacheable" => 0
      )
      expect(steps_by_target(healed)["out-b"]).to include(
        "status" => "built", "cache_status" => "miss"
      )
      expect(JSON.parse(File.read(entry))["key"]).to eq(key)

      build(input)
      expect(report(dir)["cache"]).to include(
        "hits" => 2, "misses" => 0, "invalid" => 0
      )
    end
  end

  it "invalidates a target when its source's declared aliases or attributes change" do
    Dir.mktmpdir("mxg-exec-attrs") do |dir|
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

      build(input)
      build(input)
      expect(report(dir)["cache"]).to include("hits" => 1, "misses" => 0)

      File.write(input, <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {id: data-a, file: a.yaml, kind: file:yaml, aliases: [alias-a]}
      YAML
      build(input)
      expect(report(dir)["cache"]).to include("hits" => 0, "misses" => 1)

      File.write(input, <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {id: data-a, file: a.yaml, kind: file:yaml, aliases: [alias-a], attributes: {tag: x}}
      YAML
      build(input)
      expect(report(dir)["cache"]).to include("hits" => 0, "misses" => 1)
    end
  end

  it "hashes the AsciiDoc include tree so an included file change invalidates parsing" do
    Dir.mktmpdir("mxg-exec-include") do |dir|
      input = write(dir, "input.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {id: document, file: doc.adoc, kind: file:metanorma+adoc}
      YAML
      write(dir, "processes.yml", <<~YAML)
        schema_version: "1"
        id: demo-processes
        models:
          - {id: document-parsed, kind: ceradoc:document@1}
        processes:
          - id: parse-document
            processor: ceradoc
            method: parse
            input:
              source: document
            output: document-parsed
      YAML
      write(dir, "output.yml", <<~YAML)
        schema_version: "1"
        id: demo-output
        outputs: []
      YAML
      write(dir, "doc.adoc", "= Doc\n\ninclude::sections/01.adoc[]\n")
      included = write(dir, "sections/01.adoc", "== Section\n\nFirst text.\n")

      build(input, targets: ["document-parsed"])
      expect(report(dir)["cache"]).to include("hits" => 0, "misses" => 1)
      build(input, targets: ["document-parsed"])
      expect(report(dir)["cache"]).to include("hits" => 1, "misses" => 0)

      File.write(included, "== Section\n\nChanged text.\n")
      parsed = build(input, targets: ["document-parsed"])
      expect(report(dir)["cache"]).to include(
        "hits" => 0, "misses" => 1, "built" => 1
      )
      content = parsed.executor.store["document-parsed"].content
      expect(content).to be_a(Ceradoc::CoreModel::DocumentElement)
      expect(content.to_yaml).to include("Changed text.")
    end
  end

  it "caches document-set and collection-graph content so a warm build reuses them" do
    Dir.mktmpdir("mxg-exec-graph") do |dir|
      input = write(dir, "input.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {id: doc, file: doc.adoc, kind: file:metanorma+adoc}
          - {id: configuration, file: collection.yaml, kind: file:yaml}
      YAML
      write(dir, "processes.yml", <<~YAML)
        schema_version: "1"
        id: demo-processes
        models:
          - {id: parsed, kind: metanorma:document-set@1}
          - {id: graph, kind: metanorma:collection-graph@1}
        processes:
          - id: parse-documents
            processor: ceradoc
            method: parse-documents
            input:
              sources: [doc]
            output: parsed
          - id: build-graph
            processor: metanorma
            method: collection-graph
            input:
              documents: parsed
              configuration: configuration
            output: graph
      YAML
      write(dir, "output.yml", <<~YAML)
        schema_version: "1"
        id: demo-output
        outputs: []
      YAML
      write(dir, "collection.yaml", <<~YAML)
        schema_version: "1"
        collection: demo
        edition: current
        outputs: []
      YAML
      write(dir, "doc.adoc", "= Test Doc\n:docnumber: 123\n:docidentifier: TEST-1\n\n== Section 1\n\nHello.\n")

      clean = build(input, targets: ["graph"], cache: false)
      fresh_graph = clean.executor.store["graph"].content

      build(input, targets: ["graph"])
      cold = report(dir)
      expect(cold["cache"]).to include(
        "hits" => 0, "misses" => 2, "built" => 2, "uncacheable" => 0
      )

      warm = build(input, targets: ["graph"], retain: :all)
      warm_report = report(dir)
      expect(warm_report["cache"]).to include(
        "hits" => 2, "misses" => 0, "built" => 0, "uncacheable" => 0
      )
      expect(steps_by_target(warm_report)["parsed"]).to include(
        "status" => "cached", "cache_status" => "hit"
      )
      expect(steps_by_target(warm_report)["graph"]).to include(
        "status" => "cached", "cache_status" => "hit"
      )

      cached_doc_set = warm.executor.store["parsed"]
      expect(cached_doc_set.children.first.content)
        .to be_a(Ceradoc::CoreModel::DocumentElement)
      cached_graph = warm.executor.store["graph"].content
      expect(cached_graph).to be_a(Metanorma::Document::Collection::Graph)
      expect(cached_graph.nodes.map(&:id)).to eq(fresh_graph.nodes.map(&:id))
      expect(cached_graph.nodes.map(&:title)).to eq(fresh_graph.nodes.map(&:title))
      expect(cached_graph.relations.size).to eq(fresh_graph.relations.size)
      fresh_hash = fresh_graph.to_hash
      cached_hash = cached_graph.to_hash
      fresh_hash.delete("schema_version")
      cached_hash.delete("schema_version")
      expect(cached_hash).to eq(fresh_hash)
    end
  end

  it "records uncacheable targets in the executor stats and the build report" do
    Dir.mktmpdir("mxg-exec-uncacheable") do |dir|
      input = write(dir, "input.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources: []
      YAML
      resolver = NextGraph::GraphResolver.new([input])
      source_root = File.expand_path(resolver.source_root || dir, dir)
      workspace = NextGraph::GraphWorkspace.new(sample: dir, source_root: source_root,
                                                out_root: dir)
      processor = CacheSpecProcessor.new(name: "cache-spec")
      method = NextGraph::ProcessorMethod.new(
        processor: processor, name: "emit",
        output: NextGraph::ProcessorOutput.new(name: "out", kinds: ["file:yaml"]),
      )
      process = NextGraph::GraphProcess.new(
        id: "emit", processor: processor, method: method,
        input: NextGraph::GraphRecord.new, args: NextGraph::GraphRecord.new,
        output: "out",
      )
      target = NextGraph::GraphTarget.new("out", "file:yaml")
      target.add_producer(process)
      dag = NextGraph::GraphDag.new([
        NextGraph::GraphDagNode.new(target, process, []),
      ])

      cache = NextGraph::GraphCache.new(File.join(dir, "cache"))
      executor = NextGraph::GraphExecutor.new(resolver, workspace, cache: cache)
      quiet { executor.run(dag) }

      expect(executor.steps.first.status).to eq("built")
      expect(executor.steps.first.cache_status).to eq("uncacheable")
      expect(executor.cache_stats).to include(
        "enabled" => true, "hits" => 0, "misses" => 1, "built" => 1,
        "uncacheable" => 1
      )

      report = NextGraph::GraphBuildReport.new(
        config_paths: [input], steps: executor.steps, artifacts: [],
        cache: executor.cache_stats, duration_ms: 5.0, memory_kb: 1024,
      ).report
      expect(report["summary"]).to include(
        "built" => 1, "cached" => 0, "uncacheable" => 1
      )
      expect(report["cache"]["uncacheable"]).to eq(1)
      expect(report["steps"].first["cache_status"]).to eq("uncacheable")
    end
  end
end
