# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

# Build-level wiring of last-consumer eviction (retain: :live default):
# a real Build run releases intermediate models while producing the same
# artifacts, lineage, link resolution and report as retain: :all.
RSpec.describe "Build last-consumer eviction" do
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

  def write_config(dir)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: retention-build
      data_sources:
        - {id: source-data, file: source.yaml, kind: file:yaml}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: retention-build-processes
      models:
        - {id: middle, kind: file:metanorma+adoc}
        - {id: leaf, kind: ceradoc:document@1}
      processes:
        - id: render-middle
          processor: datastruct
          method: data2text
          input:
            data: source-data
          output: middle
        - id: parse-leaf
          processor: ceradoc
          method: parse
          input:
            source: middle
          output: leaf
    YAML
    write(dir, "output.yml", <<~YAML)
      schema_version: "1"
      id: retention-build-output
      outputs:
        - id: middle-out
          processor: files
          method: write
          input:
            model: middle
          args:
            destination: out-middle
    YAML
    write(dir, "source.yaml", "title: Source\nvalue: 1\n")
    input
  end

  def run_build(input, **options)
    build = NextGraph::Build.new([input], cache: false, **options)
    quiet { build.run }
    build
  end

  def capture(build, dir)
    {
      artifacts: build.artifacts.map do |artifact|
        {
          "id" => artifact.id, "kind" => artifact.kind,
          "destination" => artifact.destination,
          "files" => artifact.file_records, "checksum" => artifact.checksum,
        }
      end,
      lineage: build.lineage_records,
      diagnostics: build.diagnostics.map { |item| [item.code, item.severity, item.message] },
      steps: build.executor.steps.map do |step|
        [step.target, step.kind, step.status, step.cache_status, step.cache_key]
      end,
      report: begin
        report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
        {
          "status" => report["status"],
          "summary" => report["summary"].except("diagnostics"),
          "artifacts" => report["artifacts"].map do |artifact|
            artifact.except("duration_ms")
          end,
          "steps" => report["steps"].map do |step|
            step.slice("target", "kind", "status", "cache_status", "cache_key")
          end,
        }
      end,
      artifacts_on_disk: Dir.glob(File.join(dir, "out-middle", "**", "*"))
                             .select { |path| File.file?(path) }
                             .map { |path| [path.delete_prefix("#{dir}/"), File.binread(path)] }
                             .sort,
    }
  end

  it "releases intermediate models while producing identical artifacts, lineage and link resolution" do
    Dir.mktmpdir("mxg-build-retention") do |dir|
      input = write_config(dir)
      targets = ["middle-out", "leaf"]
      live = run_build(input, targets: targets)
      live_files = live.artifacts.map { |artifact| artifact.file_records }
      live_capture = capture(live, dir)

      expect(live.retain).to eq(:live)
      expect(live.executor.retain).to eq(:live)
      # leaf is a requested leaf target (kept); source-data and middle are
      # evicted after their last consumer / the artifact output
      expect(live.executor.store.ids).to eq(["leaf"])
      expect(live.history.ids.sort).to eq(%w[leaf middle source-data])
      expect(live.history["middle"].kind).to eq("file:metanorma+adoc")
      expect(live.history["middle"].sha256).to match(/\A[0-9a-f]{64}\z/)
      # the link phase saw every model even though the store evicted them
      expect(live.model_graph.nodes.map(&:id).sort)
        .to eq(%w[leaf middle source-data])
      expect(live.resolution.unresolved).to eq([])
      expect(live_capture[:lineage]["middle-out"]["inputs"].map { |item| item["target"] })
        .to eq(["middle"])
      expect(live_capture[:lineage]["middle-out"]["inputs"].first["sha256"])
        .to eq(live.history["middle"].sha256)

      FileUtils.rm_rf(File.join(dir, "build"))
      FileUtils.rm_rf(File.join(dir, "out-middle"))
      all = run_build(input, targets: targets, retain: :all)
      all_capture = capture(all, dir)

      expect(all.retain).to eq(:all)
      expect(all.executor.store.ids.sort).to eq(%w[leaf middle source-data])
      expect(all_capture.except(:lineage)).to eq(live_capture.except(:lineage))
      expect(all_capture[:lineage]).to eq(live_capture[:lineage])
      expect(all.artifacts.map { |artifact| artifact.file_records }).to eq(live_files)
      expect(all.artifacts.map(&:checksum)).to eq(live.artifacts.map(&:checksum))
    end
  end

  it "keeps collection graph models retained for projections and lineage under live retention" do
    fixture = File.expand_path("fixtures/projection-pilot", __dir__)
    Dir.mktmpdir("mxg-build-retention-projection") do |dir|
      FileUtils.cp_r(Dir.glob(File.join(fixture, "*")), dir)
      input = File.join(dir, "build.yml")
      live = run_build(input, targets: ["collection-graph"])
      expect(live.retain).to eq(:live)
      expect(live.projection_results.size).to eq(1)
      expect(live.projection_results.first.output_model.emissions.map(&:kind))
        .to eq(%w[site-spa site-static pdf])
      expect(live.executor.store.key?("collection-graph")).to be(true)
    end
  end

  it "validates the retain policy" do
    Dir.mktmpdir("mxg-build-retention-policy") do |dir|
      input = write_config(dir)
      expect do
        NextGraph::Build.new([input], retain: :unknown)
      end.to raise_error(ArgumentError, /unknown retain policy/)
    end
  end
end
