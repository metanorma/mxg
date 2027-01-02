# frozen_string_literal: true

require "spec_helper"
require "expressir"
require "fileutils"
require "tmpdir"

RSpec.describe "OutputModel → serializer registry (#28)" do
  let(:collection) { Metanorma::Document::Collection }

  after { NextGraph::OutputModels::SerializerRegistry.reset! }

  def collection_node(id:, kind:, title:, canonical:, edition: "4.10.0",
                      locale: "en", stage: "in-force", amendment: nil,
                      script: "Latn", direction: "ltr")
    collection::InformationNode.new(
      id: id, kind: kind, title: title,
      identity: collection::Identity.new(
        canonical: canonical, content_hash: "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: edition, locale: locale, language: locale, script: script,
        stage: stage, amendment: amendment, direction: direction,
      ),
      metadata: {},
    )
  end

  def relation(type, from, to, order: 1, role: nil)
    collection::Relation.new(type: type, from: from, to: to, order: order,
                             role: role)
  end

  def schema_repository
    dir = Dir.mktmpdir("mxg-schema-payload")
    path = File.join(dir, "test_schema.exp")
    File.write(path, <<~EXPRESS)
      SCHEMA test_schema;
      ENTITY foo;
        name : STRING;
      END_ENTITY;
      END_SCHEMA;
    EXPRESS
    repo = Expressir::Express::Parser.from_files([path])
    [dir, repo]
  end

  it "registers SiteModel serializers for SPA data and static output" do
    site_model = Metanorma::Document::SiteModel.new
    registrations = NextGraph::OutputModels.serializers_for("SiteModel")
    expect(registrations.map(&:format)).to contain_exactly("site-spa", "site-static")
    expect(NextGraph::OutputModels.serializer_for("SiteModel", "site-spa").name)
      .to eq("Metanorma::Document::SiteModel::SpaSerializer")
    expect(NextGraph::OutputModels.serializer_for("SiteModel", "site-static").name)
      .to eq("Metanorma::Document::SiteModel::StaticSerializer")
    expect(NextGraph::OutputModels.serializer_for(site_model, "site-spa").name)
      .to eq("Metanorma::Document::SiteModel::SpaSerializer")

    spa = NextGraph::OutputModels.build_serializer("SiteModel", "site-spa",
                                                   model: site_model)
    static = NextGraph::OutputModels.build_serializer(site_model, format: "site-static")
    expect(spa).to be_a(Metanorma::Document::SiteModel::SpaSerializer)
    expect(static).to be_a(Metanorma::Document::SiteModel::StaticSerializer)
  end

  it "covers the publication PDF model and wires serializer options" do
    site_model = Metanorma::Document::SiteModel.new
    registration = NextGraph::OutputModels.serializer_for("PublicationModel", "pdf")
    expect(registration.name)
      .to eq("Metanorma::Document::SiteModel::PdfSerializer")
    expect(NextGraph::OutputModels.lookup("PublicationModel").serializers)
      .to include("Metanorma::Document::SiteModel::PdfSerializer")

    pdf = NextGraph::OutputModels.build_serializer(
      "PublicationModel", "pdf", model: site_model,
      stylesheet: "/tmp/publication.xsl"
    )
    expect(pdf).to be_a(Metanorma::Document::SiteModel::PdfSerializer)
    expect(pdf.stylesheet).to eq("/tmp/publication.xsl")

    kind = NextGraph::ArtifactKinds.lookup("pdf")
    expect(kind.build_serializer(site_model)).to be_a(
      Metanorma::Document::SiteModel::PdfSerializer
    )
  end

  it "renders schema payloads from a real Expressir repository" do
    dir, repository = schema_repository
    begin
      registration = NextGraph::OutputModels.serializer_for(
        "SchemaPayloadModel", "schema-payloads"
      )
      expect(registration.name)
        .to eq("NextGraph::OutputModels::SchemaPayloadSerializer")
      expect(NextGraph::OutputModels.lookup("SchemaPayloadModel").serializers)
        .to include("NextGraph::OutputModels::SchemaPayloadSerializer")

      kind = NextGraph::ArtifactKinds.lookup("schema-payloads")
      serializer = kind.build_serializer(repository)
      expect(serializer).to be_a(NextGraph::OutputModels::SchemaPayloadSerializer)
      result = kind.emit(repository)
      expect(result).to be_a(NextGraph::OutputModels::EmitResult)
      expect(result).to be_valid
      expect(result.paths).to eq(["test_schema.exp"])
      content = result.files.first.content
      expect(content).to include("SCHEMA test_schema;")
      expect(content).to include("ENTITY foo;")
      expect(result.files.first.media_type)
        .to eq(NextGraph::OutputModels::SchemaPayloadSerializer::MEDIA_TYPE)
    ensure
      FileUtils.remove_entry(dir)
    end
  end

  it "renders one projection definition emitting several artifact kinds" do
    graph = collection::Graph.new(
      nodes: [
        collection_node(id: "section-100-en", kind: "section",
                        title: "Section 100", canonical: "urn:demo#section:100"),
        collection_node(id: "section-100-fr", kind: "section",
                        title: "Section 100 (fr)", canonical: "urn:demo#section:100",
                        locale: "fr"),
      ],
      relations: [],
      metadata: { "collection" => "demo" },
    )
    definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
      schema_version: "1"
      name: demo-pages
      parameters:
        - {name: edition, type: variant, default: "4.10.0"}
      select:
        kind: section
      emit:
        - kind: site-spa
          destination: _site
          path_template: "{slug}.html"
        - kind: site-static
          destination: _site_static
          path_template: "{slug}.html"
        - kind: pdf
          destination: edition
          layout: grouped
          path_template: "{slug}.pdf"
    YAML
    result = NextGraph::Projection::Evaluator.new(
      definition: definition, graph: graph,
    ).evaluate
    expect(result.valid?).to be(true)
    model = result.output_model
    expect(model.emissions.map(&:kind)).to eq(%w[site-spa site-static pdf])
    entry_ids = model.entries.map(&:id)
    expect(entry_ids).to contain_exactly("section-100-en", "section-100-fr")
    model.emissions.each do |emission|
      expect(emission.entry_ids).to eq(entry_ids)
      registration = NextGraph::OutputModels::SerializerRegistry
                     .for_artifact_kind(emission.kind)
      expect(registration).not_to be_nil,
                                  "no serializer registered for #{emission.kind}"
    end

    payload = NextGraph::OutputModels.emit(
      "ProjectionOutputModel", "projection", model: model
    )
    expect(payload).to be_a(NextGraph::OutputModels::EmitResult)
    expect(payload.paths).to include("output-model.json", "routes.jsonl")
    expect(payload.paths).to include("site-pages/section-100-en.html")
    expect(payload.paths).to include("site-pages/section-100-fr.html")
    routes = payload.file("routes.jsonl").content.lines.map { |line| JSON.parse(line) }
    expect(routes.map { |route| route["emission"] })
      .to contain_exactly("site-spa", "site-spa", "site-static",
                          "site-static", "pdf", "pdf")
    expect(routes.map { |route| route["entry_id"] }.uniq)
      .to contain_exactly("section-100-en", "section-100-fr")
  end

  it "renders vocabulary payloads from a real Glossarist concept set" do
    fixtures = File.expand_path("fixtures/plugins/glossarist", __dir__)
    set = NextGraph::Plugins.plugin("glossarist").concept_set(fixtures)
    kind = NextGraph::ArtifactKinds.lookup("vocabulary")
    expect(kind.build_serializer(set))
      .to be_a(NextGraph::OutputModels::VocabularySerializer)
    result = kind.emit(set)
    expect(result).to be_a(NextGraph::OutputModels::EmitResult)
    expect(result).to be_valid
    expect(result.files.size).to eq(2)
    expect(result.paths).to all(end_with(".yaml"))
    expect(result.files.first.content).to include("identifier:")
  end

  it "renders the collection graph OutputModel as JSON" do
    graph = collection::Graph.new(
      nodes: [
        collection_node(id: "section-100-en", kind: "section",
                        title: "Section 100", canonical: "urn:demo#section:100"),
      ],
      relations: [],
      metadata: { "collection" => "demo" },
    )
    kind = NextGraph::ArtifactKinds.lookup("collection-graph")
    expect(kind.build_serializer(graph))
      .to be_a(NextGraph::OutputModels::CollectionGraphSerializer)
    result = kind.emit(graph)
    expect(result.paths).to eq(["collection-graph.json"])
    parsed = JSON.parse(result.files.first.content)
    expect(parsed["nodes"].first["id"]).to eq("section-100-en")
  end

  it "resolves every catalogue serializer and artifact kind through the registry" do
    NextGraph::OutputModels.all.each do |definition|
      definition.serializers.each do |serializer_name|
        expect(NextGraph::OutputModels::SerializerRegistry.lookup(serializer_name))
          .not_to be_nil,
                      "#{definition.name} serializer #{serializer_name} is not registered"
      end
    end
    %w[site-spa site-static pdf schema-payloads projection diagnostics vocabulary
       collection-graph document-xml].each do |name|
      registration = NextGraph::OutputModels::SerializerRegistry
                     .for_artifact_kind(name)
      expect(registration).not_to be_nil,
                                  "artifact kind #{name} has no serializer registration"
    end
  end

  it "adds an OutputModel serializer binding by registration" do
    serializer_class = Class.new do
      attr_reader :model, :asset_files

      def initialize(model, asset_files: {}, **)
        @model = model
        @asset_files = asset_files
      end

      def emit
        NextGraph::OutputModels::EmitResult.new(
          files: [
            NextGraph::OutputModels::EmittedFile.new(
              path: "custom.txt", media_type: "text/plain",
              content: @model.name.to_s
            ),
          ]
        )
      end
    end
    NextGraph::OutputModels.register_serializer(
      name: "NextGraph::TestCustomSerializer",
      output_model: "ProjectionOutputModel",
      format: "test-custom",
      aliases: ["custom"],
      artifact_kinds: ["test-custom"],
      serializer: lambda do |model, **options|
        serializer_class.new(model, **options)
      end,
    )
    registration = NextGraph::OutputModels.serializer_for(
      "ProjectionOutputModel", "custom"
    )
    expect(registration.name).to eq("NextGraph::TestCustomSerializer")

    model = NextGraph::Projection::OutputModel.new(name: "demo")
    result = NextGraph::OutputModels.emit("ProjectionOutputModel", "test-custom",
                                          model: model)
    expect(result.files.first.content).to eq("demo")
  end
end
