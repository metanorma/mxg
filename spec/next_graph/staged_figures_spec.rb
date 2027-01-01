# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "metanorma/plugin/lutaml/ractor_store"
require "metanorma/plugin/lutaml/express_remark_figures"
require "expressir"

# A spec processor implementing the staged-figures lifecycle of the real
# preprocess/compile steps: the stage action stages a figure through the
# plugin's StagedCopies recorder, and the compile action restores the
# copies recorded on its input model before reading the figure.
class StagedFiguresSpecStageAction < NextGraph::GraphProcessAction
  method_name "stage"

  def call
    NextGraph::StagedFigures.stage(process.args["figure"],
                                   process.args["destination"])
    NextGraph::GraphModel.new(
      id: result_id, kind: result_kind, content: "preprocessed",
      provenance: provenance,
    )
  end
end

class StagedFiguresSpecCompileAction < NextGraph::GraphProcessAction
  method_name "compile"

  def call
    document = inputs.fetch("document")
    NextGraph::StagedFigures.restore(document.attributes)
    destination = process.args["destination"]
    observed = File.file?(destination) ? File.binread(destination) : nil
    trace = process.args["trace"]
    File.open(trace, "a") { |file| file.puts("compiled") } if trace
    NextGraph::GraphModel.new(
      id: result_id, kind: result_kind, content: observed,
      provenance: provenance,
    )
  end
end

class StagedFiguresSpecProcessor < NextGraph::Processor
  processor_name "staged-figures-spec"
  actions StagedFiguresSpecStageAction, StagedFiguresSpecCompileAction
end

RSpec.describe NextGraph::StagedFigures do
  let(:dir) { Dir.mktmpdir("mxg-staged-figures") }
  let(:workspace) do
    NextGraph::GraphWorkspace.new(sample: dir, source_root: dir, out_root: dir)
  end
  let(:manifest_env) { described_class::ENV_VAR }
  let(:plugin) { Metanorma::Plugin::Lutaml::ExpressRemarkFigures }

  after do
    ENV.delete(manifest_env)
    FileUtils.remove_entry(dir)
  end

  def write(relative, content)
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

  def figure_fixture
    source = write("schema/resources/demo/fig.svg", "<svg>v1</svg>")
    destination = File.join(dir, "documents/demo/images/fig.svg")
    [source, destination]
  end

  # Stage one figure through the executor's action wrapper and return the
  # produced model: the staged copy, its snapshot beside the target's
  # outputs and the model's staged_figures record.
  def tracked_stage(source, destination, target: "parts/demo/preprocess")
    described_class.track(workspace, target) do
      plugin.stage(source, destination)
      NextGraph::GraphModel.new(
        id: target, kind: "file:metanorma+adoc", content: "image::fig.svg[]",
      )
    end
  end

  describe ".track" do
    it "runs the action with the manifest set, snapshots the staged copy and records it on the model" do
      source, destination = figure_fixture
      expect(ENV[manifest_env]).to be_nil

      model = tracked_stage(source, destination)

      expect(ENV[manifest_env]).to be_nil
      expect(File.file?(destination)).to be(true)
      expect(File.binread(destination)).to eq("<svg>v1</svg>")
      records = described_class.records(model.attributes)
      expect(records.map { |record| record["destination"] })
        .to eq([destination])
      snapshot = records.first["snapshot"]
      expect(File.file?(snapshot)).to be(true)
      expect(File.binread(snapshot)).to eq("<svg>v1</svg>")
      expect(File.expand_path(snapshot)).to start_with(
        File.join(dir, "build", "targets", "parts/demo/preprocess",
                  described_class::SNAPSHOT_DIR)
      )
      manifest = described_class.manifest_path(workspace)
      expect(File.file?(manifest)).to be(true)
      expect(File.read(manifest)).to include(destination)
    end

    it "attaches the records to child documents that reference the figure" do
      source, destination = figure_fixture
      child = NextGraph::GraphModel.new(
        id: "documents/child", kind: "file:metanorma+adoc",
        content: "image::fig.svg[]",
        attributes: NextGraph::GraphRecord.new([["source_id", "child"]]),
      )
      other = NextGraph::GraphModel.new(
        id: "documents/other", kind: "file:metanorma+adoc",
        content: "no figures here",
      )
      set = NextGraph::GraphModel.new(
        id: "parts/demo/preprocess", kind: "metanorma:document-set@1",
        content: [child, other], children: [child, other],
      )
      attached = described_class.track(workspace, "parts/demo/preprocess") do
        plugin.stage(source, destination)
        set
      end
      expect(described_class.records(attached.attributes).size).to eq(1)
      expect(described_class.records(attached.children[0].attributes).size)
        .to eq(1)
      expect(described_class.records(attached.children[1].attributes)).to be_empty
    end

    it "leaves a model unchanged when the action stages nothing" do
      model = NextGraph::GraphModel.new(
        id: "parts/demo/preprocess", kind: "file:metanorma+adoc",
        content: "plain text",
      )
      returned = described_class.track(workspace, "parts/demo/preprocess") do
        model
      end
      expect(returned).to equal(model)
      expect(described_class.records(returned.attributes)).to be_empty
    end
  end

  describe ".with_build" do
    it "leaves the staged copies for the later steps and cleans them up when the build ends" do
      source, destination = figure_fixture
      manifest = nil
      model = nil
      described_class.with_build(workspace) do |path|
        manifest = path
        expect(path).to eq(File.join(dir, "build", "staged-figures.manifest"))
        expect(ENV[manifest_env]).to eq(path)
        model = tracked_stage(source, destination)
        expect(File.file?(destination)).to be(true)
      end

      expect(ENV[manifest_env]).to be_nil
      expect(File.exist?(destination)).to be(false)
      expect(File.exist?(File.dirname(destination))).to be(false)
      expect(File.exist?(manifest)).to be(false)
      expect(File.file?(source)).to be(true)
      # the snapshot beside the target's outputs stays for a later
      # cached-upstream compile
      snapshot = described_class.records(model.attributes).first["snapshot"]
      expect(File.file?(snapshot)).to be(true)
    end

    it "cleans the recorded copies when the build raises, and a repeated cleanup is safe" do
      source, destination = figure_fixture
      manifest = nil
      expect do
        described_class.with_build(workspace) do |path|
          manifest = path
          tracked_stage(source, destination)
          raise "build failed"
        end
      end.to raise_error(RuntimeError, "build failed")

      expect(File.exist?(destination)).to be(false)
      expect(File.exist?(manifest)).to be(false)
      # the plugin's remove_recorded on the already consumed manifest is a
      # safe no-op
      expect do
        plugin.remove_staged_copies(manifest: manifest)
        described_class.cleanup(manifest)
      end.not_to raise_error
    end

    it "consumes a caller-provided METANORMA_LUTAML_STAGED_FIGURES_MANIFEST path" do
      source, destination = figure_fixture
      external = File.join(dir, "custom-staged.manifest")
      ENV[manifest_env] = external
      model = nil
      described_class.with_build(workspace) do |path|
        expect(path).to eq(external)
        model = tracked_stage(source, destination)
      end
      expect(described_class.records(model.attributes).size).to eq(1)
      expect(File.exist?(destination)).to be(false)
      expect(File.exist?(external)).to be(false)
    ensure
      ENV.delete(manifest_env)
    end
  end

  describe ".restore" do
    it "restores a missing copy from its snapshot and records it for cleanup" do
      source, destination = figure_fixture
      model = nil
      described_class.with_build(workspace) do
        model = tracked_stage(source, destination)
      end
      # the staging process ended: its copy and manifest were consumed
      expect(File.exist?(destination)).to be(false)
      expect(File.exist?(described_class.manifest_path(workspace))).to be(false)

      described_class.with_build(workspace) do |manifest|
        restored = described_class.restore(model.attributes)
        expect(restored).to eq(1)
        expect(File.file?(destination)).to be(true)
        expect(File.binread(destination)).to eq("<svg>v1</svg>")
        expect(File.read(manifest)).to include(destination)
      end
      expect(File.exist?(destination)).to be(false)
      expect(File.exist?(File.dirname(destination))).to be(false)
    end

    it "leaves a destination already in place untouched and cleanup keeps it" do
      source, destination = figure_fixture
      model = nil
      described_class.with_build(workspace) do
        model = tracked_stage(source, destination)
      end
      FileUtils.mkdir_p(File.dirname(destination))
      File.write(destination, "<svg>kept</svg>")

      described_class.with_build(workspace) do
        described_class.restore(model.attributes)
      end
      expect(File.binread(destination)).to eq("<svg>kept</svg>")
    end

    it "rejects a stale record whose snapshot is gone" do
      source, destination = figure_fixture
      model = nil
      described_class.with_build(workspace) do
        model = tracked_stage(source, destination)
      end
      snapshot = described_class.records(model.attributes).first["snapshot"]
      FileUtils.rm_f(snapshot)

      expect { described_class.restore(model.attributes) }.to raise_error(
        NextGraph::GraphActionError,
        /cached preprocessed document is stale/,
      )
      expect(File.exist?(destination)).to be(false)
    end
  end

  describe ".content_digests and .snapshots_exist?" do
    it "digests the recorded snapshot contents and reports a missing snapshot" do
      source, destination = figure_fixture
      model = nil
      described_class.with_build(workspace) do
        model = tracked_stage(source, destination)
      end
      expect(described_class.content_digests(model.attributes))
        .to eq([[destination, Digest::SHA256.hexdigest("<svg>v1</svg>")]])
      expect(described_class.snapshots_exist?(model.attributes)).to be(true)

      File.write(source, "<svg>v2</svg>")
      model2 = described_class.track(workspace, "parts/demo/preprocess2") do
        plugin.stage(source, File.join(dir, "documents/demo2/images/fig.svg"))
        NextGraph::GraphModel.new(
          id: "parts/demo/preprocess2", kind: "file:metanorma+adoc",
          content: "image::fig.svg[]",
        )
      end
      expect(described_class.content_digests(model2.attributes).first.last)
        .to eq(Digest::SHA256.hexdigest("<svg>v2</svg>"))

      snapshot = described_class.records(model.attributes).first["snapshot"]
      FileUtils.rm_f(snapshot)
      expect(described_class.snapshots_exist?(model.attributes)).to be(false)
    end
  end

  describe "cached-upstream compile across processes" do
    def build_dag(figure, destination, trace)
      processor = StagedFiguresSpecProcessor.new(name: "staged-figures-spec")
      stage_method = NextGraph::ProcessorMethod.new(
        processor: processor, name: "stage",
        output: NextGraph::ProcessorOutput.new(
          name: "staged", kinds: ["file:metanorma+adoc"]
        ),
      )
      compile_method = NextGraph::ProcessorMethod.new(
        processor: processor, name: "compile",
        output: NextGraph::ProcessorOutput.new(
          name: "compiled", kinds: ["file:metanorma+adoc"]
        ),
      )
      stage_process = NextGraph::GraphProcess.new(
        id: "stage-figures", processor: processor, method: stage_method,
        input: NextGraph::GraphRecord.new,
        args: NextGraph::GraphRecord.from(
          "figure" => figure, "destination" => destination,
        ),
        output: "staged",
      )
      compile_process = NextGraph::GraphProcess.new(
        id: "compile-document", processor: processor, method: compile_method,
        input: NextGraph::GraphRecord.from("document" => "staged"),
        args: NextGraph::GraphRecord.from(
          "destination" => destination, "trace" => trace,
        ),
        output: "compiled",
      )
      staged_target = NextGraph::GraphTarget.new("staged", "file:metanorma+adoc")
      staged_target.add_producer(stage_process)
      compiled_target = NextGraph::GraphTarget.new("compiled",
                                                   "file:metanorma+adoc")
      compiled_target.add_producer(compile_process)
      NextGraph::GraphDag.new([
        NextGraph::GraphDagNode.new(staged_target, stage_process, []),
        NextGraph::GraphDagNode.new(compiled_target, compile_process,
                                    ["staged"]),
      ])
    end

    def run_dag(dag, resolver, workspace)
      cache = NextGraph::GraphCache.new(workspace.cache_dir)
      executor = NextGraph::GraphExecutor.new(resolver, workspace, cache: cache)
      quiet do
        NextGraph::StagedFigures.with_build(workspace) { executor.run(dag) }
      end
      executor
    end

    def steps_by_target(executor)
      executor.steps.each_with_object({}) do |step, map|
        map[step.target] = step
      end
    end

    def setup
      source = write("schema/resources/demo/fig.svg", "<svg>v1</svg>")
      destination = File.join(dir, "documents/demo/images/fig.svg")
      trace = File.join(dir, "compile-trace.log")
      input = write("input.yml", <<~YAML)
        schema_version: "1"
        id: staged-figures-spec
        data_sources: []
      YAML
      resolver = NextGraph::GraphResolver.new([input])
      workspace = NextGraph::GraphWorkspace.new(
        sample: dir, source_root: dir, out_root: dir,
      )
      dag = build_dag(source, destination, trace)
      [source, destination, trace, resolver, workspace, dag]
    end

    it "restores the staged figure for a cached upstream compile in a new process and warm-skips once built" do
      source, destination, trace, resolver, workspace, dag = setup

      first = run_dag(dag, resolver, workspace)
      expect(steps_by_target(first)["staged"].status).to eq("built")
      expect(steps_by_target(first)["compiled"].status).to eq("built")
      expect(first.store["compiled"].content).to eq("<svg>v1</svg>")
      expect(File.readlines(trace).size).to eq(1)
      # the build ended: the staged copies and the manifest are consumed
      expect(File.exist?(destination)).to be(false)
      expect(File.exist?(described_class.manifest_path(workspace))).to be(false)

      # a new process compiles the cached upstream document: drop the
      # compile cache entry only, so the preprocess target is a cache hit
      compiled_key = first.node_keys["compiled"]
      staged_key = first.node_keys["staged"]
      FileUtils.rm_f(File.join(workspace.cache_dir, "#{compiled_key}.json"))
      FileUtils.rm_f(File.join(workspace.cache_dir, "index.cache"))

      second = run_dag(dag, resolver, workspace)
      expect(second.node_keys["staged"]).to eq(staged_key)
      expect(second.node_keys["compiled"]).to eq(compiled_key)
      expect(steps_by_target(second)["staged"].status).to eq("cached")
      expect(steps_by_target(second)["compiled"].status).to eq("built")
      expect(second.store["staged"].attributes["staged_figures"]).not_to be_nil
      expect(second.store["compiled"].content).to eq("<svg>v1</svg>")
      expect(File.readlines(trace).size).to eq(2)
      expect(File.exist?(destination)).to be(false)
      expect(File.exist?(described_class.manifest_path(workspace))).to be(false)

      # a warm run: both targets are cache hits, no compile or restore runs
      third = run_dag(dag, resolver, workspace)
      expect(steps_by_target(third)["staged"].status).to eq("cached")
      expect(steps_by_target(third)["compiled"].status).to eq("cached")
      expect(third.cache_built).to eq(0)
      expect(third.store["compiled"].content).to eq("<svg>v1</svg>")
      expect(File.readlines(trace).size).to eq(2)
      expect(File.exist?(destination)).to be(false)
    end

    it "recompiles the producing step when its recorded snapshot is gone" do
      source, destination, trace, resolver, workspace, dag = setup
      first = run_dag(dag, resolver, workspace)
      staged_model = first.store["staged"]
      snapshot = described_class.records(staged_model.attributes)
                                   .first["snapshot"]
      FileUtils.rm_f(snapshot)
      FileUtils.rm_f(File.join(workspace.cache_dir,
                               "#{first.node_keys['compiled']}.json"))
      FileUtils.rm_f(File.join(workspace.cache_dir, "index.cache"))

      second = run_dag(dag, resolver, workspace)
      expect(steps_by_target(second)["staged"].status).to eq("built")
      expect(steps_by_target(second)["compiled"].status).to eq("built")
      expect(second.store["compiled"].content).to eq("<svg>v1</svg>")
      expect(File.file?(snapshot)).to be(true)
      expect(File.exist?(destination)).to be(false)
    end
  end

  describe ".cache_variant" do
    it "identifies the staged-figure contract on the preprocess actions" do
      expect(described_class::CACHE_VARIANT).to eq("staged-figures-1")
      expect(NextGraph::MetanormaPreprocess.cache_variant(nil))
        .to eq(described_class::CACHE_VARIANT)
      expect(NextGraph::MetanormaPreprocessDocuments.cache_variant(nil))
        .to eq(described_class::CACHE_VARIANT)
    end
  end

  describe "real metanorma.preprocess integration" do
    let(:fixtures) do
      File.expand_path("plugins/lutaml/fixtures", __dir__)
    end

    def copy_fixture(relative, target)
      source = File.join(fixtures, relative)
      destination = File.join(dir, target)
      FileUtils.mkdir_p(File.dirname(destination))
      FileUtils.cp(source, destination)
      destination
    end

    it "captures the EXPRESS-G figure the real preprocess action stages and restores it for a later compile" do
      exp = copy_fixture("expressir_index_1/arm_svgmap.exp",
                         "corpus/arm_svgmap.exp")
      figure = copy_fixture("expressir_index_1/measure_schemaexpg5.svg",
                            "corpus/measure_schemaexpg5.svg")
      document_path = write("doc/document.adoc", <<~ADOC)
        = Demo

        :imagesdir: images

        [lutaml_express, schemas, repo, config_yaml=schemas.yaml]
        ---
        {% for schema in ordered_schemas %}{% for remark in schema.remarks %}{{ remark }}

        {% endfor %}{% endfor %}
        ---
      ADOC
      write("doc/schemas.yaml", <<~YAML)
        schemas:
          arm_svgmap:
            path: ../corpus/arm_svgmap.exp
      YAML
      repository = Expressir::Express::Parser.from_files([exp])
      collection = NextGraph::GraphModel.new(
        id: "collection", kind: "express:collection@1", content: repository,
      )
      document = NextGraph::GraphModel.new(
        id: "document", kind: "file:metanorma+adoc", path: document_path,
      )
      processor = NextGraph::MetanormaProcessor.new(name: "metanorma")
      method = NextGraph::ProcessorMethod.new(
        processor: processor, name: "preprocess",
        output: NextGraph::ProcessorOutput.new(
          name: "preprocessed", kinds: ["file:metanorma+adoc"]
        ),
      )
      process = NextGraph::GraphProcess.new(
        id: "preprocess", processor: processor, method: method,
        input: NextGraph::GraphRecord.from(
          "document" => "document", "collection" => "collection",
        ),
        args: NextGraph::GraphRecord.new, output: "preprocessed",
      )
      inputs = NextGraph::GraphPortValues.new([
        ["document", document], ["collection", collection],
      ])
      destination = File.join(dir, "doc/images/measure_schemaexpg5.svg")

      model = described_class.with_build(workspace) do
        described_class.track(workspace, "preprocessed") do
          NextGraph::MetanormaPreprocess.new(process, inputs, workspace).call
        end
      end
      records = described_class.records(model.attributes)
      expect(records.map { |record| record["destination"] }).to eq([destination])
      snapshot = records.first["snapshot"]
      expect(File.file?(snapshot)).to be(true)
      expect(File.binread(snapshot)).to eq(File.binread(figure))
      # the build consumed the staged copy; the snapshot remains for a
      # cached-upstream compile in a later process
      expect(File.exist?(destination)).to be(false)
      expect(File.exist?(described_class.manifest_path(workspace))).to be(false)

      described_class.with_build(workspace) do
        expect(described_class.restore(model.attributes)).to eq(1)
        expect(File.binread(destination)).to eq(File.binread(figure))
      end
      expect(File.exist?(destination)).to be(false)
    end
  end

  describe "Build lifecycle" do
    def write_build_config
      write("input.yml", <<~YAML)
        schema_version: "1"
        id: build-manifest
        data_sources:
          - {id: data-a, file: a.yaml, kind: file:yaml}
      YAML
      write("processes.yml", <<~YAML)
        schema_version: "1"
        id: build-manifest-processes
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
      write("output.yml", <<~YAML)
        schema_version: "1"
        id: build-manifest-output
        outputs:
          - id: out-a
            processor: files
            method: write
            input:
              model: out-a
            args:
              destination: out-a
      YAML
      write("a.yaml", "title: A\nvalue: 1\n")
      File.join(dir, "input.yml")
    end

    def plant_recorded_copy(manifest, destination)
      FileUtils.mkdir_p(File.dirname(destination))
      FileUtils.mkdir_p(File.dirname(manifest))
      File.write(destination, "<svg/>")
      File.write(manifest, "#{JSON.generate(
        'file' => destination,
        'directories' => [File.dirname(destination)],
      )}\n")
    end

    it "consumes the build's own manifest when the build ends" do
      input = write_build_config
      manifest = File.join(dir, "build", "staged-figures.manifest")
      destination = File.join(dir, "documents/demo/images/fig.svg")
      plant_recorded_copy(manifest, destination)

      quiet { NextGraph::Build.new([input]).run }
      expect(File.exist?(destination)).to be(false)
      expect(File.exist?(manifest)).to be(false)
      expect(ENV[manifest_env]).to be_nil
    end

    it "uses a per-leg manifest for a staged shard leg and consumes it" do
      input = write_build_config
      manifest = File.join(dir, "build",
                           "staged-figures-stage-shard-0-of-2.manifest")
      destination = File.join(dir, "documents/demo/images/fig.svg")
      plant_recorded_copy(manifest, destination)

      # the shard leg needs collection members; this minimal config has
      # none, so the staged selection fails before any render — the
      # manifest is still the leg's own and is not consumed by the
      # unrelated full-build manifest
      full_manifest = File.join(dir, "build", "staged-figures.manifest")
      full_destination = File.join(dir, "documents/full/images/fig.svg")
      plant_recorded_copy(full_manifest, full_destination)
      expect do
        quiet do
          NextGraph::Build.new(
            [input], staged: NextGraph::StagedBuild.new(shard: "0/2"),
          ).run
        end
      end.to raise_error(NextGraph::GraphConfigError, /no collection members/)
      expect(File.exist?(manifest)).to be(false)
      expect(File.exist?(destination)).to be(false)
      expect(File.file?(full_destination)).to be(true)
      expect(File.file?(full_manifest)).to be(true)
    end
  end
end
