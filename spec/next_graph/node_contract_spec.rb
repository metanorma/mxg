# frozen_string_literal: true

require "spec_helper"

RSpec.describe "node contract and node-family registry" do
  let(:collection) { Metanorma::Document::Collection }

  def node(id:, kind:, title:, canonical: nil, anchor: nil,
           alias_list: [], edition: "4.10.0", locale: "en")
    identity = collection::Identity.new(
      canonical: canonical, aliases: alias_list, content_hash: "hash-#{id}"
    )
    variant = collection::Variant.new(
      edition: edition, locale: locale, language: locale, script: "Latn",
      stage: "in-force"
    )
    metadata = anchor ? { "anchor" => anchor } : {}
    collection::InformationNode.new(
      id: id, kind: kind, title: title, identity: identity,
      variant: variant, metadata: metadata
    )
  end

  it "resolves every kind in models.yml to a registered node family" do
    kinds = NextGraph::GraphKinds.load(File.join(NextGraph::ROOT, "models.yml"))
    unresolved = kinds.select { |kind| NextGraph::NodeFamilies.for_kind(kind.kind).nil? }
    expect(unresolved.map(&:kind)).to eq([])
    expect(NextGraph::NodeFamilies.names).to include(
      "document", "bibliography", "identifier", "concept", "schema", "math", "data"
    )
    expect(NextGraph::NodeFamilies.for_kind("ceradoc:document@1").name).to eq("document")
    expect(NextGraph::NodeFamilies.for_kind("relaton:bibdata@1").name).to eq("bibliography")
    expect(NextGraph::NodeFamilies.for_kind("pubid:pfs@1").name).to eq("identifier")
    expect(NextGraph::NodeFamilies.for_kind("glossarist:concept@3").name).to eq("concept")
    expect(NextGraph::NodeFamilies.for_kind("express:schema@1").name).to eq("schema")
    expect(NextGraph::NodeFamilies.for_kind("unknown:thing@1")).to be_nil
  end

  it "builds the node contract of a collection node with a stable address and variants" do
    pub = node(id: "s4-en", kind: "publication", title: "IHO S-4",
               canonical: "urn:collection:s4", anchor: "s4-en",
               alias_list: ["s4"])
    graph = collection::Graph.new(nodes: [pub], relations: [], metadata: {})

    contract = NextGraph::NodeContract.build(pub, graph: graph)

    expect(contract.id).to eq("s4-en")
    expect(contract.kind).to eq("publication")
    expect(contract.family.name).to eq("document")
    expect(contract.address).to eq("urn:collection:s4")
    expect(contract.aliases).to eq(["s4"])
    expect(contract.variants).to include("edition" => "4.10.0", "locale" => "en")
    expect(contract.title).to eq("IHO S-4")
    expect(contract.content_hash).to eq("hash-s4-en")
    expect(contract.attributes).to eq("anchor" => "s4-en")
    expect(contract.to_report["schema_version"]).to eq("1")
  end

  it "falls back to the authored anchor and node address when no canonical identity exists" do
    anchored = node(id: "sec-1", kind: "section", title: "Section 1",
                    canonical: nil, anchor: "sec-1")
    plain = node(id: "clause-1", kind: "clause", title: "Clause 1",
                 canonical: nil, anchor: nil)
    expect(NextGraph::NodeContract.build(anchored).address).to eq("anchor:sec-1")
    expect(NextGraph::NodeContract.build(plain).address)
      .to eq("node:clause/clause-1")
  end

  it "normalizes typed relations (contains, resolves, cites, derived-from, attaches)" do
    publication = node(id: "pub", kind: "publication", title: "Pub",
                       canonical: "urn:collection:demo")
    section = node(id: "sec", kind: "section", title: "Section",
                   canonical: "urn:collection:demo#section:1")
    bib = node(id: "bib", kind: "document", title: "Bib",
               canonical: "urn:collection:demo#bib")
    amendment = node(id: "amend", kind: "update-record", title: "Amendment",
                     canonical: "urn:collection:demo#amendment:1")
    relation = lambda do |type, from, to|
      collection::Relation.new(type: type, from: from, to: to, order: 1)
    end
    graph = collection::Graph.new(
      nodes: [publication, section, bib, amendment],
      relations: [
        relation.call("contains", publication.id, section.id),
        relation.call("xref", section.id, bib.id),
        relation.call("cite", section.id, bib.id),
        relation.call("amends", amendment.id, section.id),
        relation.call("attachment-of", bib.id, section.id),
      ],
      metadata: {},
    )

    relations = NextGraph::NodeContract.build(section, graph: graph).relations
    expect(relations.map(&:type).sort).to eq(%w[cites resolves])
    amendment_relations = NextGraph::NodeContract.build(amendment, graph: graph).relations
    expect(amendment_relations.map(&:type)).to eq(["derived-from"])
    expect(amendment_relations.first.target_id).to eq("sec")
    publication_relations = NextGraph::NodeContract.build(publication, graph: graph).relations
    expect(publication_relations.first.type).to eq("contains")
  end

  it "builds the node contract of a next-graph graph object" do
    model = NextGraph::GraphModel.new(
      id: "doc-1", kind: "metanorma:document@1",
      attributes: NextGraph::GraphRecord.from(
        "title" => "Doc 1", "anchor" => "doc-1", "canonical" => "urn:doc:1",
        "variant" => { "edition" => "2", "locale" => "fr" }
      ),
      aliases: ["doc-alias"],
    )
    contract = NextGraph::NodeContract.build(model)
    expect(contract.family.name).to eq("document")
    expect(contract.address).to eq("urn:doc:1")
    expect(contract.title).to eq("Doc 1")
    expect(contract.aliases).to eq(["doc-alias"])
    expect(contract.variants).to eq("edition" => "2", "locale" => "fr")
  end
end
