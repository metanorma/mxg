# frozen_string_literal: true

require "spec_helper"
require "relaton"

RSpec.describe NextGraph::MetanormaProcessor::CollectionGraph do
  def section(title, level:, id: nil, children: [], attributes: nil)
    Ceradoc::CoreModel::SectionElement.new(
      id: id, title: title, level: level, children: children,
      attributes: attributes,
    )
  end

  def metadata_entry(key, value)
    Ceradoc::CoreModel::MetadataEntry.new(key: key, value: value)
  end

  let(:document) do
    metadata = Ceradoc::CoreModel::Metadata.new(
      entries: [
        metadata_entry("docnumber", "hdr-faq"),
        metadata_entry("doctype", "application-note"),
        metadata_entry("status", "published"),
        metadata_entry("docidentifierx", "PDFa AN hdr-faq:2025 (1.0.0)"),
        metadata_entry("language", "en"),
      ],
    )
    Ceradoc::CoreModel::DocumentElement.new(
      title: "FAQ on HDR in PDF",
      attributes: metadata,
      children: [
        section("Scope", level: 1),
        section("Terms and definitions", level: 1,
                children: [section("HDR", level: 2),
                           section("ICC.1", level: 2)]),
        section("A-101 Purpose", level: 1, id: "A-101"),
        section("FAQ", level: 1,
                children: [section(
                  "Is it valid for JPEG 1 or ICC.1 color profiles?",
                  level: 2
                )]),
      ],
    )
  end

  let(:document_model) do
    NextGraph::GraphModel.new(
      id: "parsed/pdfa-documents/an-hdr-faq",
      kind: "ceradoc:document@1",
      content: document,
      attributes: NextGraph::GraphRecord.new(
        [["source_id", "pdfa-documents/an-hdr-faq"]]
      ),
      aliases: ["ISO 32000-2"],
    )
  end

  subject(:graph) do
    described_class.new(
      documents: [document_model], collection: "pdfa", edition: "current"
    ).build
  end

  it "builds document nodes from the document header" do
    doc = graph.nodes.find { |node| node.kind == "document" }
    expect(doc).not_to be_nil
    expect(doc.id).to eq("document-hdr-faq-en")
    expect(doc.canonical_id).to eq("urn:collection:pdfa:document:hdr-faq")
    expect(doc.title).to eq("FAQ on HDR in PDF")
    expect(doc.metadata["doctype"]).to eq("application-note")
    expect(doc.metadata["docnumber"]).to eq("hdr-faq")
    expect(doc.metadata["status"]).to eq("published")
    expect(doc.aliases).to include("ISO 32000-2")
    expect(doc.aliases).to include("PDFa AN hdr-faq:2025 (1.0.0)")
    expect(doc.payload.ref).to eq("pdfa-documents/an-hdr-faq")
    expect(graph.nodes.map(&:kind)).not_to include("publication")
  end

  it "builds clause nodes only for structural sections" do
    clauses = graph.nodes.select { |node| node.kind == "clause" }
    titles = clauses.map(&:title)
    expect(titles).to include("Terms and definitions")
    expect(titles).to include("A-101 Purpose")
    expect(titles).not_to include("HDR")
    expect(titles).not_to include("ICC.1")
  end

  it "omits a number not owned by the document and bounds clause ids" do
    clauses = graph.nodes.select { |node| node.kind == "clause" }
    numbered = clauses.find { |node| node.title == "A-101 Purpose" }
    expect(numbered.metadata["number"]).to eq("A-101")
    question = clauses.find do |node|
      node.title.start_with?("Is it valid")
    end
    expect(question).not_to be_nil
    expect(question.metadata["number"]).to be_nil
    expect(question.id.length).to be < 80
  end

  it "records the source document model element id on clause nodes" do
    clauses = graph.nodes.select { |node| node.kind == "clause" }
    numbered = clauses.find { |node| node.title == "A-101 Purpose" }
    expect(numbered.metadata["model_id"]).to eq("A-101")
    expect(numbered.metadata["anchor"]).to eq("A-101")
    expect(numbered.aliases).to include("A-101")
    scope = clauses.find { |node| node.title == "Scope" }
    expect(scope.metadata["model_id"]).to be_nil
  end

  describe "the spine collection" do
    def bibdata(title:, identifier:, edition: "4.10.0")
      Relaton::Bib::Bibdata.from_yaml(<<~YAML)
        title:
          - language: en
            type: title-main
            content: #{title}
        type: standard
        docidentifier:
          - type: iho
            primary: true
            content: #{identifier}
        edition:
          content: "#{edition}"
        language:
          - en
      YAML
    end

    def spine_document(source_id:, title:)
      document = Ceradoc::CoreModel::DocumentElement.new(
        title: title,
        children: [section("Scope", level: 1)],
      )
      NextGraph::GraphModel.new(
        id: source_id, kind: "ceradoc:document@1", content: document,
        attributes: NextGraph::GraphRecord.new(
          [["source_id", source_id], ["relative_path", "#{source_id}.adoc"],
           ["flavor", "standoc"]]
        ),
      )
    end

    let(:part_a) { bibdata(title: "Regulations", identifier: "IHO S-4 Part A") }
    let(:part_b) do
      bibdata(title: "Chart Specifications", identifier: "IHO S-4 Part B")
    end

    subject(:spine) do
      described_class.new(
        bibdata: bibdata(title: "IHO S-4", identifier: "IHO S-4 (all parts)"),
        parts: [part_a, part_b],
        documents: [
          spine_document(source_id: "part-a/a-100", title: "S-4 Section 100"),
          spine_document(source_id: "part-b/b-100", title: "S-4 Section 100"),
        ],
        collection: "iho-s4", edition: "4.10.0",
      ).build
    end

    it "builds publication -> edition -> part -> clause from the records and PubID parts" do
      publication = spine.nodes.find { |node| node.kind == "publication" }
      edition = spine.nodes.find { |node| node.kind == "edition" }
      parts = spine.nodes.select { |node| node.kind == "part" }

      expect(publication.id).to eq("iho-s4-en")
      expect(publication.canonical_id).to eq("urn:collection:iho-s4")
      expect(publication.title).to eq("IHO S-4")
      expect(edition.id).to eq("edition-4.10.0-en")
      expect(edition.canonical_id).to eq("urn:collection:iho-s4:edition:4.10.0")
      expect(parts.map(&:id)).to eq(%w[part-a-en part-b-en])
      expect(parts.map(&:canonical_id)).to eq(
        %w[urn:collection:iho-s4:part:a urn:collection:iho-s4:part:b]
      )
      expect(parts.map { |node| node.metadata["partnumber"] }).to eq(%w[A B])
      expect(parts.map(&:title)).to eq(
        ["Part A: Regulations", "Part B: Chart Specifications"]
      )
      expect(parts.map { |node| node.payload.ref }).to eq(
        %w[part-a/a-100 part-b/b-100]
      )

      edition_relation = spine.relations.find { |rel| rel.role == "edition" }
      expect([edition_relation.from, edition_relation.to, edition_relation.order])
        .to eq([publication.id, edition.id, 1])
      part_relations = spine.relations.select { |rel| rel.role == "part" }
      expect(part_relations.map(&:to)).to eq(%w[part-a-en part-b-en])
      expect(part_relations.map(&:order)).to eq([1, 2])

      clauses = spine.nodes.select { |node| node.kind == "clause" }
      expect(clauses.map(&:title)).to eq(%w[Scope Scope])
      expect(spine.relations.count { |rel| rel.role == "clause" }).to eq(2)
    end

    it "attaches a section leaf per document of a multi-document part" do
      first = spine_document(source_id: "part-a/a-100",
                             title: "S-4 Section 100")
      second = spine_document(source_id: "part-a/a-200",
                              title: "S-4 Section 200")
      set = NextGraph::GraphModel.new(
        id: "parsed-documents", kind: "metanorma:document-set@1",
        content: [first, second], children: [first, second],
      )
      built = described_class.new(
        bibdata: bibdata(title: "IHO S-4", identifier: "IHO S-4 (all parts)"),
        parts: [part_a], documents: [set],
        collection: "iho-s4", edition: "4.10.0",
      ).build

      sections = built.nodes.select { |node| node.kind == "section" }
      expect(sections.map(&:id)).to eq(
        %w[part-a-section-100-en part-a-section-200-en]
      )
      expect(sections.map { |node| node.payload&.ref }).to eq(
        %w[part-a/a-100 part-a/a-200]
      )
      expect(sections.map { |node| node.metadata["number"] }).to eq(%w[100 200])
      clauses = built.nodes.select { |node| node.kind == "clause" }
      expect(clauses.map(&:title)).to eq(%w[Scope Scope])
      expect(built.relations.count { |rel| rel.role == "section" }).to eq(2)
    end

    it "matches a part by a descriptor segment, not a substring of another part" do
      iso = lambda do |identifier|
        Relaton::Bib::Bibdata.from_yaml(<<~YAML)
          title:
            - language: en
              type: title-main
              content: Part #{identifier}
          type: collection
          docidentifier:
            - type: iso
              primary: true
              content: #{identifier}
          language:
            - en
        YAML
      end
      built = described_class.new(
        bibdata: iso.call("SRL"),
        parts: [iso.call("10303-50"), iso.call("10303-501")],
        documents: [
          spine_document(source_id: "iso-10303-50/document", title: "Part 50"),
          spine_document(source_id: "iso-10303-501/document", title: "Part 501"),
        ],
        collection: "srl", edition: "12",
      ).build

      parts = built.nodes.select { |node| node.kind == "part" }
      clause_relations = built.relations.select { |rel| rel.role == "clause" }

      aggregate_failures do
        expect(parts.map(&:id)).to eq(%w[part-50-en part-501-en])
        expect(clause_relations.map(&:from)).to eq(%w[part-50-en part-501-en])
        expect(built.nodes.map(&:id).uniq.size).to eq(built.nodes.size)
        expect(parts.map { |node| node.payload.ref })
          .to eq(%w[iso-10303-50/document iso-10303-501/document])
      end
    end
  end

  describe "schema sets (#91)" do
    let(:html_child) do
      NextGraph::GraphModel.new(
        id: "schema-sets/iso-10303-44/schema-docs-html/product_structure_schema",
        kind: "file:metanorma+html",
        path: "/tmp/doc_product_structure_schema.html",
        attributes: NextGraph::GraphRecord.new([
          ["schema_id", "product_structure_schema"],
          ["relative_path", "product_structure_schema/doc_product_structure_schema.html"],
          ["source_id", "schema-sets/iso-10303-44/schema-docs-html/product_structure_schema"],
        ]),
      )
    end

    let(:html_set) do
      NextGraph::GraphModel.new(
        id: "schema-sets/iso-10303-44/schema-docs-html",
        kind: "metanorma:html-set@1",
        children: [html_child],
      )
    end

    let(:plain_set) do
      child = NextGraph::GraphModel.new(
        id: "plain-schemas/product_structure_schema",
        kind: "file:exp",
        path: "/tmp/plain_schemas/resources/product_structure_schema/product_structure_schema.exp",
        attributes: NextGraph::GraphRecord.new([
          ["schema_id", "product_structure_schema"],
          ["relative_path", "resources/product_structure_schema/product_structure_schema.exp"],
        ]),
      )
      NextGraph::GraphModel.new(
        id: "schema-sets/iso-10303-44/plain-schemas",
        kind: "express:plain-schema-set@1",
        root: "/tmp/plain_schemas",
        children: [child],
      )
    end

    subject(:schema_graph) do
      described_class.new(
        documents: [], collection: "smol", edition: "12",
        schema_sets: [html_set, plain_set],
      ).build
    end

    it "adds schema-set and schema-document nodes with attachment metadata" do
      set = schema_graph.nodes.find { |node| node.kind == "schema-set" }
      expect(set).not_to be_nil
      expect(set.metadata["schema_set"]).to eq("iso-10303-44")
      expect(set.metadata["number"]).to eq("44")
      expect(set.title).to eq("ISO 10303-44 schema set")

      doc = schema_graph.nodes.find { |node| node.kind == "schema-document" }
      expect(doc).not_to be_nil
      expect(doc.title).to eq("product_structure_schema")
      expect(doc.metadata["relative_path"])
        .to eq("schema_docs/product_structure_schema/doc_product_structure_schema.html")
      expect(doc.metadata["plain_schema"])
        .to eq("plain_schemas/resources/product_structure_schema/product_structure_schema.exp")
      expect(doc.payload.ref)
        .to eq("schema-sets/iso-10303-44/schema-docs-html/product_structure_schema")

      relations = schema_graph.relations.select { |relation| relation.from == set.id }
      expect(relations.map(&:to)).to eq([doc.id])
      expect(relations.first.role).to eq("schema-document")
      expect(set.metadata["schema_documents"].first["relative_path"])
        .to eq("schema_docs/product_structure_schema/doc_product_structure_schema.html")
    end

    it "attaches a schema set to the matching part when one exists" do
      bibdata = Relaton::Bib::Bibdata.from_yaml(<<~YAML)
        title:
          - language: en
            type: title-main
            content: Part 44
        type: standard
        docidentifier:
          - type: iso
            primary: true
            content: ISO 10303-44
        edition:
          content: "6"
        language:
          - en
      YAML
      document = Ceradoc::CoreModel::DocumentElement.new(
        title: "Part 44", children: [section("Scope", level: 1)],
      )
      part = NextGraph::GraphModel.new(
        id: "part-44/part", kind: "ceradoc:document@1", content: document,
        attributes: NextGraph::GraphRecord.new(
          [["source_id", "part-44/part"], ["relative_path", "part-44.adoc"],
           ["flavor", "standoc"]]
        ),
      )
      graph = described_class.new(
        bibdata: bibdata, parts: [bibdata], documents: [part],
        collection: "smol", edition: "12",
        schema_sets: [html_set, plain_set],
      ).build
      part_node = graph.nodes.find { |node| node.kind == "part" }
      set_node = graph.nodes.find { |node| node.kind == "schema-set" }
      expect(graph.relations.any? do |relation|
        relation.from == part_node.id && relation.to == set_node.id
      end).to be(true)
    end
  end

end