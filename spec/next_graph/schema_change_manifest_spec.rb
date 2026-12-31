# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "lutaml/model"
require "tmpdir"
require "expressir/changes"

RSpec.describe NextGraph::SchemaChangeManifest do
  def xml_fixture(name)
    File.read(File.expand_path("fixtures/compare/#{name}", __dir__))
  end

  describe ".from_schema_change" do
    subject(:manifest) do
      change = NextGraph::EengineConverter.new(
        "support_resource_schema", xml_fixture("expected_comparison.xml"),
      ).convert(version: 2)
      described_class.from_schema_change(change, version: 2)
    end

    it "carries the schema and selected version" do
      expect(manifest.schema).to eq("support_resource_schema")
      expect(manifest.version).to eq(2)
    end

    it "classifies actions across the taxonomy" do
      by_element = manifest.entries.to_h { |entry| [entry.element, entry] }

      expect(by_element["status"].action).to eq("added")
      expect(by_element["status"].classification).to eq("additive")
      expect(by_element["status"].element_type).to eq("TYPE")

      expect(by_element["text"].action).to eq("modified")
      expect(by_element["text"].classification).to eq("breaking")
      expect(by_element["text"].element_type).to eq("TYPE")

      expect(by_element["document"].classification).to eq("breaking")
      expect(by_element["legacy"].action).to eq("removed")
      expect(by_element["legacy"].classification).to eq("breaking")
    end

    it "preserves the eengine descriptions" do
      text = manifest.entries.find { |entry| entry.element == "text" }
      expect(text.description.join).to include("Underlying Type changed")
    end
  end

  describe "with additions, deletions and mappings" do
    subject(:manifest) do
      described_class.from_schema_change(schema_change, version: 3)
    end

    let(:version_change) do
      Expressir::Changes::VersionChange.new(
        version: 3,
        additions: [
          Expressir::Changes::ItemChange.new(
            type: "ENTITY", name: "new_entity",
            description: ["ENTITY new_entity added"],
          ),
        ],
        modifications: [
          Expressir::Changes::ItemChange.new(
            type: "ATTRIBUTE", name: "widget.label",
            description: ["ATTRIBUTE widget.label type changed"],
          ),
        ],
        deletions: [
          Expressir::Changes::ItemChange.new(
            type: "ENTITY", name: "old_entity",
            description: ["ENTITY old_entity removed"],
          ),
        ],
        mappings: [
          Expressir::Changes::MappingChange.new(
            name: "ae", description: "activity entity mapping",
          ),
        ],
        changes: [],
      )
    end
    let(:schema_change) do
      Expressir::Changes::SchemaChange.new(
        schema: "gizmo_arm", versions: [version_change],
      )
    end

    it "maps each action to its taxonomy class" do
      by_element = manifest.entries.to_h { |entry| [entry.element, entry] }

      expect(by_element["new_entity"].action).to eq("added")
      expect(by_element["new_entity"].classification).to eq("additive")
      expect(by_element["old_entity"].action).to eq("removed")
      expect(by_element["old_entity"].classification).to eq("breaking")
      expect(by_element["widget.label"].classification).to eq("breaking")
      expect(by_element["ae"].action).to eq("mapping")
      expect(by_element["ae"].classification).to eq("editorial")
      expect(by_element["ae"].element_type).to eq("MAPPING")
    end

    it "summarizes counts per classification" do
      expect(manifest.summary).to eq(
        "additive" => 1, "breaking" => 2, "editorial" => 1,
      )
    end

    it "reports breaking changes" do
      expect(manifest).to be_breaking
    end

    it "round-trips through YAML" do
      reloaded = described_class.from_yaml(manifest.to_yaml)

      expect(reloaded.schema).to eq("gizmo_arm")
      expect(reloaded.version).to eq(3)
      expect(reloaded.entries.map(&:classification))
        .to contain_exactly("additive", "breaking", "breaking", "editorial")
    end

    it "renders a markdown changelog grouped by classification" do
      changelog = manifest.to_changelog

      expect(changelog).to include("## Schema `gizmo_arm` — version 3")
      expect(changelog).to include("**additive** — ENTITY `new_entity` added")
      expect(changelog).to include("**breaking** — ENTITY `old_entity` removed")
      expect(changelog).to include("**editorial** — MAPPING `ae` mapping")
    end
  end

  describe ".from_file" do
    it "loads a .changes.yaml file and selects the requested version" do
      change = NextGraph::EengineConverter.new(
        "support_resource_schema", xml_fixture("expected_comparison.xml"),
      ).convert(version: 2)
      build_dir = Dir.mktmpdir("mxg-change-manifest")
      begin
        path = File.join(build_dir, "support_resource_schema.changes.yaml")
        change.to_file(path)
        manifest = described_class.from_file(path, version: 2)

        expect(manifest.schema).to eq("support_resource_schema")
        expect(manifest.version).to eq(2)
        expect(manifest.entries.map(&:element))
          .to contain_exactly("status", "text", "document", "legacy")
      ensure
        FileUtils.rm_rf(build_dir)
      end
    end
  end
end
