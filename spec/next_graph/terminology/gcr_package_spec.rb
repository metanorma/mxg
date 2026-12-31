# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "omnizip"
require "tmpdir"
require "yaml"

RSpec.describe NextGraph::Terminology::GcrPackage do
  let(:fixtures) { File.expand_path("../fixtures/terminology", __dir__) }
  let(:golden) { File.join(fixtures, "golden/owl") }
  let(:concepts_dir) { File.join(golden, "concepts") }
  let(:register_file) { File.join(golden, "register/register.yaml") }

  around do |example|
    Dir.mktmpdir("mxg-gcr") do |dir|
      @dir = dir
      example.run
    end
  end

  def package(created_at: Time.utc(2026, 1, 1), **options)
    described_class.new(
      concepts_dir: concepts_dir,
      register_file: register_file,
      shortname: "example-express",
      version: "1.0.0",
      title: "Example EXPRESS Concepts",
      description: "Concepts extracted from the example corpus",
      created_at: created_at,
      **options,
    )
  end

  def archive_entries(path)
    entries = {}
    Omnizip::Zip::File.open(path) do |zip|
      zip.each do |entry|
        next if entry.directory?

        entries[entry.name] = zip.get_input_stream(entry, &:read)
      end
    end
    entries
  end

  describe "#write" do
    it "writes the versioned and unversioned archives" do
      paths = package.write(@dir)

      expect(paths.map { |path| File.basename(path) }).to contain_exactly(
        "example-express-1.0.0.gcr", "example-express.gcr",
      )
      expect(File).to exist(paths.first)
    end

    it "packages metadata, register and every concept" do
      paths = package.write(@dir)
      entries = archive_entries(paths.first)

      expect(entries.keys).to include(
        "metadata.yaml", "register.yaml", "concepts/example_schema.part.yaml",
      )
      metadata = YAML.safe_load(entries["metadata.yaml"])
      expect(metadata["shortname"]).to eq("example-express")
      expect(metadata["version"]).to eq("1.0.0")
      expect(metadata["title"]).to eq("Example EXPRESS Concepts")
      expect(metadata["description"])
        .to eq("Concepts extracted from the example corpus")
      expect(metadata["created_at"]).to eq("2026-01-01T00:00:00Z")
      expect(metadata["created_by"]).to eq("suma CLI")
      expect(metadata["uri"]).to eq("urn:example:gcr:example:ed-1:en:tech")
      expect(metadata["uri_aliases"])
        .to eq(["urn:example:gcr:example:ed-1:en:tech:*"])
      expect(metadata["concept_count"]).to eq(7)
      expect(metadata["languages"]).to eq(["eng"])
      expect(metadata["statistics"]["total_concepts"]).to eq(7)
      expect(metadata["statistics"]["languages"]).to eq(["eng"])
      expect(metadata["statistics"]["concepts_with_definitions"]).to eq(7)
      expect(metadata["statistics"]["concepts_with_sources"]).to eq(7)
      expect(metadata["statistics"]["concepts_by_status"])
        .to eq("valid" => 7)
      expect(metadata["schema_version"]).to eq("1.0.0")
      expect(entries["register.yaml"])
        .to eq(File.read(register_file))
    end

    it "emits the browser's canonical flat concept format" do
      paths = package.write(@dir)
      entries = archive_entries(paths.first)
      concept = YAML.safe_load(entries["concepts/example_schema.part.yaml"])

      expect(concept.keys).to eq(%w[termid eng term])
      expect(concept["termid"]).to eq("example_schema.part")
      expect(concept["term"]).to eq("part")
      expect(concept["eng"]["terms"].first).to eq(
        "type" => "expression",
        "designation" => "part",
        "normative_status" => "preferred",
      )
      expect(concept["eng"]["definition"]).to be_an(Array)
      expect(concept["eng"]["definition"].first["content"])
        .to include("entity data type")
      source = concept["eng"]["sources"].first
      expect(source["type"]).to eq("authoritative")
      expect(source["origin"]["ref"]["source"])
        .to eq("urn:example:gcr:example:ed-1:en:tech:example_schema")
      expect(concept["eng"]["language_code"]).to eq("eng")
    end

    it "is byte-reproducible with a pinned timestamp" do
      first = package(created_at: Time.utc(2026, 1, 1)).write(@dir)
      second_dir = File.join(@dir, "out2")
      second = package(created_at: Time.utc(2026, 1, 1)).write(second_dir)

      expect(File.binread(first.first)).to eq(File.binread(second.first))
    end

    it "reproduces Suma's archive bytes for a fixed timestamp" do
      ours = package.write(@dir).first
      golden_archive = File.join(golden, "gcr/example-express-1.0.0.gcr")

      expect(File.binread(ours)).to eq(File.binread(golden_archive))
      expect(File.binread(File.join(@dir, "example-express.gcr")))
        .to eq(File.binread(golden_archive))
    end

    it "exposes typed metadata and statistics" do
      metadata = package.metadata
      expect(metadata).to be_a(NextGraph::Terminology::GcrMetadata)
      expect(metadata.statistics).to be_a(NextGraph::Terminology::GcrStatistics)
      expect(metadata.statistics.total_concepts).to eq(7)
      expect(metadata.statistics.languages).to eq(["eng"])
    end
  end

  describe "validation" do
    it "rejects packages with duplicate termids" do
      dup_dir = File.join(@dir, "dup")
      FileUtils.mkdir_p(dup_dir)
      source = Dir[File.join(concepts_dir, "*.yaml")].sort.first
      content = File.read(source)
      File.write(File.join(dup_dir, "a.yaml"), content)
      File.write(File.join(dup_dir, "b.yaml"), content)

      duplicating = described_class.new(
        concepts_dir: dup_dir,
        register_file: register_file,
        shortname: "example-express",
        version: "1.0.0",
        title: "T",
        description: "D",
      )
      expect { duplicating.write(@dir) }
        .to raise_error(NextGraph::Terminology::Error, /duplicate termid/)
    end
  end
end
