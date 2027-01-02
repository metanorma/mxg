# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::CorpusGraph do
  let(:manifest_file) do
    File.expand_path("fixtures/corpus/schemas.yaml", __dir__)
  end
  subject(:graph) { described_class.from_manifest(manifest_file) }

  it "indexes every schema in the manifest" do
    expect(graph.schema_ids.sort).to eq(
      %w[ap_gizmo_arm ap_gizmo_mim gizmo_arm leaf_schema widget_schema],
    )
    expect(graph.schema_exists?("Widget_Schema")).to be(true)
    expect(graph.schema_exists?("missing_schema")).to be(false)
  end

  it "lists the direct USE FROM / REFERENCE FROM targets" do
    expect(graph.interface_targets("ap_gizmo_arm"))
      .to contain_exactly("widget_schema", "gizmo_arm")
    expect(graph.interface_targets("widget_schema")).to eq([])
  end

  it "computes the transitive dependency closure" do
    expect(graph.dependency_closure("ap_gizmo_mim"))
      .to contain_exactly("ap_gizmo_arm", "gizmo_arm", "widget_schema")
  end

  it "computes the transitive dependents of a schema" do
    expect(graph.dependents_of("widget_schema"))
      .to eq(%w[ap_gizmo_arm ap_gizmo_mim])
    expect(graph.dependents_of("gizmo_arm"))
      .to eq(%w[ap_gizmo_arm ap_gizmo_mim])
    expect(graph.dependents_of("leaf_schema")).to eq([])
  end
end
