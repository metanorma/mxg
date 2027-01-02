# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::Terminology::UrnResolver do
  let(:fixtures) { File.expand_path("../fixtures/terminology", __dir__) }
  let(:manifest) { File.join(fixtures, "ap_publication/schemas.yaml") }
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:work_dir) { File.join(@dir, "work") }
  let(:concepts_dir) { File.join(work_dir, "concepts") }
  let(:register_dir) { File.join(work_dir, "register") }
  let(:register_file) { File.join(register_dir, "register.yaml") }
  let(:output_dir) { File.join(work_dir, "artifacts") }

  around do |example|
    Dir.mktmpdir("mxg-urn-resolver") do |dir|
      @dir = dir
      NextGraph::Terminology::TermExtractor.new(
        manifest, concepts_dir, urn: urn_base,
      ).call
      NextGraph::Terminology::RegisterManifestGenerator.new(
        manifest, register_dir,
        urn: "#{urn_base}:tech:*",
        id: "iso10303-2-express",
        ref: "ISO 10303-2 EXPRESS Concepts",
      ).generate
      example.run
    end
  end

  def resolver(**options)
    described_class.new(
      manifest_file: manifest,
      urn: urn_base,
      concepts_dir: concepts_dir,
      register_file: register_file,
      **options,
    )
  end

  describe "#resolve" do
    it "resolves a schema URN to its declared elements and interfaces" do
      payload = resolver.resolve("#{urn_base}:tech:ap_gizmo_arm")

      expect(payload.kind).to eq("schema")
      expect(payload.id).to eq("ap_gizmo_arm")
      expect(payload.elements).to include("ap_gizmo")
      expect(payload.interface).to contain_exactly("gizmo_arm", "widget_schema")
    end

    it "resolves an entity URN with attributes and subtype provenance" do
      payload = resolver.resolve(
        "#{urn_base}:tech:gizmo_arm.calibrated_gizmo",
      )

      expect(payload.kind).to eq("entity")
      expect(payload.schema).to eq("gizmo_arm")
      expect(payload.subtype_of).to eq(["gizmo"])
      expect(payload.attributes.map(&:id)).to contain_exactly("calibration_factor")
      expect(payload.where_rules).to include("sane_factor")
      expect(payload.source).to eq("schemas/modules/gizmo/arm.exp")
    end

    it "resolves a type URN" do
      payload = resolver.resolve("#{urn_base}:tech:gizmo_arm.gizmo_state")
      expect(payload.kind).to eq("type")
      expect(payload.underlying).to eq("Enumeration")
    end

    it "resolves an attribute URN (an OWL property IRI)" do
      payload = resolver.resolve("#{urn_base}:tech:gizmo_arm.gizmo.designation")
      expect(payload.kind).to eq("attribute")
      expect(payload.entity).to eq("gizmo")
      expect(payload.attribute_kind).to eq("EXPLICIT")
      expect(payload.type).to eq("STRING")
    end

    it "resolves a concept URN with provenance and localizations" do
      payload = resolver.resolve("#{urn_base}:term:widget_schema.widget")

      expect(payload.kind).to eq("concept")
      expect(payload.uuid).to match(/\A[0-9a-f-]{36}\z/)
      localization = payload.localizations.first
      expect(localization.language).to eq("eng")
      expect(localization.terms).to include("widget")
      source = localization.sources.first
      expect(source.source).to eq("#{urn_base}:tech:widget_schema")
      expect(source.sourced_from.first)
        .to eq("#{urn_base}:tech:widget_schema.widget")
    end

    it "resolves the dataset URN with its section hierarchy" do
      payload = resolver.resolve("#{urn_base}:tech")

      expect(payload.kind).to eq("dataset")
      expect(payload.id).to eq("iso10303-2-express")
      expect(payload.sections.map(&:id))
        .to contain_exactly("resources", "application_protocols", "modules")
    end

    it "raises NotFoundError for an unknown URN" do
      expect { resolver.resolve("#{urn_base}:tech:nope.missing") }
        .to raise_error(described_class::NotFoundError)
    end

    it "derives the base URN from the register when no urn is given" do
      from_register = described_class.new(
        manifest_file: manifest,
        concepts_dir: concepts_dir,
        register_file: register_file,
      )
      expect(from_register.resolve("#{urn_base}:tech:gizmo_arm.gizmo").kind)
        .to eq("entity")
    end
  end

  describe "#write" do
    it "writes JSON and HTML artifacts for every URN" do
      resolver.write(output_dir)

      resolver.artifacts.each_key do |urn|
        relative = urn.delete_prefix("urn:").split(":").join("/")
        expect(File).to exist(File.join(output_dir, "urn", "#{relative}.json"))
        expect(File).to exist(File.join(output_dir, "urn", "#{relative}.html"))
      end
    end

    it "emits canonical, parseable JSON with sorted keys" do
      resolver.write(output_dir)
      path = File.join(
        output_dir, "urn/iso/std/iso/10303/-2/ed-2/en/tech/gizmo_arm.gizmo.json",
      )
      payload = JSON.parse(File.read(path))

      expect(payload.keys).to eq(payload.keys.sort)
      expect(payload["urn"]).to eq("#{urn_base}:tech:gizmo_arm.gizmo")
      expect(File.read(path)).to end_with("\n")
    end

    it "writes an index linking every URN artifact" do
      resolver.write(output_dir)
      index = File.read(File.join(output_dir, "index.html"))

      resolver.artifacts.each_key do |urn|
        href = "#{urn.delete_prefix('urn:').split(':').join('/')}.html"
        expect(index).to include(href)
        expect(index).to include(urn)
      end
    end

    it "resolves every URN the register emits" do
      register = Glossarist::DatasetRegister.from_file(register_file)
      current = resolver
      expect { current.resolve(register.urn) }.not_to raise_error
      expect(current.resolve("#{register.urn}:*").kind).to eq("dataset")

      schema_manifest = Expressir::SchemaManifest.from_file(manifest)
      schema_manifest.schemas.each do |schema|
        expect(current.artifacts.keys).to include("#{urn_base}:tech:#{schema.id}")
      end
      expect(register.sections.map(&:id))
        .to eq(%w[resources application_protocols modules])
      current.artifacts.each_key do |urn|
        expect(current.resolve(urn)).not_to be_nil
      end
    end

    it "reproduces the Suma reference artifact tree byte-for-byte" do
      resolver.write(output_dir)
      golden_dir = File.join(fixtures, "golden/ap/artifacts")
      golden_files = Dir.glob(File.join(golden_dir, "**/*")).select do |path|
        File.file?(path)
      end.map { |path| path.delete_prefix("#{golden_dir}/") }.sort
      actual_files = Dir.glob(File.join(output_dir, "**/*")).select do |path|
        File.file?(path)
      end.map { |path| path.delete_prefix("#{output_dir}/") }.sort

      expect(actual_files).to eq(golden_files)
      golden_files.each do |relative|
        expect(File.binread(File.join(output_dir, relative)))
          .to eq(File.binread(File.join(golden_dir, relative))), relative
      end
    end
  end

  describe "#write_urn" do
    it "writes the JSON and HTML documents of one URN" do
      urn = "#{urn_base}:term:gizmo_arm.gizmo"
      resolver.write_urn(urn, output_dir)

      base = File.join(output_dir, "urn/iso/std/iso/10303/-2/ed-2/en/term")
      expect(File).to exist(File.join(base, "gizmo_arm.gizmo.json"))
      expect(File.read(File.join(base, "gizmo_arm.gizmo.html")))
        .to include("<h1>#{urn}</h1>")
    end
  end
end
