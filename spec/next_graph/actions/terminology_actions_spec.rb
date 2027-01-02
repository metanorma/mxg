# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "tmpdir"

RSpec.describe "terminology processor actions" do
  let(:fixtures) { File.expand_path("../fixtures/terminology", __dir__) }

  around do |example|
    Dir.mktmpdir("mxg-terminology-action") do |dir|
      @dir = dir
      example.run
    end
  end

  def config_path
    @config_path ||= begin
      path = File.join(@dir, "input.yml")
      File.write(path, <<~YAML)
        schema_version: "1"
        id: terminology-actions
        data_sources: []
      YAML
      path
    end
  end

  def call_action(processor_name, method_name, inputs, args: {})
    loader = NextGraph::GraphConfigLoader.new([config_path])
    processor = loader.processors[processor_name]
    method = processor.method(method_name) or
      raise "unknown processor method #{processor_name}.#{method_name}"
    process = NextGraph::GraphProcess.new(
      id: "step", processor: processor, method: method,
      input: NextGraph::GraphRecord.from(
        inputs.keys.to_h { |port| [port.to_s, port.to_s] },
      ),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: "out",
    )
    workspace = NextGraph::GraphWorkspace.new(
      sample: @dir, source_root: @dir, out_root: @dir,
    )
    ports = NextGraph::GraphPortValues.new(
      inputs.map { |port, model| [port.to_s, model] },
    )
    method.action.new(process, ports, workspace).call
  end

  def model(kind, path: nil, root: nil)
    NextGraph::GraphModel.new(id: "input", kind: kind, path: path, root: root)
  end

  def ap_manifest_model
    model("express:schema-manifest@1",
          path: File.join(fixtures, "ap_publication/schemas.yaml"))
  end

  describe NextGraph::TerminologyGenerateSchemas do
    it "generates the schema manifest and returns a schema-manifest model" do
      out = File.join(@dir, "schemas.yml")
      result = call_action(
        "terminology", "generate-schemas",
        { site_manifest: model("file:yaml",
                               path: File.join(fixtures, "site/site.yml")) },
        args: { "exclude_paths" => "*_lf.exp", "out" => out },
      )

      expect(result.kind).to eq("express:schema-manifest@1")
      expect(result.content).to be_a(Expressir::SchemaManifest)
      expect(result.path).to eq(out)
      expect(result.attributes["schema_count"]).to eq(2)
      expect(File).to exist(out)
    end
  end

  describe NextGraph::TerminologyExtractTerms do
    it "extracts concepts into a concept dataset directory" do
      out = File.join(@dir, "concepts")
      result = call_action(
        "terminology", "extract-terms",
        { manifest: ap_manifest_model },
        args: { "urn" => "urn:iso:std:iso:10303:-2:ed-2:en", "out" => out },
      )

      expect(result.kind).to eq("glossarist:concept-dataset@3")
      expect(result.root).to eq(out)
      expect(result.attributes["concept_count"]).to eq(7)
      expect(result.attributes["schema_count"]).to eq(4)
      expect(Dir[File.join(out, "*.yaml")].size).to eq(7)
    end

    it "raises when the urn arg is missing" do
      expect do
        call_action("terminology", "extract-terms",
                    { manifest: ap_manifest_model })
      end.to raise_error(NextGraph::GraphActionError, /missing required arg urn/)
    end
  end

  describe NextGraph::TerminologyGenerateRegister do
    it "generates register.yaml and returns the register model" do
      out = File.join(@dir, "register")
      result = call_action(
        "terminology", "generate-register",
        { manifest: ap_manifest_model },
        args: {
          "urn" => "urn:iso:std:iso:10303:-2:ed-2:en:tech:*",
          "id" => "iso10303-2-express",
          "ref" => "ISO 10303-2 EXPRESS Concepts",
          "out" => out,
        },
      )

      expect(result.kind).to eq("glossarist:dataset-register@3")
      expect(result.content).to be_a(Glossarist::DatasetRegister)
      expect(result.path).to eq(File.join(out, "register.yaml"))
      expect(File).to exist(result.path)
    end
  end

  describe NextGraph::TerminologyIngestTranslations do
    it "overlays translations onto the concept dataset" do
      concepts_dir = File.join(@dir, "concepts")
      FileUtils.cp_r(File.join(fixtures, "golden/multilingual/concepts"),
                     concepts_dir)
      translations = File.join(fixtures, "golden/translation/translations.yaml")
      result = call_action(
        "terminology", "ingest-translations",
        {
          concepts: model("glossarist:concept-dataset@3", root: concepts_dir),
          translations: model("file:yaml", path: translations),
        },
      )

      expect(result.kind).to eq("glossarist:concept-dataset@3")
      expect(result.root).to eq(concepts_dir)
      expect(result.attributes["applied_count"]).to eq(3)
      expect(result.attributes["concept_count"]).to eq(3)
    end
  end

  describe NextGraph::TerminologyResolve do
    it "writes the URN artifact tree" do
      concepts_dir = File.join(@dir, "concepts")
      register_dir = File.join(@dir, "register")
      NextGraph::Terminology::TermExtractor.new(
        File.join(fixtures, "ap_publication/schemas.yaml"), concepts_dir,
        urn: "urn:iso:std:iso:10303:-2:ed-2:en",
      ).call
      NextGraph::Terminology::RegisterManifestGenerator.new(
        File.join(fixtures, "ap_publication/schemas.yaml"), register_dir,
        urn: "urn:iso:std:iso:10303:-2:ed-2:en:tech:*",
        id: "iso10303-2-express", ref: "ISO 10303-2 EXPRESS Concepts",
      ).generate
      out = File.join(@dir, "artifacts")

      result = call_action(
        "terminology", "resolve",
        {
          manifest: ap_manifest_model,
          concepts: model("glossarist:concept-dataset@3", root: concepts_dir),
          register: model("glossarist:dataset-register@3",
                          path: File.join(register_dir, "register.yaml")),
        },
        args: { "out" => out },
      )

      expect(result.kind).to eq("glossarist:urn-artifact-set@1")
      expect(result.attributes["urn_count"]).to eq(26)
      expect(File).to exist(File.join(out, "index.html"))
    end
  end

  describe NextGraph::TerminologyPackageGcr do
    it "packages the dataset into archives matching Suma's bytes" do
      out = File.join(@dir, "gcr")
      result = call_action(
        "terminology", "package-gcr",
        {
          concepts: model("glossarist:concept-dataset@3",
                          root: File.join(fixtures, "golden/owl/concepts")),
          register: model("glossarist:dataset-register@3",
                          path: File.join(fixtures,
                                          "golden/owl/register/register.yaml")),
        },
        args: {
          "shortname" => "example-express",
          "version" => "1.0.0",
          "title" => "Example EXPRESS Concepts",
          "description" => "Concepts extracted from the example corpus",
          "created_at" => "2026-01-01T00:00:00Z",
          "out" => out,
        },
      )

      expect(result.kind).to eq("glossarist:gcr-archive@1")
      expect(result.attributes["archives"].map { |p| File.basename(p) }.sort)
        .to eq(%w[example-express-1.0.0.gcr example-express.gcr])
      expect(File.binread(File.join(out, "example-express.gcr")))
        .to eq(File.binread(File.join(fixtures,
                                      "golden/owl/gcr/example-express-1.0.0.gcr")))
    end
  end

  describe NextGraph::TerminologyDatasetGate do
    it "passes untracked paths and fails with diagnostics when tracked" do
      repo = File.join(@dir, "repo")
      FileUtils.mkdir_p(File.join(repo, "dataset/concepts"))
      File.write(File.join(repo, "dataset/concepts/widget.yaml"), "x\n")
      Open3.capture3("git", "-C", repo, "init", "-q")

      result = call_action(
        "terminology", "dataset-gate",
        { dataset: model("glossarist:concept-dataset@3",
                         root: File.join(repo, "dataset/concepts")) },
        args: { "repo_root" => repo },
      )
      expect(result.kind).to eq("glossarist:terminology-gate@1")
      expect(result.content.passed?).to be(true)

      Open3.capture3("git", "-C", repo, "add",
                     "dataset/concepts/widget.yaml")
      error = nil
      begin
        call_action(
          "terminology", "dataset-gate",
          { dataset: model("glossarist:concept-dataset@3",
                           root: File.join(repo, "dataset/concepts")) },
          args: { "repo_root" => repo },
        )
      rescue NextGraph::GraphActionError => e
        error = e
      end

      expect(error).to be_a(NextGraph::GraphActionError)
      expect(error.code).to eq("mxg:terminology/dataset-committed")
      expect(error.diagnostics.map(&:code))
        .to include("mxg:terminology/dataset-committed")
    end
  end

  describe NextGraph::TerminologyTermReferenceGate do
    it "passes a clean log and fails a flood with diagnostics" do
      clean = File.join(@dir, "clean.log")
      File.write(clean, "no term errors\n")
      result = call_action(
        "terminology", "term-reference-gate",
        { log: model("file:text", path: clean) },
      )
      expect(result.kind).to eq("glossarist:terminology-gate@1")
      expect(result.content.passed?).to be(true)
      expect(result.content.count).to eq(0)

      line = "Error: Term reference to `x` missing: \"x\" is not defined in document"
      log = File.join(@dir, "flood.log")
      File.write(log, "#{Array.new(101) { line }.join("\n")}\n")
      error = nil
      begin
        call_action(
          "terminology", "term-reference-gate",
          { log: model("file:text", path: log) },
        )
      rescue NextGraph::GraphActionError => e
        error = e
      end

      expect(error).to be_a(NextGraph::GraphActionError)
      expect(error.code).to eq("mxg:terminology/term-reference-flood")
      expect(error.diagnostics.map(&:code))
        .to eq(["mxg:terminology/term-reference-flood"])
      expect(File).to exist(File.join(@dir, "build/targets/out/gate_report.json"))
    end
  end
end
