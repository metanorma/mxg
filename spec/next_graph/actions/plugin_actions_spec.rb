# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe "plugin processor actions" do
  def fixtures_path
    @fixtures_path ||= File.expand_path("../fixtures/plugins", __dir__)
  end

  # The action adapters call the LutaML family's public load_model and
  # render_data API; skip the examples if that API is missing.
  def skip_without_lutaml(*names)
    plugin = NextGraph::Plugins.plugin("lutaml")
    return if names.all? { |name| plugin.methods.include?(name) }

    skip "lutaml plugin API missing: #{names.join(', ')}"
  end

  around do |example|
    Dir.mktmpdir("mxg-plugin-actions") do |dir|
      @dir = dir
      example.run
    end
  end

  def config_path
    @config_path ||= begin
      path = File.join(@dir, "input.yml")
      File.write(path, <<~YAML)
        schema_version: "1"
        id: plugin-actions
        data_sources: []
      YAML
      path
    end
  end

  def source(file, kind, id: "source")
    NextGraph::GraphModel.new(
      id: id, kind: kind, path: File.join(fixtures_path, file),
    )
  end

  def root_source(root, kind, id: "source")
    NextGraph::GraphModel.new(
      id: id, kind: kind, root: File.join(fixtures_path, root),
    )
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

  describe NextGraph::LutamlExpress do
    before { skip_without_lutaml(:load_model) }

    it "parses an EXPRESS schema into the schema model" do
      model = call_action("lutaml", "express",
                          { source: source("mini.exp", "file:exp") })

      expect(model.kind).to eq("express:schema@1")
      expect(model.content).to be_a(Expressir::Model::Declarations::Schema)
      expect(model.content.id).to eq("mini_schema")
      expect(model.content.entities.map(&:id)).to eq(["person"])
      expect(model.path).to eq(File.join(fixtures_path, "mini.exp"))
    end
  end

  describe NextGraph::LutamlDiagram do
    before { skip_without_lutaml(:load_model) }

    it "parses a LutaML diagram into the LutaML document model" do
      model = call_action("lutaml", "diagram",
                          { source: source("mini.lutaml", "file:lml") })

      expect(model.kind).to eq("lml:document@2")
      expect(model.content).to be_a(Lutaml::Lml::Document)
      expect(model.content.name).to eq("MyView")
      expect(model.content.title).to eq("my diagram")
      expect(model.content.caption).to eq("my diagram")
      expect(model.content.classes.size).to eq(1)
      expect(model.path).to eq(File.join(fixtures_path, "mini.lutaml"))
    end
  end

  describe NextGraph::LutamlEaXmi do
    before { skip_without_lutaml(:load_model) }

    it "parses an EA XMI export into the UML document model" do
      model = call_action("lutaml", "ea-xmi",
                          { source: source("mini.xmi", "file:xmi") })

      expect(model.kind).to eq("uml:model@2")
      expect(model.content).to be_a(Lutaml::Uml::Document)
      expect(model.content.name).to eq("EA_Model")
      expect(model.content.packages.first.name).to eq("Demo package")
      expect(model.path).to eq(File.join(fixtures_path, "mini.xmi"))
    end
  end

  describe NextGraph::LutamlEaUml do
    before { skip_without_lutaml(:load_model) }

    it "parses an EA XMI model into the UML document model" do
      model = call_action("lutaml", "ea-uml",
                          { source: source("mini.xmi", "file:xmi") })

      expect(model.kind).to eq("uml:model@2")
      expect(model.content).to be_a(Lutaml::Uml::Document)
      expect(model.content.name).to eq("EA_Model")
      expect(model.content.packages.first.name).to eq("Demo package")
    end
  end

  describe NextGraph::LutamlGmlDictionary do
    before { skip_without_lutaml(:load_model) }

    it "parses a GML dictionary into the dictionary model" do
      model = call_action("lutaml", "gml-dictionary",
                          { source: source("mini.gml", "file:gml") })

      expect(model.kind).to eq("gml:dictionary@3.2")
      expect(model.content).to be_a(Ogc::Gml::Dictionary)
      expect(model.content.name).to eq(["DemoDictionary"])
      expect(model.content.dictionary_entry.map do |entry|
        entry.definition.description
      end).to eq(["First code", "Second code"])
      expect(model.path).to eq(File.join(fixtures_path, "mini.gml"))
    end
  end

  describe NextGraph::LutamlXsd do
    before { skip_without_lutaml(:load_model) }

    it "parses an XML Schema into the XSD schema model" do
      model = call_action("lutaml", "xsd",
                          { source: source("mini.xsd", "file:xsd") })

      expect(model.kind).to eq("xsd:schema@1.1")
      expect(model.content).to be_a(Lutaml::Xml::Schema::Xsd::Schema)
      expect(model.content.element.map(&:name)).to eq(["person"])
      expect(model.content.complex_type.map(&:name)).to eq(["Person"])
      expect(model.content.target_namespace).to eq("https://example.com/demo")
    end
  end

  describe NextGraph::LutamlJsonschema do
    before { skip_without_lutaml(:load_model) }

    it "parses a JSON Schema into the schema model" do
      model = call_action("lutaml", "jsonschema",
                          { source: source("mini.schema.json", "file:json") })

      expect(model.kind).to eq("jsonschema:dialect@2020-12")
      expect(model.content).to be_a(Lutaml::Jsonschema::Schema)
      expect(model.content.title).to eq("Person")
      expect(model.content.type).to eq("object")
      expect(model.content.property_entries.map(&:name)).to eq(["name"])
    end
  end

  describe NextGraph::LutamlData do
    before { skip_without_lutaml(:render_data) }

    def data_inputs(definitions, instances)
      {
        definitions: source("data/#{definitions}",
                            definitions.end_with?(".xsd") ? "file:xsd" : "file:lml",
                            id: "definitions"),
        instances: source("data/#{instances}", "file:lml", id: "instances")
      }
    end

    it "renders LML instances through a Liquid template" do
      model = call_action(
        "lutaml", "data",
        data_inputs("widget_models.lml", "data_widgets.lml"),
        args: { "template" => File.join(fixtures_path, "data/widgets.liquid"),
                "context" => "store" },
      )

      expect(model.kind).to eq("file:metanorma+adoc")
      expect(model.content).to eq("W1:Gear;W2:Spring;\n")
      expect(File.basename(model.path)).to eq("data_widgets.adoc")
      expect(File.read(model.path)).to eq(model.content)
    end

    it "renders YAML instances through a Liquid template" do
      model = call_action(
        "lutaml", "data",
        data_inputs("widget_models.lml", "data_widgets.yaml"),
        args: { "template" => File.join(fixtures_path, "data/widgets_yaml.liquid"),
                "context" => "store" },
      )

      expect(model.content).to eq("W1:Gear;W2:Spring;\n")
    end

    it "renders JSON instances through a Liquid template" do
      model = call_action(
        "lutaml", "data",
        data_inputs("widget_models.lml", "data_widgets.json"),
        args: { "template" => File.join(fixtures_path, "data/widgets_yaml.liquid"),
                "context" => "store" },
      )

      expect(model.content).to eq("W1:Gear;W2:Spring;\n")
    end

    it "binds XML instances against an XSD definition" do
      model = call_action(
        "lutaml", "data",
        {
          definitions: source("data/catalogue.xsd", "file:xsd", id: "definitions"),
          instances: source("data/catalogue.xml", "file:xml", id: "instances"),
        },
        args: { "template" => File.join(fixtures_path, "data/catalogue.liquid"),
                "context" => "store" },
      )

      expect(model.content).to eq("W1:Gear;W2:Spring;\n")
    end

    it "exposes the data under the default lutaml_data context" do
      model = call_action(
        "lutaml", "data",
        {
          definitions: source("data/catalogue.xsd", "file:xsd", id: "definitions"),
          instances: source("data/catalogue.xml", "file:xml", id: "instances"),
        },
        args: { "template" => File.join(fixtures_path, "data/catalogue_default.liquid") },
      )

      expect(model.content).to eq("W1:Gear;W2:Spring;\n")
    end

    it "writes markdown when format is md" do
      model = call_action(
        "lutaml", "data",
        data_inputs("widget_models.lml", "data_widgets.lml"),
        args: { "template" => File.join(fixtures_path, "data/widgets.liquid"),
                "context" => "store", "format" => "md" },
      )

      expect(model.kind).to eq("file:md")
      expect(File.basename(model.path)).to eq("data_widgets.md")
    end

    it "rejects an XSD definition with a non-XML instance" do
      expect do
        call_action(
          "lutaml", "data",
          {
            definitions: source("data/catalogue.xsd", "file:xsd", id: "definitions"),
            instances: source("data/data_widgets.json", "file:json", id: "instances"),
          },
          args: { "template" => File.join(fixtures_path, "data/catalogue.liquid") },
        )
      end.to raise_error(NextGraph::GraphActionError,
                         /XSD definitions require an XML instance file/)
    end

    it "requires the template arg" do
      expect do
        call_action(
          "lutaml", "data",
          data_inputs("widget_models.lml", "data_widgets.lml"),
        )
      end.to raise_error(NextGraph::GraphActionError, /no template arg/)
    end
  end

  describe NextGraph::OpenapiDocument do
    it "reads an OpenAPI document into the OpenAPI model" do
      model = call_action("openapi", "document",
                          { source: source("openapi.yaml", "file:yaml") })

      expect(model.kind).to eq("openapi:document@3.1")
      expect(model.content).to be_a(Lutaml::Openapi::Document)
      expect(model.content.openapi).to eq("3.1.0")
      expect(model.content.info["title"]).to eq("Demo API")
      expect(model.content.paths.keys).to eq(["/things"])
      expect(model.path).to eq(File.join(fixtures_path, "openapi.yaml"))
    end
  end

  describe NextGraph::AsyncapiDocument do
    it "reads an AsyncAPI document into the AsyncAPI model" do
      begin
        require "lutaml/asyncapi"
      rescue LoadError
        skip "lutaml-asyncapi is not in the active bundle; " \
             "run with the plugin scratch bundle"
      end

      model = call_action("asyncapi", "document",
                          { source: source("asyncapi.yaml", "file:yaml") })

      expect(model.kind).to eq("asyncapi:document@3")
      expect(model.content).to be_a(Lutaml::Asyncapi::Document)
      expect(model.content.asyncapi).to eq("3.0.0")
      expect(model.content.info["title"]).to eq("Demo AsyncAPI")
      expect(model.content.dialect).to eq("3.x")
      expect(model.path).to eq(File.join(fixtures_path, "asyncapi.yaml"))
    end
  end

  describe NextGraph::GlossaristConcepts do
    it "loads a concept root into a Glossarist concept set" do
      model = call_action(
        "glossarist", "concepts",
        { concepts: root_source("glossarist", "glossarist:managed-concept@3") },
      )

      expect(model.kind).to eq("glossarist:concept-set@1")
      expect(model.content).to be_a(Glossarist::ConceptSet)
      expect(model.content.concepts.map { |concept| concept.data.id })
        .to eq(["1.1", "1.2"])
      expect(model.content.concepts.map(&:default_designation))
        .to eq(["alpha", "beta"])
      expect(model.root).to eq(File.join(fixtures_path, "glossarist"))
    end

    it "loads a single concept file into a concept set" do
      model = call_action(
        "glossarist", "concepts",
        { concepts: source("glossarist/concept-alpha.yaml",
                           "glossarist:managed-concept@3") },
      )

      expect(model.content).to be_a(Glossarist::ConceptSet)
      expect(model.content.concepts.map { |concept| concept.data.id })
        .to eq(["1.1"])
      expect(model.path).to eq(File.join(fixtures_path, "glossarist/concept-alpha.yaml"))
    end

    it "converts a legacy V1 concept with scalar citation refs to a managed concept" do
      model = call_action(
        "glossarist", "concepts",
        { concepts: source("glossarist_legacy/concept-source.yaml",
                           "glossarist:managed-concept@3") },
      )

      concept = model.content.concepts.first
      expect(concept).to be_a(Glossarist::ManagedConcept)
      expect(concept.data.id).to eq("3.1.1.277")
      expect(concept.default_designation).to eq("example")
      citation = concept.localizations.fetch("eng").sources.first.origin
      expect(citation.label).to eq("ISO/IEC 12785-1:2009")
      expect(citation.locality.reference_from).to eq("3.23")
    end
  end

  describe NextGraph::PlantumlDiagram do
    it "renders a PlantUML diagram to a figure model and SVG file" do
      model = call_action(
        "plantuml", "diagram",
        { diagram: source("diagram.puml", "plantuml:diagram@1") },
      )

      expect(model.kind).to eq("metanorma:figure@1")
      expect(model.content)
        .to be_a(Metanorma::Document::Components::AncillaryBlocks::FigureBlock)
      expect(model.content.image.type).to eq("image/svg+xml")
      expect(model.content.image.filename).to eq("diagram.svg")
      expect(File.basename(model.path)).to eq("diagram.svg")
      expect(File.file?(model.path)).to be(true)
      expect(File.read(model.path)).to include("<svg")
    end
  end

  describe NextGraph::EtassiaRender do
    it "renders a Mermaid diagram source to an SVG figure" do
      begin
        require "etassia"
      rescue LoadError
        skip "etassia is not in the active bundle; " \
             "run with the plugin scratch bundle"
      end

      model = call_action(
        "etassia", "render",
        { diagram: source("diagram.mmd", "mermaid:diagram@1") },
      )

      expect(model.kind).to eq("metanorma:figure@1")
      expect(model.content)
        .to be_a(Metanorma::Document::Components::AncillaryBlocks::FigureBlock)
      expect(model.content.image.type).to eq("image/svg+xml")
      expect(model.content.image.filename).to eq("diagram.svg")
      expect(File.basename(model.path)).to eq("diagram.svg")
      expect(File.read(model.path)).to include("<svg")
    end

    it "renders a PlantUML diagram source to an SVG figure" do
      begin
        require "etassia"
      rescue LoadError
        skip "etassia is not in the active bundle; " \
             "run with the plugin scratch bundle"
      end

      model = call_action(
        "etassia", "render",
        { diagram: source("diagram.puml", "plantuml:diagram@1") },
      )

      expect(model.kind).to eq("metanorma:figure@1")
      expect(model.content.image.type).to eq("image/svg+xml")
      expect(File.read(model.path)).to include("<svg")
    end
  end
end
