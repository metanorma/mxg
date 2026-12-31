# frozen_string_literal: true

require "spec_helper"
require "lutaml/model"
require "expressir/changes"

RSpec.describe NextGraph::EengineConverter do
  let(:xml_path) do
    File.expand_path("fixtures/compare/expected_comparison.xml", __dir__)
  end
  let(:sample_xml_path) do
    File.expand_path("fixtures/compare/sample_comparison.xml", __dir__)
  end
  let(:converter) do
    described_class.new("support_resource_schema", File.read(xml_path))
  end

  describe "#convert" do
    it "creates a change schema from the XML" do
      result = converter.convert(version: 2)

      expect(result).to be_a(Expressir::Changes::SchemaChange)
      expect(result.schema).to eq("support_resource_schema")
      expect(result.versions.size).to eq(1)
      expect(result.versions[0].version).to eq(2)
    end

    it "converts additions, modifications and deletions" do
      version = converter.convert(version: 2).versions[0]

      expect(version.additions.map { |item| [item.type, item.name] })
        .to eq([["TYPE", "status"]])
      expect(version.modifications.map { |item| [item.type, item.name] })
        .to eq([["TYPE", "text"], ["ENTITY", "document"]])
      expect(version.deletions.map { |item| [item.type, item.name] })
        .to eq([["CONSTANT", "legacy"]])
    end

    it "preserves the eengine descriptions" do
      version = converter.convert(version: 2).versions[0]
      text = version.modifications.find { |item| item.name == "text" }
      expect(Array(text.description).join)
        .to include("Underlying Type changed from STRING to STRING(256)")
    end

    it "converts a modification-only report" do
      result = described_class.new("support_resource_schema",
                                   File.read(sample_xml_path)).convert(version: 2)
      version = result.versions[0]
      expect(version.modifications.map(&:name)).to eq(["text"])
    end

    it "appends a new version to an existing change schema" do
      existing = Expressir::Changes::SchemaChange.new(
        schema: "support_resource_schema",
      )
      existing.add_or_update_version(1, "First version",
                                     { additions: [], modifications: [],
                                       deletions: [] })

      result = converter.convert(version: 2,
                                 existing_change_schema: existing)

      expect(result.versions.map(&:version)).to eq([1, 2])
    end

    it "replaces an existing version with the same version" do
      existing = Expressir::Changes::SchemaChange.new(
        schema: "support_resource_schema",
      )
      existing.add_or_update_version(2, "Old description",
                                     { additions: [], modifications: [],
                                       deletions: [] })

      result = converter.convert(version: 2,
                                 existing_change_schema: existing)

      expect(result.versions.size).to eq(1)
      expect(result.versions[0].version).to eq(2)
    end
  end
end
