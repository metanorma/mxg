# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::GraphLinker do
  let(:anchor) { NextGraph::MetanormaProcessor::Anchor.new(id: "iso10303-43") }

  def model(id, needs: [], provides: [])
    NextGraph::GraphModel.new(id: id, kind: "ceradoc:document@1",
                              needs: needs, provides: provides)
  end

  let(:providers) do
    [model("part-a",
           provides: [NextGraph::InformationNodeProvide.new(reference: anchor)]),
     model("part-b",
           provides: [NextGraph::InformationNodeProvide.new(reference: anchor)])]
  end
  let(:consumer) do
    model("part-c",
          needs: [NextGraph::InformationNodeNeed.new(reference: anchor)])
  end

  it "raises on an ambiguous need by default" do
    graph = NextGraph::GraphModelGraph.new(providers + [consumer])

    expect { described_class.new(graph).resolve }
      .to raise_error(NextGraph::GraphResolutionError,
                      /ambiguous need "iso10303-43"/)
  end

  it "records an ambiguous need as a diagnostic with ambiguous: :record" do
    graph = NextGraph::GraphModelGraph.new(providers + [consumer])

    resolution = described_class.new(graph).resolve(ambiguous: :record)

    aggregate_failures do
      expect(resolution.resolved).to be_empty
      expect(resolution.unresolved).to be_empty
      expect(resolution.ambiguous.map(&:label)).to eq(["iso10303-43"])
      expect(resolution.ambiguous.first.provider_ids)
        .to contain_exactly("part-a", "part-b")
      expect(resolution.resolved?).to be(false)
      diagnostic = resolution.diagnostics.first
      expect(diagnostic.code).to eq("mxg:link/ambiguous-need")
      expect(diagnostic.warning?).to be(true)
    end
  end
end
