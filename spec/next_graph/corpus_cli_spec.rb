# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "expressir"
require "zip"

RSpec.describe "corpus utilities CLI" do
  let(:fixture_corpus) { File.expand_path("fixtures/corpus", __dir__) }
  let(:manifest) { File.join(fixture_corpus, "schemas.yaml") }
  let(:dir) { Dir.mktmpdir("mxg-corpus-cli") }

  after { FileUtils.remove_entry(dir) }

  def run_cli(*args)
    original = $stdout
    $stdout = StringIO.new
    error = nil
    begin
      NextGraph::CLI.start(args)
    rescue StandardError => e
      error = e
    end
    [$stdout.string, error]
  ensure
    $stdout = original
  end

  describe "mxg export" do
    it "exports manifest schemas with annotations, zip, profile and jobs" do
      out = File.join(dir, "exported")
      _, error = run_cli("export", manifest, "-o", out, "--annotations",
                         "--zip", "--profile", "iso10303", "--jobs", "2")

      expect(error).to be_nil
      expect(File.file?(File.join(out, "applications", "ap_gizmo",
                                  "ap_gizmo_mim.exp"))).to be(true)
      expect(File.file?(File.join(out, "resources", "widget_schema",
                                  "widget_schema.exp"))).to be(true)
      expect(File.file?(File.join(out, "modules", "gizmo",
                                  "arm.exp"))).to be(true)
      expect(File.file?("#{out}.zip")).to be(true)
    end

    it "exports standalone .exp files with annotated remarks" do
      source = File.join(fixture_corpus, "resources", "annotated_schema.exp")
      out = File.join(dir, "standalone")
      _, error = run_cli("export", source, "-o", out, "--annotations")

      expect(error).to be_nil
      content = File.read(File.join(out, "annotated_schema.exp"))
      expect(content).to include("annotated_schema.__note")

      plain_out = File.join(dir, "standalone-plain")
      _, plain_error = run_cli("export", source, "-o", plain_out)
      expect(plain_error).to be_nil
      expect(File.read(File.join(plain_out, "annotated_schema.exp")))
        .not_to include("annotated_schema.__note")
    end

    it "exports an AP publication bundle under <output>/<lead_id>/" do
      lead = "ap_gizmo_mim"
      out = File.join(dir, "publication")
      _, error = run_cli("export", "--publication", lead, manifest,
                         "-o", out)

      expect(error).to be_nil
      files = Dir.glob(File.join(out, lead, "*.exp"))
                  .map { |file| File.basename(file) }.sort
      expect(files).to eq(
        %w[ap_gizmo_arm.exp ap_gizmo_mim.exp gizmo_arm.exp widget_schema.exp],
      )
      expect(Dir.glob(File.join(out, lead, "**", "*.exp")).size).to eq(4)
    end

    it "rejects an unknown profile and missing files" do
      _, error = run_cli("export", manifest, "-o", File.join(dir, "x"),
                         "--profile", "unknown")
      expect(error).to be_a(NextGraph::GraphConfigError)
      expect(error.message).to include("unknown schema profile")

      _, missing = run_cli("export", File.join(dir, "missing.exp"),
                           "-o", File.join(dir, "x"))
      expect(missing).to be_a(Errno::ENOENT)
    end
  end

  describe "mxg generate-schemas" do
    it "generates a schema manifest from a site manifest with exclusions" do
      work = File.join(dir, "site")
      FileUtils.mkdir_p(File.join(work, "docs", "part41"))
      FileUtils.mkdir_p(File.join(work, "schemas", "widgets"))
      %w[widget_schema widget_custom_lf].each do |name|
        File.write(File.join(work, "schemas", "widgets", "#{name}.exp"),
                   "SCHEMA #{name}; END_SCHEMA;\n")
      end
      File.write(File.join(work, "site.yml"), <<~YAML)
        ---
        metanorma:
          source:
            files:
              - collection.yml
      YAML
      File.write(File.join(work, "collection.yml"), <<~YAML)
        ---
        manifest:
          level: collection
          documents:
          - file: docs/part41/collection.yml
      YAML
      File.write(File.join(work, "docs", "part41", "collection.yml"),
                 "manifest:\n  level: collection\n")
      File.write(File.join(work, "docs", "part41", "schemas.yaml"), <<~YAML)
        ---
        schemas:
          widget_schema:
            path: ../../schemas/widgets/widget_schema.exp
          widget_custom_lf:
            path: ../../schemas/widgets/widget_custom_lf.exp
      YAML
      output = File.join(work, "schemas-site.yml")

      _, error = run_cli("generate-schemas", File.join(work, "site.yml"),
                         output, "--exclude-paths", "*_lf.exp")

      expect(error).to be_nil
      generated = Psych.safe_load(File.read(output), aliases: true)
      expect(generated["schemas"].keys).to eq(["widget_schema"])
      resolved = File.expand_path(generated["schemas"]["widget_schema"]["path"],
                                  work)
      expect(File.file?(resolved)).to be(true)
    end
  end

  describe "mxg reformat" do
    it "reformats an EXPRESS file and is idempotent" do
      file = File.join(dir, "demo.exp")
      File.write(file, <<~EXP)
        SCHEMA demo;

        (*"demo.__note
        Inline note
        *)

        ENTITY widget;
          id : STRING;
        END_ENTITY;
        END_SCHEMA;
      EXP

      output, error = run_cli("reformat", file)
      expect(error).to be_nil
      expect(output).to include("Reformatted EXPRESS file")
      expect(File.read(file).index("(*\"demo.__note"))
        .to be > File.read(file).index("END_SCHEMA;")

      second_output, second_error = run_cli("reformat", file)
      expect(second_error).to be_nil
      expect(second_output).to include("No changes made")
    end

    it "reformats a directory recursively with -r" do
      FileUtils.mkdir_p(File.join(dir, "nested"))
      file = File.join(dir, "nested", "demo.exp")
      File.write(file, "SCHEMA demo;\n(*\"note\nx\n*)\nEND_SCHEMA;\n")

      _, error = run_cli("reformat", dir, "-r")
      expect(error).to be_nil
      expect(File.read(file).index("(*\"note"))
        .to be > File.read(file).index("END_SCHEMA;")
    end
  end

  describe "mxg convert-jsdai" do
    it "writes the SVG and EXP outputs" do
      xml = File.join(dir, "action_schemaexpg1.xml")
      gif = File.join(dir, "action_schemaexpg1.gif")
      out = File.join(dir, "converted")
      File.write(xml, <<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <imgfile.content module="action_method" file="action_schemaexpg1.xml">
          <img src="action_schemaexpg1.gif">
            <img.area shape="rect" coords="0,0,10,10" href="../../resources/action_schema/action_schema.xml#action_schema.foo"/>
          </img>
        </imgfile.content>
      XML
      File.binwrite(gif, "GIF89a" + [10, 20].pack("S<S<"))

      _, error = run_cli("convert-jsdai", xml, gif, out)

      expect(error).to be_nil
      expect(File.file?(File.join(out, "action_schemaexpg1.svg"))).to be(true)
      expect(File.file?(File.join(out, "action_schemaexpg1.exp"))).to be(true)
      expect(File.read(File.join(out, "action_schemaexpg1.exp")))
        .to include("[.svgmap]")
    end
  end

  describe "mxg expressir passthrough" do
    it "dispatches to the Expressir CLI" do
      output, error = run_cli("expressir", "version")
      expect(error).to be_nil
      expect(output).to include(Expressir::VERSION)
    end
  end

  describe "mxg build flags" do
    def write(relative, content)
      path = File.join(dir, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
      path
    end

    def write_config
      write("input.yml", <<~YAML)
        schema_version: "1"
        id: corpus
        data_sources:
          - {id: schemas, file: "#{manifest}", kind: express:schema-manifest@1}
      YAML
      write("processes.yml", <<~YAML)
        schema_version: "1"
        id: corpus-processes
        models:
          - {id: collection, kind: express:collection@1}
          - {id: plain, kind: express:plain-schema-set@1}
        processes:
          - id: parse-schemas
            processor: expressir
            method: collection
            input:
              manifest: schemas
            output: collection
          - id: export-schemas
            processor: expressir
            method: export
            input:
              collection: collection
            output: plain
            args:
              source_root: "#{fixture_corpus}"
      YAML
      write("output.yml", <<~YAML)
        schema_version: "1"
        id: corpus-output
        outputs:
          - id: plain-schemas
            processor: files
            method: write
            input:
              model: plain
            args:
              destination: plain_schemas
      YAML
      File.join(dir, "input.yml")
    end

    it "accepts --no-compile, --no-valid, --ext, --jobs, -s and --incremental" do
      input = write_config
      all_path = File.join(dir, "schemas-all.yml")
      output, error = run_cli(
        "build", input, "--no-compile", "--no-valid", "--ext", "html",
        "--unresolved-eref-markers", "--jobs", "2", "-s", all_path,
        "--incremental", "--provenance", File.join(dir, "provenance.json"),
      )

      expect(error).to be_nil, output
      expect(output).to include("build: ok")
      expect(File.file?(all_path)).to be(true)
      expect(File.file?(File.join(dir, "provenance.json"))).to be(true)
      report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
      expect(report["status"]).to eq("ok")
      expect(report["incremental"]["enabled"]).to be(true)
    end
  end
end

RSpec.describe "expressir actions with the schema cache" do
  let(:fixture_corpus) { File.expand_path("fixtures/corpus", __dir__) }
  let(:manifest) { File.join(fixture_corpus, "schemas.yaml") }
  let(:dir) { Dir.mktmpdir("mxg-expressir-actions") }

  after { FileUtils.remove_entry(dir) }

  def build_action(processor_name, method_name, input_ports, args)
    input = File.join(dir, "input.yml")
    File.write(input, "schema_version: \"1\"\nid: expressir-actions\ndata_sources: []\n")
    loader = NextGraph::GraphConfigLoader.new([input])
    processor = loader.processors[processor_name]
    method = processor.method(method_name)
    process = NextGraph::GraphProcess.new(
      id: "step", processor: processor, method: method,
      input: NextGraph::GraphRecord.from(input_ports.keys),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: "result",
    )
    ws = NextGraph::GraphWorkspace.new(sample: dir, source_root: dir,
                                       out_root: dir)
    ports = NextGraph::GraphPortValues.new(input_ports)
    method.action.new(process, ports, ws)
  end

  def manifest_model
    NextGraph::GraphModel.new(id: "schemas", kind: "express:schema-manifest@1",
                              path: manifest)
  end

  it "reuses parsed schemas across builds with a warm cache" do
    cache_dir = File.join(dir, "cache")
    first = build_action("expressir", "collection",
                         { "manifest" => manifest_model },
                         { "cache_dir" => cache_dir }).call
    expect(first.content.schemas.size).to eq(5)
    expect(first.attributes["schema_cache_persistent"]).to be(true)
    expect(first.attributes["schema_cache_warmed"]).to eq(5)
    expect(first.attributes["schema_cache_hits"]).to eq(5)
    expect(Dir.glob(File.join(cache_dir, "*.parsed")).size).to eq(5)

    second = build_action("expressir", "collection",
                          { "manifest" => manifest_model },
                          { "cache_dir" => cache_dir }).call
    expect(second.content.schemas.size).to eq(5)
    expect(second.attributes["schema_cache_warmed"]).to eq(0)
    expect(second.attributes["schema_cache_hits"]).to eq(5)
    expect(second.attributes["schema_cache_misses"]).to eq(0)
    expect(second.content.schemas.map(&:id).sort)
      .to eq(first.content.schemas.map(&:id).sort)
  end

  it "exports annotated schemas, zips them and uses the worker pool" do
    annotated = File.join(fixture_corpus, "resources", "annotated_schema.exp")
    repository = Expressir::Express::Parser.from_files([annotated])
    collection = NextGraph::GraphModel.new(
      id: "collection", kind: "express:collection@1", content: repository,
    )
    model = build_action("expressir", "export",
                         { "collection" => collection },
                         { "annotations" => true, "zip" => true,
                           "jobs" => 2,
                           "source_root" => File.dirname(annotated) }).call

    child = model.children.first
    expect(File.read(child.path)).to include("annotated_schema.__note")
    expect(File.file?("#{model.root}.zip")).to be(true)
  end

  it "exports plain schemas by default" do
    annotated = File.join(fixture_corpus, "resources", "annotated_schema.exp")
    repository = Expressir::Express::Parser.from_files([annotated])
    collection = NextGraph::GraphModel.new(
      id: "collection", kind: "express:collection@1", content: repository,
    )
    model = build_action("expressir", "export",
                         { "collection" => collection },
                         { "source_root" => File.dirname(annotated) }).call

    expect(File.read(model.children.first.path))
      .not_to include("annotated_schema.__note")
    expect(File.file?("#{model.root}.zip")).to be(false)
  end
end
