# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::ExpressirSchemaDocuments do
  around do |example|
    Dir.mktmpdir("mxg-schema-documents") do |dir|
      @dir = dir
      example.run
    end
  end

  def manifest_path
    File.expand_path("../fixtures/schema_docs/schemas.yaml", __dir__)
  end

  def config_path
    @config_path ||= begin
      path = File.join(@dir, "input.yml")
      File.write(path, <<~YAML)
        schema_version: "1"
        id: schema-documents-spec
        data_sources: []
      YAML
      path
    end
  end

  def processor
    @processor ||= NextGraph::GraphConfigLoader.new([config_path])
      .processors["expressir"]
  end

  def call_method(name, inputs:, args: {}, output:)
    method = processor.method(name)
    process = NextGraph::GraphProcess.new(
      id: "step", processor: processor, method: method,
      input: NextGraph::GraphRecord.from(
        inputs.keys.to_h { |port| [port.to_s, port.to_s] },
      ),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: output,
    )
    ports = NextGraph::GraphPortValues.new(
      inputs.map { |port, model| [port.to_s, model] },
    )
    workspace = NextGraph::GraphWorkspace.new(
      sample: @dir, source_root: @dir, out_root: @dir,
    )
    method.action.new(process, ports, workspace).call
  end

  def collection
    @collection ||= begin
      manifest = NextGraph::GraphModel.new(
        id: "manifest", kind: "express:schema-manifest@1", path: manifest_path,
      )
      call_method("collection", inputs: { manifest: manifest }, output: "collection")
    end
  end

  def render_documents(args: {}, template: nil)
    inputs = { collection: collection }
    inputs[:template] = template if template
    call_method("schema-documents", inputs: inputs, args: args,
                                    output: "schema-docs")
  end

  def child(model, schema_id)
    model.children.find { |item| item.attributes["schema_id"] == schema_id }
  end

  describe "built-in plain template" do
    it "renders one adoc document per schema under schema_docs/<schema>/" do
      model = render_documents

      expect(File.basename(model.root)).to eq("schema_docs")
      expect(model.children.map { |item| item.attributes["relative_path"] })
        .to contain_exactly(
          "widget_schema/doc_widget_schema.adoc",
          "helper_schema/doc_helper_schema.adoc",
          "consumer_schema/doc_consumer_schema.adoc",
        )
      model.children.each do |item|
        expect(File.file?(item.path)).to be(true)
        expect(item.attributes["template"]).to eq("plain")
        expect(item.attributes["extensions"]).to eq("xml,html")
        expect(item.attributes["display_name"]).not_to be_empty
      end
      expect(model.attributes["profile"]).to eq("iso10303")
    end

    it "renders the listing with END_SCHEMA and the schema tagged remark" do
      model = render_documents
      widget = child(model, "widget_schema")

      aggregate_failures do
        expect(widget.content).to include("[source%unnumbered,subs=\"+macros\"]")
        expect(widget.content).to include("END_SCHEMA;")
        expect(widget.content).to include("This schema demonstrates the remark contract.")
        expect(widget.content).to include(":mn-output-extensions: xml,html")
        expect(widget.content).to include("== widget_schema [[widget_schema_funds]]")
      end
    end

    it "emits schema-qualified anchors plus bare entity.attribute ids" do
      model = render_documents
      widget = child(model, "widget_schema")

      aggregate_failures do
        expect(widget.content).to include("[[widget_schema.widget]]")
        expect(widget.content).to include("[[widget_schema.widget.c]]")
        expect(widget.content).to include("[[widget.c]]")
        expect(widget.content).to include("[[widget_schema.colour.red]]")
        expect(widget.content).to include("[[colour.red]]")
      end
    end

    it "renders xrefs as live hyperlinks matching the anchors" do
      model = render_documents
      widget = child(model, "widget_schema")
      consumer = child(model, "consumer_schema")

      aggregate_failures do
        expect(widget.content).to include("<<widget_schema.widget.c,c>>")
        expect(widget.content).to include("<<widget_schema.colour.red,red>>")
        expect(consumer.content)
          .to include("link:../widget_schema/doc_widget_schema.html#widget_schema.widget[widget]")
        expect(consumer.content)
          .to include("link:../helper_schema/doc_helper_schema.html#helper_schema.status[status]")
      end
    end

    it "passes the anchor gate: every xref resolves in its anchor block" do
      model = render_documents
      model.children.each do |item|
        expect(NextGraph::SchemaAnchorValidator.validate_adoc(item.content).map(&:to_s))
          .to eq([])
      end
    end

    it "writes the schema_<schema>.yaml config beside each document" do
      model = render_documents
      widget = child(model, "widget_schema")
      config = File.join(File.dirname(widget.path), "schema_widget_schema.yaml")

      expect(File.file?(config)).to be(true)
      manifest = Expressir::SchemaManifest.from_file(config)
      expect(manifest.schemas.map(&:id)).to eq(["widget_schema"])
    end

    it "provides the schema anchors and needs the schema references" do
      model = render_documents
      widget = child(model, "widget_schema")
      anchor_ids = widget.provides.map { |provide| provide.reference.id }

      expect(anchor_ids).to include("widget_schema", "widget", "widget.c",
                                    "colour", "colour.red")
      expect(widget.needs.map { |need| need.reference.id })
        .to include("colour", "colour.red")
    end
  end

  describe "built-in document template" do
    it "renders XML-only documents for schemas-only entries" do
      model = render_documents(args: { "template_type" => "document" })
      widget = child(model, "widget_schema")

      aggregate_failures do
        expect(widget.attributes["template"]).to eq("document")
        expect(widget.attributes["extensions"]).to eq("xml")
        expect(widget.content).to include(":mn-output-extensions: xml\n")
        expect(widget.content).not_to include("xml,html")
      end
    end
  end

  describe "profile selection" do
    it "drives the schema display name and category of the documents" do
      iso = child(render_documents(args: { "profile" => "iso10303" }),
                  "widget_schema")
      generic = child(render_documents(args: { "profile" => "generic" }),
                      "widget_schema")

      expect(iso.attributes["display_name"]).to eq("Widget")
      expect(generic.attributes["display_name"]).to eq("Widget Schema")
    end
  end

  describe "Liquid template input" do
    it "renders through the bound template with both anchor forms exposed" do
      template_path = File.join(@dir, "schema.adoc.liquid")
      File.write(template_path, <<~LIQUID)
        = {{ schema_id }}
        :bare: true
        :mn-output-extensions: xml,html

        [[{{ schema_id }}]]
        [%unnumbered,type=express]
        == {{ schema_id }} [[{{ schema_id }}_funds]]{% for anchor in anchors %}[[{{ anchor }}]]{% endfor %}
      LIQUID
      template = NextGraph::GraphModel.new(
        id: "template", kind: "file:liquid+adoc", path: template_path,
      )

      model = render_documents(template: template)
      widget = child(model, "widget_schema")

      expect(widget.attributes["template"]).to eq("liquid")
      expect(widget.content).to include("== widget_schema [[widget_schema_funds]]")
      expect(widget.content).to include("[[widget.c]]")
      expect(widget.content).to include("[[widget_schema.widget.c]]")
    end
  end

  describe "anchor gate" do
    it "rejects a rendered document with a dead cross-reference" do
      template_path = File.join(@dir, "broken.adoc.liquid")
      File.write(template_path, <<~LIQUID)
        = {{ schema_id }}
        :bare: true
        :mn-output-extensions: xml,html

        [[{{ schema_id }}]]
        SEE <<missing.anchor,x>>
      LIQUID
      template = NextGraph::GraphModel.new(
        id: "template", kind: "file:liquid+adoc", path: template_path,
      )

      expect { render_documents(template: template) }
        .to raise_error(NextGraph::GraphActionError, /dead anchors/)
    end
  end

  describe "unknown template" do
    it "raises on an unknown template type" do
      expect { render_documents(args: { "template_type" => "fancy" }) }
        .to raise_error(NextGraph::GraphConfigError,
                        /unknown schema template "fancy"/)
    end
  end
end
