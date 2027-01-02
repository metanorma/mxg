# frozen_string_literal: true

require "spec_helper"
require_relative "spec_support"

RSpec.describe NextGraph::Plugins::Asyncapi::Document do
  let(:fixtures) { File.expand_path("fixtures", __dir__) }

  before do
    skip AsyncapiSpecSupport::SKIP_REASON unless
      AsyncapiSpecSupport::AVAILABLE
  end

  it "parses an AsyncAPI source string into the lutaml-asyncapi model" do
    document = described_class.parse(<<~YAML)
      asyncapi: 3.1.0
      info:
        title: Inline
    YAML

    expect(document).to be_a(Lutaml::Asyncapi::Document)
    expect(document.asyncapi).to eq("3.1.0")
    expect(document.info["title"]).to eq("Inline")
  end

  it "loads a document relative to the base directory" do
    document = described_class.load("simple-asyncapi.yml",
                                     base_dir: fixtures)
    expect(document).to be_a(Lutaml::Asyncapi::Document)
    expect(document.asyncapi).to eq("3.1.0")
  end

  it "loads a document from an absolute path" do
    document = described_class.load(File.join(fixtures, "simple-asyncapi.yml"))
    expect(document.asyncapi).to eq("3.1.0")
  end

  it "reports lutaml-asyncapi as available" do
    expect(described_class.available?).to be(true)
  end
end

RSpec.describe NextGraph::Plugins::Asyncapi do
  let(:fixtures) { File.expand_path("fixtures", __dir__) }

  it "declares its plugin identity" do
    plugin = described_class.new
    expect(plugin.name).to eq("asyncapi")
    expect(plugin.provides_processor?("asyncapi")).to be(true)
  end

  it "exposes parse_document and load_document for model actions" do
    skip AsyncapiSpecSupport::SKIP_REASON unless
      AsyncapiSpecSupport::AVAILABLE

    plugin = described_class.new
    document = plugin.parse_document("simple-asyncapi.yml",
                                     base_dir: fixtures)
    expect(document).to be_a(Lutaml::Asyncapi::Document)
    expect(document.asyncapi).to eq("3.1.0")

    loaded = plugin.load_document(File.join(fixtures, "simple-asyncapi.yml"))
    expect(loaded).to be_a(Lutaml::Asyncapi::Document)
  end

  it "reports dependency availability" do
    expect(described_class.new.available?)
      .to eq(AsyncapiSpecSupport::AVAILABLE)
  end
end
