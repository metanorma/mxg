# frozen_string_literal: true

require "spec_helper"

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
    scope = clauses.find { |node| node.title == "Scope" }
    expect(scope.metadata["model_id"]).to be_nil
  end
end
