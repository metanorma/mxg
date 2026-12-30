# frozen_string_literal: true

require "spec_helper"

# Site navigation assembly from breadcrumbs (#9): a routable entry whose
# ancestry is carried by the site model's breadcrumb trail (rather than by
# `ancestors` or `parent_id`) nests under its document in the assembled
# navigation tree.
RSpec.describe "SiteNavigation breadcrumb nesting" do
  let(:collection) { Metanorma::Document::Collection }
  let(:site_model) { Metanorma::Document::SiteModel }

  def node(id, title)
    collection::InformationNode.new(
      id: id, kind: "document", title: title,
      identity: collection::Identity.new(canonical: "urn:doc:#{id}"),
      metadata: { "doctype" => "specification", "docnumber" => "20" },
    )
  end

  def entry(id:, title:, node_type:, route: nil, parent_id: nil,
            ancestors: [], breadcrumb: [])
    site_model::ViewEntry.new(
      id: id, route: route || "/#{id}.html", title: title,
      node_type: node_type, parent_id: parent_id, ancestors: ancestors,
      breadcrumb: breadcrumb,
    )
  end

  def crumb(id:, title: nil, kind: "document", route: nil)
    site_model::Breadcrumb.new(id: id, title: title, kind: kind, route: route)
  end

  let(:graph) do
    collection::Graph.new(nodes: [node("document-b-en", "PDF Reference")])
  end

  let(:model) do
    site_model.new(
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
      ]
    )
  end

  let(:entries) do
    [
      entry(id: "document-b-en", title: "PDF Reference",
            node_type: "document"),
      # no ancestors and no parent_id: only the breadcrumb names the document
      entry(id: "section-1", title: "Section 1", node_type: "section",
            breadcrumb: [crumb(id: "document-b-en", title: "PDF Reference",
                               route: "/document-b-en.html")]),
      # a nested breadcrumb trail under the same document
      entry(id: "section-1-1", title: "Subsection 1.1", node_type: "section",
            parent_id: "section-1",
            breadcrumb: [crumb(id: "document-b-en", title: "PDF Reference"),
                         crumb(id: "section-1", title: "Section 1",
                               kind: "section", route: "/section-1.html")]),
    ]
  end

  subject(:tree) do
    NextGraph::MetanormaProcessor::SiteNavigation.new(
      model: model, graph: graph, nav: nav
    ).build.first
  end

  it "nests a breadcrumb-only entry under its document" do
    group = tree.entries.first
    expect(group.label).to eq("Specifications")
    document = group.children.first
    expect(document.title).to eq("PDF Reference")
    expect(document.children.map(&:title)).to eq(["Section 1"])
    expect(document.children.first.children.map(&:title))
      .to eq(["Subsection 1.1"])
  end

  it "keeps the breadcrumb-only subsection under its parent section" do
    document = tree.entries.first.children.first
    section = document.children.find { |item| item.title == "Section 1" }
    expect(section.children.map(&:title)).to eq(["Subsection 1.1"])
    expect(section.children.first.route).to eq("/section-1-1.html")
  end

  it "does not attach an entry whose ancestor ids and breadcrumb name no document" do
    unrelated = entry(id: "orphan", title: "Orphan", node_type: "section",
                      ancestors: ["document-other"],
                      breadcrumb: [crumb(id: "document-other")])
    model = site_model.new(
      view_entries: entries + [unrelated],
      navigation: [Metanorma::Document::SiteBundle::NavigationTree.new(
        id: "site-pages", title: "Documents"
      )],
    )
    built = NextGraph::MetanormaProcessor::SiteNavigation.new(
      model: model, graph: graph, nav: nav
    ).build.first
    document = built.entries.first.children.first
    expect(document.children.map(&:title)).to eq(["Section 1"])
    titles = [document] + document.children + document.children.flat_map(&:children)
    expect(titles.map(&:title)).not_to include("Orphan")
  end
end
