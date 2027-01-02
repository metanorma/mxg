# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "expressir"

RSpec.describe NextGraph::SchemaCache do
  let(:temp_dir) { Dir.mktmpdir("mxg-schema-cache") }
  let(:cache_dir) { File.join(temp_dir, "cache") }
  let(:cache) { described_class.new(cache_dir) }
  let(:fixture) { File.expand_path("fixtures/plugins/mini.exp", __dir__) }
  let(:source) { File.read(fixture, encoding: "UTF-8") }

  after { FileUtils.remove_entry(temp_dir) }

  describe "generated output" do
    it "round-trips stored output" do
      cache.store("SRC", annotations: false, content: "PLAIN")
      expect(cache.fetch("SRC", annotations: false)).to eq("PLAIN")
    end

    it "misses for content never stored" do
      expect(cache.fetch("SRC", annotations: false)).to be_nil
    end

    it "invalidates when the source changes" do
      cache.store("SRC-A", annotations: false, content: "PLAIN")
      expect(cache.fetch("SRC-B", annotations: false)).to be_nil
    end

    it "keeps the plain output distinct from the annotated output" do
      cache.store("SRC", annotations: false, content: "PLAIN")
      cache.store("SRC", annotations: true, content: "ANNOTATED")
      expect(cache.fetch("SRC", annotations: false)).to eq("PLAIN")
      expect(cache.fetch("SRC", annotations: true)).to eq("ANNOTATED")
    end

    it "keys on the Expressir version, so a toolchain change regenerates" do
      cache.store("SRC", annotations: false, content: "PLAIN")
      stub_const("Expressir::VERSION", "0.0.0-other")

      expect(described_class.new(cache_dir).fetch("SRC", annotations: false))
        .to be_nil
    end

    it "keys on the engine version, so an engine change regenerates" do
      cache.store("SRC", annotations: false, content: "PLAIN")
      stub_const("NextGraph::VERSION", "0.0.0-other")

      expect(described_class.new(cache_dir).fetch("SRC", annotations: false))
        .to be_nil
    end

    it "counts hits and misses" do
      expect(cache.fetch("SRC", annotations: false)).to be_nil
      cache.store("SRC", annotations: false, content: "PLAIN")
      expect(cache.fetch("SRC", annotations: false)).to eq("PLAIN")
      expect(cache.misses).to eq(1)
      expect(cache.hits).to eq(1)
    end

    it "leaves no partial temp files behind" do
      cache.store("SRC", annotations: false, content: "PLAIN")
      expect(Dir.glob(File.join(cache_dir, "*.tmp"))).to be_empty
    end
  end

  describe "parsed repositories" do
    let(:repository) { Expressir::Express::Parser.from_file(fixture) }

    it "round-trips a parsed ExpFile" do
      cache.store_parsed(source, repository)
      restored = described_class.new(cache_dir).fetch_parsed(source)

      expect(restored).to be_a(Expressir::Model::ExpFile)
      expect(restored.schemas.first.id).to eq("mini_schema")
      expect(restored.schemas.first.entities.map(&:id)).to include("person")
    end

    it "misses for content never stored" do
      expect(cache.fetch_parsed("other source")).to be_nil
    end

    it "counts a miss then a hit" do
      expect(cache.fetch_parsed(source)).to be_nil
      cache.store_parsed(source, repository)
      expect(cache.fetch_parsed(source)).to be_a(Expressir::Model::ExpFile)
      expect(cache.misses).to eq(1)
      expect(cache.hits).to eq(1)
    end

    it "reports presence without materializing the model" do
      expect(cache.parsed_cached?(source)).to be(false)
      cache.store_parsed(source, repository)
      expect(cache.parsed_cached?(source)).to be(true)
      expect(cache.hits).to eq(0)
    end

    it "keys on the engine version, so an engine change regenerates" do
      cache.store_parsed(source, repository)
      stub_const("NextGraph::VERSION", "0.0.0-other")

      expect(described_class.new(cache_dir).fetch_parsed(source)).to be_nil
    end

    it "leaves no partial temp files behind" do
      cache.store_parsed(source, repository)
      expect(Dir.glob(File.join(cache_dir, "*.tmp"))).to be_empty
    end
  end

  describe ".build" do
    around do |example|
      saved = ENV.fetch("SUMA_SCHEMA_CACHE_DIR", nil)
      ENV.delete("SUMA_SCHEMA_CACHE_DIR")
      example.run
    ensure
      ENV["SUMA_SCHEMA_CACHE_DIR"] = saved if saved
      ENV.delete("SUMA_SCHEMA_CACHE_DIR") if saved.nil?
    end

    it "returns the null cache when SUMA_SCHEMA_CACHE_DIR is unset" do
      built = described_class.build
      expect(built).to be_a(NextGraph::NullSchemaCache)
      expect(built.persistent?).to be(false)
      expect(built.fetch("SRC", annotations: false)).to be_nil
      expect(built.store("SRC", annotations: false, content: "X")).to be_nil
      expect(built.fetch_parsed("SRC")).to be_nil
      expect(built.parsed_cached?("SRC")).to be(false)
      expect(built.hits).to eq(0)
      expect(built.misses).to eq(0)
    end

    it "uses SUMA_SCHEMA_CACHE_DIR when set" do
      ENV["SUMA_SCHEMA_CACHE_DIR"] = cache_dir
      built = described_class.build
      expect(built).to be_a(described_class)
      expect(built.dir).to eq(cache_dir)
      expect(built.persistent?).to be(true)
    end

    it "prefers an explicit cache_dir option over the environment" do
      ENV["SUMA_SCHEMA_CACHE_DIR"] = File.join(temp_dir, "env-cache")
      explicit = File.join(temp_dir, "explicit-cache")
      built = described_class.build(cache_dir: explicit)
      expect(built.dir).to eq(explicit)
    end

    it "returns the null cache for an empty SUMA_SCHEMA_CACHE_DIR" do
      ENV["SUMA_SCHEMA_CACHE_DIR"] = ""
      expect(described_class.build).to be_a(NextGraph::NullSchemaCache)
    end
  end

  it "aliases the null cache as SchemaCache::Null" do
    expect(described_class::Null).to be(NextGraph::NullSchemaCache)
  end

  describe NextGraph::SchemaBatchLoader do
    let(:entries) do
      [Expressir::SchemaManifestEntry.new(id: "mini_schema", path: fixture)]
    end
    let(:batch_cache) { NextGraph::SchemaCache.new(cache_dir) }

    it "warms the cache through the batch lane once" do
      loader = described_class.new(entries, batch_cache)
      expect(loader.warm).to eq(1)
      expect(batch_cache.parsed_cached?(source)).to be(true)

      fresh = NextGraph::SchemaCache.new(cache_dir)
      expect(described_class.new(entries, fresh).warm).to eq(0)
      expect(fresh.parsed_cached?(source)).to be(true)
    end

    it "stores a parsed ExpFile that round-trips with the schema model" do
      described_class.new(entries, batch_cache).warm
      restored = NextGraph::SchemaCache.new(cache_dir).fetch_parsed(source)
      expect(restored.schemas.first.id).to eq("mini_schema")
    end

    it "is a no-op with the disabled null cache" do
      null = NextGraph::NullSchemaCache.new
      expect(described_class.new(entries, null).warm).to eq(0)
    end
  end
end
