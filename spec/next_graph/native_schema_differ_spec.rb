# frozen_string_literal: true

require "spec_helper"
require "lutaml/model"
require "expressir/changes"

RSpec.describe NextGraph::NativeSchemaDiffer do
  def fixture(name)
    File.expand_path("fixtures/compare/#{name}", __dir__)
  end

  subject(:differ) do
    described_class.new(fixture("schema_v2.exp"), fixture("schema_v1.exp"))
  end

  describe "#changed?" do
    it "is true when the schemas differ" do
      expect(differ).to be_changed
    end

    it "is false for identical schemas" do
      same = described_class.new(fixture("schema_v1.exp"),
                                 fixture("schema_v1.exp"))
      expect(same).not_to be_changed
    end
  end

  describe "#schema_name" do
    it "uses the trial file basename without a numeric edition suffix" do
      expect(differ.schema_name).to eq("schema_v2")
      numbered = described_class.new(
        "/path/support_resource_schema_2.exp", "/path/other.exp",
      )
      expect(numbered.schema_name).to eq("support_resource_schema")
    end
  end

  describe "#deltas" do
    it "classifies the structural deltas" do
      classified = differ.deltas.map do |collection, delta|
        [collection, delta.op, delta.path, delta.classification&.value]
      end

      expect(classified).to include(
        [:types, :added, "support_resource_schema.status", "additive"],
        [:types, :changed, "support_resource_schema.text", "breaking"],
        [:entities, :changed, "support_resource_schema.document", "breaking"],
        [:entities, :added, "support_resource_schema.document.doc_status", "additive"],
      )
    end
  end

  describe "#to_schema_change" do
    it "builds the SchemaChange with additions and modifications" do
      change = differ.to_schema_change(version: 2)
      version = change.versions.first

      expect(change.schema).to eq("schema_v2")
      expect(version.version).to eq(2)
      expect(version.additions.map { |item| [item.type, item.name] })
        .to eq([["TYPE", "status"]])
      expect(version.modifications.map { |item| [item.type, item.name] })
        .to include(["TYPE", "text"], ["ENTITY", "document"])
      expect(version.deletions).to eq([])
      document = version.modifications.find { |item| item.name == "document" }
      expect(Array(document.description).join)
        .to include("Attribute doc_status added")
    end

    it "appends a new version to an existing change schema" do
      existing = Expressir::Changes::SchemaChange.new(schema: "schema_v2")
      existing.add_or_update_version(1, "First version",
                                     { additions: [], modifications: [],
                                       deletions: [] })

      change = differ.to_schema_change(version: 2,
                                       existing_change_schema: existing)

      expect(change.versions.map(&:version)).to eq([1, 2])
    end

    it "produces the typed manifest with additive and breaking entries" do
      manifest = NextGraph::SchemaChangeManifest.from_schema_change(
        differ.to_schema_change(version: 2), version: 2,
      )
      by_element = manifest.entries.to_h { |entry| [entry.element, entry] }

      expect(by_element["status"].classification).to eq("additive")
      expect(by_element["text"].classification).to eq("breaking")
      expect(by_element["document"].classification).to eq("breaking")
      expect(manifest).to be_breaking
      expect(manifest.summary).to eq("additive" => 1, "breaking" => 2)
    end
  end
end
