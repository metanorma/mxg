# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe "expressir validation gate steps (#93-#96)" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def input_config
    path = File.join(@dir, "input.yml")
    File.write(path, "schema_version: \"1\"\nid: validation-action\n")
    path
  end

  def call_action(method_name, inputs, args: {}, output: "report")
    loader = NextGraph::GraphConfigLoader.new([input_config])
    processor = loader.processors["expressir"]
    method = processor.method(method_name) or
      raise "unknown expressir method #{method_name}"
    process = NextGraph::GraphProcess.new(
      id: "gate", processor: processor, method: method,
      input: NextGraph::GraphRecord.from(
        inputs.keys.to_h { |port| [port.to_s, port.to_s] },
      ),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: output,
    )
    workspace = NextGraph::GraphWorkspace.new(
      sample: @dir, source_root: @dir, out_root: @dir,
    )
    ports = NextGraph::GraphPortValues.new(
      inputs.map { |port, model| [port.to_s, model] },
    )
    method.action.new(process, ports, workspace).call
  end

  def manifest_model(path, id: "manifest")
    NextGraph::GraphModel.new(id: id, kind: "express:schema-manifest@1",
                              path: path)
  end

  def documents_model(root, kind: "metanorma:document-set@1", id: "documents")
    NextGraph::GraphModel.new(id: id, kind: kind, root: root)
  end

  around do |example|
    Dir.mktmpdir("mxg-validation-action") do |dir|
      @dir = dir
      example.run
    end
  end

  def write_manifest(schema_id:, path: "valid.exp", document: nil)
    write(@dir, path, document || <<~EXP)
      SCHEMA #{schema_id} '1.0';
        ENTITY e;
          x : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "schemas.yml", <<~YAML)
      schemas:
        #{schema_id}:
          path: #{path}
    YAML
    File.join(@dir, "schemas.yml")
  end

  it "declares every validation gate method in the processor catalogue" do
    loader = NextGraph::GraphConfigLoader.new([input_config])
    processor = loader.processors["expressir"]

    %w[validate-closure validate-links validate-anchors validate-svgmap
       validate-mappings validate-load coverage].each do |name|
      method = processor.method(name)
      expect(method).not_to be_nil
      expect(method.action).not_to be_nil
      expect(method.action.method_name).to eq(name)
      expect(method.output.kinds).to eq(["express:validation-report@1"])
    end
  end

  it "validates a declarative pipeline across the gate methods" do
    write_manifest(schema_id: "valid_schema")
    write(@dir, "documents/ok.adoc", "<<express:valid_schema.e>>\n")
    write(@dir, "schema_docs/alpha/doc_alpha.adoc", "<<alpha.Doc,Doc>>\n")
    write(@dir, "schema_docs/alpha/doc_alpha.html",
          '<html><body><span id="alpha.Doc">Doc</span></body></html>')
    config = write(@dir, "config.yml", <<~YAML)
      schema_version: "1"
      id: validation-gates
      data_sources:
        - {id: manifest, file: schemas.yml, kind: express:schema-manifest@1}
        - {id: documents, root: documents, kind: metanorma:document-set@1}
        - {id: schema-docs, root: schema_docs, kind: metanorma:document-set@1}
      models:
        - {id: closure-report, kind: express:validation-report@1}
        - {id: link-report, kind: express:validation-report@1}
        - {id: anchor-report, kind: express:validation-report@1}
        - {id: svgmap-report, kind: express:validation-report@1}
        - {id: mapping-report, kind: express:validation-report@1}
        - {id: load-report, kind: express:validation-report@1}
        - {id: coverage-report, kind: express:validation-report@1}
      processes:
        - id: check-closure
          processor: expressir
          method: validate-closure
          input: {manifest: manifest}
          output: closure-report
        - id: check-links
          processor: expressir
          method: validate-links
          input: {manifest: manifest, documents: documents}
          output: link-report
        - id: check-anchors
          processor: expressir
          method: validate-anchors
          input: {documents: schema-docs}
          output: anchor-report
        - id: check-svgmap
          processor: expressir
          method: validate-svgmap
          input: {manifest: manifest}
          output: svgmap-report
        - id: check-mappings
          processor: expressir
          method: validate-mappings
          input: {documents: documents}
          output: mapping-report
        - id: check-load
          processor: expressir
          method: validate-load
          input: {manifest: manifest}
          output: load-report
        - id: check-coverage
          processor: expressir
          method: coverage
          input: {manifest: manifest}
          args: {exclude: "", threshold: 0}
          output: coverage-report
    YAML

    resolver = NextGraph::GraphResolver.new([config])
    diagnostics = NextGraph::GraphValidator.new(resolver).diagnostics

    expect(diagnostics).to eq([])
  end

  it "runs the closure gate as a step and fails with typed diagnostics" do
    manifest = write_manifest(schema_id: "valid_schema")
    model = call_action("validate-closure", { manifest: manifest_model(manifest) },
                        output: "closure-report")

    expect(model.kind).to eq("express:validation-report@1")
    expect(model.content).to be_a(NextGraph::Validation::ClosureReport)
    expect(model.content.violations).to eq([])
    expect(model.attributes["passed"]).to be(true)
    expect(File.file?(model.path)).to be(true)
    expect(JSON.parse(File.read(model.path))).to eq("violations" => [])

    bad_manifest = write_manifest(
      schema_id: "bad_schema", path: "bad.exp",
      document: <<~EXP,
        SCHEMA bad_schema '1.0';
          ENTITY e;
            y : missing_type;
          END_ENTITY;
        END_SCHEMA;
      EXP
    )
    error = nil
    begin
      call_action("validate-closure",
                  { manifest: manifest_model(bad_manifest) },
                  output: "bad-closure")
    rescue NextGraph::GraphActionError => e
      error = e
    end

    expect(error).to be_a(NextGraph::GraphActionError)
    expect(error.code).to eq("mxg:closure/failed")
    expect(error.diagnostics.map(&:code))
      .to eq(["mxg:closure/unresolved-reference"])
    report_path = File.join(@dir, "build/targets/bad-closure/closure_report.json")
    expect(JSON.parse(File.read(report_path))["violations"].size).to eq(1)
  end

  it "merges documentation links when the optional documents port is bound" do
    manifest = write_manifest(schema_id: "valid_schema")
    write(@dir, "documents/part.adoc",
          "dangling <<express:valid_schema.nope>>\n")
    docs = documents_model(File.join(@dir, "documents"))

    error = nil
    begin
      call_action("validate-closure",
                  { manifest: manifest_model(manifest), documents: docs },
                  output: "merged-closure")
    rescue NextGraph::GraphActionError => e
      error = e
    end

    expect(error.diagnostics.map(&:code))
      .to include("mxg:closure/unresolved-reference")
    report = JSON.parse(
      File.read(File.join(@dir, "build/targets/merged-closure/closure_report.json")),
    )
    expect(report["violations"].first["kind"]).to eq("documentation")
  end

  it "runs the link and anchor gates as steps" do
    manifest = write_manifest(schema_id: "valid_schema")
    write(@dir, "documents/ok.adoc", "<<express:valid_schema.e>>\n")
    docs = documents_model(File.join(@dir, "documents"))

    links = call_action(
      "validate-links",
      { manifest: manifest_model(manifest), documents: docs },
      output: "link-report",
    )
    expect(links.content).to be_a(NextGraph::Validation::LinkReport)
    expect(links.attributes["passed"]).to be(true)

    write(@dir, "documents/ok.adoc", "<<express:valid_schema.nope>>\n")
    expect do
      call_action("validate-links",
                  { manifest: manifest_model(manifest), documents: docs },
                  output: "bad-link-report")
    end.to raise_error(NextGraph::GraphActionError) do |error|
      expect(error.diagnostics.first.code).to eq("mxg:links/unresolved-link")
    end

    write(@dir, "schema_docs/alpha/doc_alpha.adoc", "<<alpha.Doc,Doc>>\n")
    write(@dir, "schema_docs/alpha/doc_alpha.html",
          '<html><body><span id="alpha.Doc">Doc</span></body></html>')
    schema_docs = documents_model(File.join(@dir, "schema_docs"))
    anchors = call_action("validate-anchors", { documents: schema_docs },
                          output: "anchor-report")
    expect(anchors.content).to be_a(NextGraph::Validation::AnchorReport)
    expect(anchors.attributes["passed"]).to be(true)

    write(@dir, "schema_docs/alpha/doc_alpha.html",
          '<html><body><a href="#gone">dead</a></body></html>')
    expect do
      call_action("validate-anchors", { documents: schema_docs },
                  output: "bad-anchor-report")
    end.to raise_error(NextGraph::GraphActionError) do |error|
      expect(error.diagnostics.first.code).to eq("mxg:anchors/dead-link")
    end
  end

  it "runs the svgmap gate with its baseline ratchet" do
    write(@dir, "diagram.svg", '<svg><a href="1"><rect/></a></svg>')
    write(@dir, "svg.exp", <<~EXP)
      SCHEMA svg_schema '1.0';
        (*"svg_schema.__expressg"
      [[svg_schema_expg1]]
      [.svgmap]
      ====
      image::diagram.svg[]

      * <<express:svg_schema.e>>; 1
      ====

      *)
        ENTITY e;
          x : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    manifest = write(@dir, "schemas.yml", <<~YAML)
      schemas:
        svg_schema:
          path: svg.exp
    YAML

    written = call_action("validate-svgmap",
                          { manifest: manifest_model(manifest) },
                          args: { "write_baseline" => true },
                          output: "svgmap-write")
    expect(written.attributes["passed"]).to be(true)
    expect(File.file?(File.join(@dir, "svgmap-baseline.yml"))).to be(true)

    checked = call_action("validate-svgmap",
                          { manifest: manifest_model(manifest) },
                          output: "svgmap-check")
    expect(checked.content).to be_a(NextGraph::Validation::SvgmapReport)
    expect(checked.attributes["passed"]).to be(true)

    write(@dir, "diagram.svg", '<svg><a href="1"><rect/></a><a href="2"><rect/></a></svg>')
    expect do
      call_action("validate-svgmap", { manifest: manifest_model(manifest) },
                  output: "svgmap-fail")
    end.to raise_error(NextGraph::GraphActionError) do |error|
      expect(error.code).to eq("mxg:svgmap/failed")
      expect(error.diagnostics.first.code).to eq("mxg:svgmap/unlisted-shape")
    end
  end

  it "runs the mapping drift gate with its baseline ratchet" do
    write(@dir, "documents/modules/demo/arm.exp", <<~EXP)
      SCHEMA Demo_arm '1.0';
        ENTITY Demo_entity;
          name : STRING;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "documents/modules/demo/mim.exp", <<~EXP)
      SCHEMA Demo_mim '1.0';
        ENTITY demo_entity;
          name : STRING;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "documents/modules/demo/mapping.yaml", <<~YAML)
      ae:
      - entity: <<express:Demo_arm.Demo_entity,Demo_entity>>
        aimelt: <<express:Demo_mim.demo_entity,demo_entity>>
    YAML
    documents = documents_model(File.join(@dir, "documents"))

    written = call_action("validate-mappings", { documents: documents },
                          args: { "write_baseline" => true },
                          output: "mapping-write")
    expect(written.attributes["passed"]).to be(true)
    expect(File.file?(File.join(@dir, "documents/mapping-drift-baseline.yml")))
      .to be(true)

    checked = call_action("validate-mappings", { documents: documents },
                          output: "mapping-check")
    expect(checked.content).to be_a(NextGraph::Validation::MappingDriftReport)
    expect(checked.attributes["passed"]).to be(true)

    write(@dir, "documents/modules/demo/mapping.yaml", <<~YAML)
      ae:
      - entity: <<express:Demo_arm.Missing_entity,Missing_entity>>
        aimelt: <<express:Demo_mim.demo_entity,demo_entity>>
    YAML
    expect do
      call_action("validate-mappings", { documents: documents },
                  output: "mapping-fail")
    end.to raise_error(NextGraph::GraphActionError) do |error|
      expect(error.code).to eq("mxg:mappings/failed")
      expect(error.diagnostics.first.code).to eq("mxg:mappings/unknown-link")
    end
  end

  it "runs the load validation step" do
    manifest = write_manifest(schema_id: "valid_schema")
    model = call_action("validate-load", { manifest: manifest_model(manifest) },
                        output: "load-report")

    expect(model.content).to be_a(NextGraph::Validation::LoadReport)
    expect(model.content.checked).to eq(1)
    expect(model.attributes["passed"]).to be(true)

    unversioned = write(@dir, "unversioned.exp", <<~EXP)
      SCHEMA unversioned_schema;
        ENTITY e;
          x : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    bad_manifest = write(@dir, "bad-load.yml", <<~YAML)
      schemas:
        unversioned_schema:
          path: unversioned.exp
    YAML
    expect do
      call_action("validate-load",
                  { manifest: manifest_model(bad_manifest, id: "bad") },
                  output: "bad-load")
    end.to raise_error(NextGraph::GraphActionError) do |error|
      expect(error.code).to eq("mxg:expressir/load-failed")
      expect(error.diagnostics.first.code).to eq("mxg:expressir/missing-version")
      expect(unversioned).to end_with("unversioned.exp")
    end
  end

  it "runs the coverage step with threshold and comment" do
    write(@dir, "doc.exp", <<~EXP)
      SCHEMA documented_schema '1.0';
        (*"documented_schema.doc_entity"
        A documented entity.
        *)
        ENTITY doc_entity;
          attr : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(@dir, "undoc.exp", <<~EXP)
      SCHEMA undoc_schema '1.0';
        ENTITY undoc_entity;
          b : INTEGER;
        END_ENTITY;
      END_SCHEMA;
    EXP
    manifest = write(@dir, "coverage.yml", <<~YAML)
      schemas:
        documented_schema:
          path: doc.exp
        undoc_schema:
          path: undoc.exp
    YAML

    passing = call_action(
      "coverage",
      { manifest: manifest_model(manifest) },
      args: { "exclude" => "", "threshold" => 25,
              "out" => File.join(@dir, "coverage_report.json") },
      output: "coverage-pass",
    )
    expect(passing.content).to be_a(NextGraph::Validation::CoverageReport)
    expect(passing.content.overall.coverage_percentage).to eq(25.0)
    expect(passing.attributes["passed"]).to be(true)
    expect(File.file?(File.join(@dir, "coverage_report.json"))).to be(true)

    comment_path = File.join(@dir, "coverage_comment.md")
    expect do
      call_action(
        "coverage",
        { manifest: manifest_model(manifest) },
        args: { "exclude" => "", "threshold" => 100,
                "comment" => comment_path,
                "out" => File.join(@dir, "coverage_fail.json") },
        output: "coverage-fail",
      )
    end.to raise_error(NextGraph::GraphActionError) do |error|
      expect(error.code).to eq("mxg:coverage/below-threshold")
      expect(error.diagnostics.map(&:code))
        .to include("mxg:coverage/below-threshold")
    end
    expect(File.read(comment_path))
      .to include("## Express schema documentation coverage report")
  end
end
