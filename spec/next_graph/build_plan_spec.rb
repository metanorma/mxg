# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "expressir"

RSpec.describe NextGraph::BuildPlan do
  let(:manifest) { File.expand_path("fixtures/corpus/schemas.yaml", __dir__) }
  let(:entries) { Expressir::SchemaManifest.from_file(manifest).schemas }
  let(:graph) { NextGraph::CorpusGraph.from_manifest(manifest) }

  subject(:plan) do
    described_class.new(entries: entries, graph: graph,
                        previous_state: previous_state)
  end

  let(:previous_state) { {} }

  describe "#rebuild" do
    it "rebuilds every schema on a first build" do
      expect(plan.rebuild).to contain_exactly(
        "ap_gizmo_arm", "ap_gizmo_mim", "gizmo_arm", "leaf_schema",
        "widget_schema",
      )
    end

    context "when nothing changed" do
      let(:previous_state) do
        described_class.new(entries: entries, graph: graph).current_state
      end

      it "rebuilds nothing" do
        expect(plan.rebuild).to eq([])
      end
    end

    context "when a leaf resource changed" do
      let(:previous_state) do
        current = described_class.new(entries: entries, graph: graph)
                                 .current_state
        current.merge("widget_schema" => "stale")
      end

      it "rebuilds the schema and its transitive dependents only" do
        expect(plan.rebuild).to contain_exactly(
          "widget_schema", "ap_gizmo_arm", "ap_gizmo_mim",
        )
      end
    end

    context "when a module schema changed" do
      let(:previous_state) do
        current = described_class.new(entries: entries, graph: graph)
                                 .current_state
        current.merge("gizmo_arm" => "stale")
      end

      it "rebuilds the module and its dependents, not unrelated schemas" do
        expect(plan.rebuild).to contain_exactly(
          "gizmo_arm", "ap_gizmo_arm", "ap_gizmo_mim",
        )
      end
    end

    context "when an unrelated schema changed" do
      let(:previous_state) do
        current = described_class.new(entries: entries, graph: graph)
                                 .current_state
        current.merge("leaf_schema" => "stale")
      end

      it "rebuilds only the changed schema" do
        expect(plan.rebuild).to eq(["leaf_schema"])
      end
    end
  end

  describe "#changed" do
    it "reports only schemas whose digest differs" do
      current = described_class.new(entries: entries, graph: graph)
                               .current_state
      changed = described_class.new(
        entries: entries, graph: graph,
        previous_state: current.merge("gizmo_arm" => "stale"),
      )
      expect(changed.changed).to eq(["gizmo_arm"])
    end
  end

  describe "state persistence" do
    let(:state_dir) { Dir.mktmpdir("mxg-build-state") }

    after { FileUtils.remove_entry(state_dir) }

    it "round-trips the state file" do
      path = File.join(state_dir, "state.json")
      described_class.write_state(path, plan.current_state)

      expect(described_class.read_state(path)).to eq(plan.current_state)
    end

    it "treats a missing state file as empty" do
      expect(described_class.read_state(File.join(state_dir, "none.json")))
        .to eq({})
    end

    it "names the default state file under plain_schemas" do
      expect(described_class::DEFAULT_STATE_FILE)
        .to eq("plain_schemas/.suma-build-state.json")
    end
  end
end

RSpec.describe NextGraph::CorpusGraph do
  let(:manifest) { File.expand_path("fixtures/corpus/schemas.yaml", __dir__) }
  let(:graph) { described_class.from_manifest(manifest) }

  it "lists the declared schemas" do
    expect(graph.schema_ids).to eq(
      %w[ap_gizmo_arm ap_gizmo_mim gizmo_arm leaf_schema widget_schema],
    )
    expect(graph.schema_exists?("widget_schema")).to be(true)
    expect(graph.schema_exists?("missing")).to be(false)
  end

  it "reports the direct USE/REFERENCE targets" do
    expect(graph.interface_targets("ap_gizmo_mim"))
      .to contain_exactly("ap_gizmo_arm", "gizmo_arm")
    expect(graph.interface_targets("widget_schema")).to eq([])
  end

  it "records the interface edge kind and target" do
    edge = graph.interface_edges("ap_gizmo_arm").first
    expect(edge.kind).to eq("USE")
    expect(edge.target).to eq("widget_schema")
  end

  it "computes the transitive interface closure breadth-first" do
    expect(graph.dependency_closure("ap_gizmo_mim")).to contain_exactly(
      "ap_gizmo_arm", "gizmo_arm", "widget_schema",
    )
    expect(graph.dependency_closure("widget_schema")).to eq([])
  end

  it "computes the transitive dependents, sorted" do
    expect(graph.dependents_of("widget_schema")).to eq(
      %w[ap_gizmo_arm ap_gizmo_mim],
    )
    expect(graph.dependents_of("gizmo_arm")).to eq(
      %w[ap_gizmo_arm ap_gizmo_mim],
    )
    expect(graph.dependents_of("leaf_schema")).to eq([])
    expect(graph.dependents_of("ap_gizmo_mim")).to eq([])
  end

  it "normalizes schema ids case-insensitively" do
    expect(graph.dependents_of("WIDGET_SCHEMA")).to eq(
      %w[ap_gizmo_arm ap_gizmo_mim],
    )
  end

  it "records REFERENCE FROM edges as dependencies too" do
    relation = File.expand_path(
      "fixtures/corpus/resources/widget_schema/widget_relation.exp", __dir__
    )
    referenced = described_class.new(
      [Expressir::Express::Parser.from_file(relation)],
    )

    expect(referenced.interface_edges("widget_relation").first.kind)
      .to eq("REFERENCE")
    expect(referenced.dependency_closure("widget_relation"))
      .to eq(["widget_schema"])
  end

  describe "with a schema cache" do
    let(:work_dir) { Dir.mktmpdir("mxg-corpus-cache") }
    let(:cache_dir) { File.join(work_dir, "cache") }

    after { FileUtils.remove_entry(work_dir) }

    it "reuses parsed schemas on a warm cache" do
      first = NextGraph::SchemaCache.new(cache_dir)
      described_class.from_manifest(manifest, cache: first)
      expect(first.misses).to eq(5)
      expect(first.hits).to eq(0)

      second = NextGraph::SchemaCache.new(cache_dir)
      warm = described_class.from_manifest(manifest, cache: second)
      expect(second.misses).to eq(0)
      expect(second.hits).to eq(5)
      expect(warm.dependents_of("widget_schema")).to eq(
        %w[ap_gizmo_arm ap_gizmo_mim],
      )
    end
  end
end
