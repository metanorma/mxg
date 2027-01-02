# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe "OutputModels catalogue and artifact-kind registry" do
  after { NextGraph::ArtifactKinds.reset! }

  it "declares the OutputModel catalogue with its serializers" do
    names = NextGraph::OutputModels.names
    expect(names).to include(
      "SiteModel", "PublicationModel", "DocumentModel", "CollectionGraphModel",
      "SchemaPayloadModel", "VocabularyModel", "DiagnosticsModel",
      "ProjectionOutputModel"
    )
    site = NextGraph::OutputModels.lookup("SiteModel")
    expect(site.covers_model_kind?("metanorma:site-spa@1")).to be(true)
    expect(site.covers_model_kind?("metanorma:site-static@1")).to be(true)
    expect(site.serializers).to include(
      "Metanorma::Document::SiteModel::SpaSerializer",
      "Metanorma::Document::SiteModel::StaticSerializer"
    )
    publication = NextGraph::OutputModels.lookup("PublicationModel")
    expect(publication.covers_model_kind?("file:metanorma+pdf")).to be(true)
    expect(NextGraph::OutputModels.lookup("DiagnosticsModel").serializers)
      .to include("NextGraph::GraphDiagnosticReport")
  end

  it "registers artifact kinds covering the site, PDF, document and payload outputs" do
    kinds = NextGraph::ArtifactKinds
    expect(kinds.names).to include(
      "site-spa", "site-static", "pdf", "document-html", "collection-graph",
      "schema-payloads", "vocabulary", "diagnostics"
    )
    kinds.all.each do |kind|
      expect(NextGraph::OutputModels.lookup(kind.output_model))
        .not_to be_nil, "#{kind.name} references unknown OutputModel #{kind.output_model}"
    end
    models_path = File.join(NextGraph::ROOT, "models.yml")
    registered_kinds = NextGraph::GraphKinds.load(models_path)
    kinds.all.each do |kind|
      next if kind.model_kind.nil?

      expect(registered_kinds.key?(kind.model_kind))
        .to be(true), "#{kind.name} model kind #{kind.model_kind} is not in models.yml"
    end
    expect(kinds.lookup("site-spa").profile_kind).to eq("site")
    expect(kinds.lookup("file:metanorma+pdf").name).to eq("pdf")
    expect(kinds.lookup_by_model_kind("metanorma:site-static@1").name).to eq("site-static")
  end

  it "builds the registered site serializers for a SiteModel" do
    model = Metanorma::Document::SiteModel.new
    spa = NextGraph::ArtifactKinds.lookup("site-spa").build_serializer(model)
    static = NextGraph::ArtifactKinds.lookup("site-static").build_serializer(model)
    expect(spa).to be_a(Metanorma::Document::SiteModel::SpaSerializer)
    expect(static).to be_a(Metanorma::Document::SiteModel::StaticSerializer)
  end

  it "adds an artifact kind by registration without engine changes" do
    serializer_class = Class.new do
      attr_reader :model, :asset_files

      def initialize(model, asset_files:)
        @model = model
        @asset_files = asset_files
      end

      def emit
        { "entries" => @model.entries.map(&:id), "assets" => @asset_files.keys }
      end
    end
    kind = NextGraph::ArtifactKind.new(
      name: "test-format",
      output_model: "ProjectionOutputModel",
      serializer_name: serializer_class.name,
      serializer: lambda do |model, asset_files|
        serializer_class.new(model, asset_files: asset_files)
      end,
    )
    NextGraph::ArtifactKinds.register(kind)
    entry = NextGraph::Projection::Entry.new(
      id: "e1", kind: "section", family: "document", address: "urn:e1",
      title: "Entry 1", variant: {}
    )
    model = NextGraph::Projection::OutputModel.new(name: "demo", entries: [entry])
    emitted = NextGraph::ArtifactKinds.lookup("test-format")
                                    .emit(model, asset_files: { "logo.svg" => "x" })
    expect(emitted).to eq("entries" => ["e1"], "assets" => ["logo.svg"])
  end

  it "streams the site-static artifact kind to disk without materializing file content" do
    kind = NextGraph::ArtifactKinds.lookup("site-static")
    expect(kind.streaming?).to be(true)
    expect(NextGraph::ArtifactKinds.lookup("site-spa").streaming?).to be(false)

    model = Metanorma::Document::SiteModel.new
    Dir.mktmpdir("mxg-site-stream") do |dir|
      streamed = kind.stream_write(model, dir, asset_files: {})
      emitted = kind.emit(model, asset_files: {})
      expect(streamed.valid?).to be(true)
      expect(streamed.paths).to eq(emitted.paths)
      expect(streamed.files.map(&:content)).to all(be_nil)
      expect(emitted.files.map(&:content)).to all(be_a(String))
      emitted.files.each do |file|
        expect(File.binread(File.join(dir, file.path))).to eq(file.content.b)
      end
    end
  end
end
