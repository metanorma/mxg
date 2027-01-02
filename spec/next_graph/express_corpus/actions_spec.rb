# frozen_string_literal: true

require "spec_helper"
require "expressir"
require "json"
require "tmpdir"

RSpec.describe "expressir owl/jsonschema actions" do
  around do |example|
    Dir.mktmpdir("mxg-express-projection-action") do |dir|
      @dir = dir
      example.run
    end
  end

  let(:fixtures) { File.expand_path("../fixtures/express_corpus", __dir__) }
  let(:urn) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:schema_paths) do
    %w[
      ap_publication/schemas/applications/ap_gizmo/ap_gizmo_arm.exp
      ap_publication/schemas/applications/ap_gizmo/ap_gizmo_mim.exp
      ap_publication/schemas/modules/gizmo/arm.exp
      ap_publication/schemas/resources/widget_schema/widget_schema.exp
    ].map { |path| File.join(fixtures, path) }
  end

  def repository
    Expressir::Express::Parser.from_files(schema_paths)
  end

  def call_action(method_name, args = {})
    input = File.join(@dir, "input.yml")
    File.write(input, <<~YAML)
      schema_version: "1"
      id: express-projection-action
      data_sources: []
    YAML
    loader = NextGraph::GraphConfigLoader.new([input])
    processor = loader.processors["expressir"]
    method = processor.method(method_name)
    process = NextGraph::GraphProcess.new(
      id: "project", processor: processor, method: method,
      input: NextGraph::GraphRecord.from("collection" => "source"),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: "projection",
    )
    workspace = NextGraph::GraphWorkspace.new(
      sample: @dir, source_root: @dir, out_root: @dir,
    )
    collection = NextGraph::GraphModel.new(
      id: "source", kind: "express:collection@1", content: repository,
    )
    ports = NextGraph::GraphPortValues.new("collection" => collection)
    method.action.new(process, ports, workspace).call
  end

  def relative_files(model)
    model.children.map { |child| child.attributes["relative_path"] }.sort
  end

  describe NextGraph::ExpressirOwl do
    it "writes one Turtle ontology per schema under its category directory" do
      model = call_action("owl", "urn" => urn)

      expect(model.kind).to eq("express:owl-ontology@1")
      expect(model.root).to end_with("/targets/projection/owl")
      expect(relative_files(model)).to eq(
        %w[
          applications/ap_gizmo_arm.ttl
          applications/ap_gizmo_mim.ttl
          modules/gizmo_arm.ttl
          resources/widget_schema.ttl
        ],
      )
      content = File.read(File.join(model.root, "modules/gizmo_arm.ttl"))
      expect(content).to include("#{urn}:tech:gizmo_arm.gizmo")
      expect(content).to include("owl:Class")
      expect(content).not_to include("_:")
    end

    it "writes the corpus ontology importing every schema ontology" do
      model = call_action("owl", "urn" => urn, "corpus" => true)

      expect(model.children.length).to eq(5)
      corpus = File.read(File.join(model.root, "corpus.ttl"))
      expect(corpus).to include("owl:imports")
      expect(corpus).to include("#{urn}:tech:ap_gizmo_mim.ap_gizmo_mapping")
      expect(File.file?(File.join(model.root, "corpus.ttl"))).to be(true)
    end

    it "raises GraphActionError without a urn" do
      expect { call_action("owl") }
        .to raise_error(NextGraph::GraphActionError, /urn is required/)
    end
  end

  describe NextGraph::ExpressirJsonschema do
    it "writes one JSON Schema document per schema under its category directory" do
      model = call_action("jsonschema", "urn" => urn)

      expect(model.kind).to eq("express:jsonschema-set@1")
      expect(model.root).to end_with("/targets/projection/jsonschema")
      expect(relative_files(model)).to eq(
        %w[
          applications/ap_gizmo_arm.jsonschema.json
          applications/ap_gizmo_mim.jsonschema.json
          modules/gizmo_arm.jsonschema.json
          resources/widget_schema.jsonschema.json
        ],
      )
      exported = File.read(
        File.join(model.root, "modules/gizmo_arm.jsonschema.json"),
      )
      golden = File.read(
        File.join(fixtures, "jsonschema", "ap_publication",
                  "gizmo_arm.jsonschema.json"),
      )
      expect(exported).to eq(golden)
    end

    it "writes one combined corpus document with corpus" do
      model = call_action("jsonschema", "urn" => urn, "corpus" => true)

      expect(relative_files(model)).to eq(["corpus.jsonschema.json"])
      corpus = JSON.parse(
        File.read(File.join(model.root, "corpus.jsonschema.json")),
      )
      expect(corpus["$id"]).to eq("#{urn}:tech")
      expect(corpus.dig("$defs", "ap_gizmo_mim", "$defs", "ap_gizmo_mapping",
                        "allOf", 0, "$ref"))
        .to eq("#{urn}:tech:ap_gizmo_arm#/$defs/ap_gizmo")
    end

    it "defaults the URN base when urn is omitted" do
      model = call_action("jsonschema")

      document = JSON.parse(
        File.read(File.join(model.root,
                            "resources/widget_schema.jsonschema.json")),
      )
      expect(document["$id"]).to eq("urn:suma:tech:widget_schema")
    end
  end
end
