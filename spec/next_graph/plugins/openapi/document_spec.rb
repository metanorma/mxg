# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::Plugins::Openapi::Document do
  let(:fixtures) { File.expand_path("fixtures", __dir__) }
  let(:fixture) { File.join(fixtures, "ogcapi-features-1-oas31.yaml") }

  it "parses an OpenAPI source string into the lutaml-openapi model" do
    document = described_class.parse(<<~YAML)
      openapi: 3.1.0
      info:
        title: Inline
    YAML

    expect(document).to be_a(Lutaml::Openapi::Document)
    expect(document.openapi).to eq("3.1.0")
    expect(document.info["title"]).to eq("Inline")
  end

  it "loads a document relative to the base directory" do
    document = described_class.load("ogcapi-features-1-oas31.yaml",
                                     base_dir: fixtures)
    expect(document).to be_a(Lutaml::Openapi::Document)
    expect(document.openapi).to eq("3.1.1")
    expect(document.schemas).not_to be_empty
  end

  it "loads a document from an absolute path" do
    document = described_class.load(fixture)
    expect(document.openapi).to eq("3.1.1")
  end

  it "reports lutaml-openapi as available in this bundle" do
    expect(described_class.available?).to be(true)
  end
end

RSpec.describe NextGraph::Plugins::Openapi do
  let(:fixtures) { File.expand_path("fixtures", __dir__) }

  it "declares its plugin identity" do
    plugin = described_class.new
    expect(plugin.name).to eq("openapi")
    expect(plugin.provides_processor?("openapi")).to be(true)
  end

  it "exposes parse_document and load_document for model actions" do
    plugin = described_class.new
    document = plugin.parse_document("ogcapi-features-1-oas31.yaml",
                                     base_dir: fixtures)
    expect(document).to be_a(Lutaml::Openapi::Document)
    expect(document.openapi).to eq("3.1.1")

    loaded = plugin.load_document(File.join(fixtures,
                                            "ogcapi-features-1-oas31.yaml"))
    expect(loaded).to be_a(Lutaml::Openapi::Document)
  end

  it "reports dependency availability" do
    expect(described_class.new.available?).to be(true)
  end
end
