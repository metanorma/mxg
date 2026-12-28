# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::MetanormaProcessor::SiteNavigation do
  let(:collection) { Metanorma::Document::Collection }

  def node(id, title, doctype:, docnumber:)
    collection::InformationNode.new(
      id: id, kind: "document", title: title,
      identity: collection::Identity.new(canonical: "urn:doc:#{id}"),
      metadata: { "doctype" => doctype, "docnumber" => docnumber },
    )
  end

  def entry(id, title, payload_ref:)
    Metanorma::Document::SiteModel::ViewEntry.new(
      id: id, route: "/#{id}.html", title: title, node_type: "document",
      payload: collection::PayloadReference.new(ref: payload_ref),
    )
  end

  let(:graph) do
    collection::Graph.new(
      nodes: [
        node("document-b-en", "PDF Reference", doctype: "specification",
             docnumber: "20"),
        node("document-d-en", "Spec A", doctype: "specification",
             docnumber: "5"),
        node("document-c-en", "Spec B", doctype: "specification",
             docnumber: "10"),
        node("document-a-en", "AN A", doctype: "application-note",
             docnumber: "2"),
      ],
    )
  end

  let(:entries) do
    [
      entry("document-a-en", "AN A", payload_ref: "pdfa/a"),
      entry("document-d-en", "Spec A", payload_ref: "pdfa/d"),
      entry("document-c-en", "Spec B", payload_ref: "pdfa/c"),
      entry("document-b-en", "PDF Reference",
            payload_ref: "pdf-reference/pdf-reference"),
      Metanorma::Document::SiteModel::ViewEntry.new(
        id: "section-1", route: "/b-1.html", title: "Section 1",
        node_type: "section", parent_id: "document-b-en",
        ancestors: ["document-b-en"],
      ),
    ]
  end

  let(:model) do
    Metanorma::Document::SiteModel.new(
      view_entries: entries,
      navigation: [Metanorma::Document::SiteBundle::NavigationTree.new(
        id: "site-pages", title: "Documents"
      )],
    )
  end

  let(:nav) do
    NextGraph::GraphRecord.from(
      "groups" => [
        { "name" => "Specifications", "priority" => 20,
          "where" => { "doctype" => "specification" },
          "order" => { "by" => "docnumber" } },
        { "name" => "PDF Reference", "priority" => 10,
          "documents" => ["pdf-reference/pdf-reference"] },
        { "name" => "Application notes", "priority" => 30,
          "where" => { "doctype" => "application-note" } },
      ]
    )
  end

  subject(:trees) do
    described_class.new(model: model, graph: graph, nav: nav).build
  end

  it "orders groups by priority and claims each document once" do
    groups = trees.first.entries
    expect(groups.map(&:label)).to eq(
      ["PDF Reference", "Specifications", "Application notes"]
    )
    expect(groups[0].children.map(&:title)).to eq(["PDF Reference"])
    expect(groups[1].children.map(&:title)).to eq(["Spec A", "Spec B"])
    expect(groups[2].children.map(&:title)).to eq(["AN A"])
  end

  it "nests a document's routable sections under it" do
    reference = trees.first.entries[0].children[0]
    expect(reference.children.map(&:title)).to eq(["Section 1"])
  end
end
