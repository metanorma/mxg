# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::SchemaChangeImpact do
  let(:manifest_file) do
    File.expand_path("fixtures/corpus/schemas.yaml", __dir__)
  end
  let(:graph) { NextGraph::CorpusGraph.from_manifest(manifest_file) }
  subject(:impact) { described_class.new(graph, manifest_file) }

  describe "#affected_schemas" do
    it "finds the schemas that transitively depend on the changed schema" do
      expect(impact.affected_schemas("widget_schema"))
        .to contain_exactly("ap_gizmo_arm", "ap_gizmo_mim")
    end

    it "is empty for a leaf nothing depends on" do
      expect(impact.affected_schemas("leaf_schema")).to eq([])
    end
  end

  describe "#affected_publications" do
    it "flags the AP publications whose closure includes the changed schema" do
      expect(impact.affected_publications("widget_schema"))
        .to contain_exactly("ap_gizmo_arm", "ap_gizmo_mim")
    end

    it "reports every AP publication containing a changed resource schema" do
      publications = impact.affected_publications("gizmo_arm")
      expect(publications).to eq(%w[ap_gizmo_arm ap_gizmo_mim])
    end

    it "does not flag publications for an unrelated schema" do
      expect(impact.affected_publications("leaf_schema")).to eq([])
    end

    it "identifies AP publications through the schema profile" do
      generic = described_class.new(graph, manifest_file, profile: "generic")
      expect(generic.affected_publications("widget_schema")).to eq([])
    end
  end

  describe "#report" do
    it "assembles the typed impact report and serializes it as YAML" do
      report = impact.report("widget_schema")

      expect(report).to be_a(NextGraph::SchemaChangeImpactReport)
      expect(report.schema).to eq("widget_schema")
      expect(report.affected_schemas).to eq(%w[ap_gizmo_arm ap_gizmo_mim])
      expect(report.affected_publications).to eq(%w[ap_gizmo_arm ap_gizmo_mim])

      reloaded = NextGraph::SchemaChangeImpactReport.from_yaml(report.to_yaml)
      expect(reloaded.schema).to eq("widget_schema")
      expect(reloaded.affected_schemas).to eq(%w[ap_gizmo_arm ap_gizmo_mim])
    end
  end
end
