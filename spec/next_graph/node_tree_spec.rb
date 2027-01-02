# frozen_string_literal: true

require "spec_helper"
require "ceradoc"
require "expressir"
require "metanorma/standoc/document"

RSpec.describe "model-tree expand/collapse — node contract zip/unzip (#14/#27)" do
  def fixtures_path
    File.expand_path("fixtures/plugins", __dir__)
  end

  def ceradoc_document
    Ceradoc.parse(<<~ADOC, format: :asciidoc)
      = Demo Standard

      Preamble paragraph.

      == Scope

      A paragraph.

      [[tables-1]]
      .Table title
      |===
      |A |B
      |===

      [stem]
      ++++
      x^2 + 1
      ++++

      == Terms and definitions

      [glossary]
      alpha:: The first term.
    ADOC
  end

  def nested_ceradoc_document
    Ceradoc.parse(<<~ADOC, format: :asciidoc)
      = Nested Demo

      == Section

      === Subsection

      Deep paragraph.
    ADOC
  end

  def standoc_document
    Metanorma::Standoc::Document::Root.from_xml(<<~XML)
      <metanorma xmlns="http://riboseinc.com/isoxml">
        <bibdata type="standard">
          <title language="en" type="title-main">Demo Standard</title>
          <docidentifier type="ISO" primary="true">ISO 1:2020</docidentifier>
        </bibdata>
        <sections>
          <clause id="c1" anchor="c1"><title>Scope</title>
            <table id="t1" anchor="t1"><name>Table 1</name>
              <tbody><tr><td>A</td></tr></tbody></table>
            <formula id="f1" anchor="f1"><stem type="AsciiMath">x^2</stem></formula>
          </clause>
          <terms id="terms" anchor="terms"><title>Terms and definitions</title>
            <term id="term-one" anchor="term-one">
              <preferred><expression><name>term one</name></expression></preferred>
            </term>
          </terms>
        </sections>
      </metanorma>
    XML
  end

  def expressir_schema
    Expressir::Express::Parser
      .from_file(File.join(fixtures_path, "mini.exp"))
      .schemas.first
  end

  def find_node(node, reference)
    return node if node.contract.id.to_s == reference.to_s ||
                   node.contract.address.to_s == reference.to_s

    node.children.each do |child|
      found = find_node(child, reference)
      return found if found
    end
    nil
  end

  describe "unzip (expand)" do
    it "explodes a typed model tree into node contracts preserving payloads and fields" do
      document = ceradoc_document
      tree = NextGraph::NodeTree.unzip(document)

      expect(tree).to be_a(Enumerable)
      expect(tree.roots.size).to eq(1)
      expect(tree.root.payload).to equal(document)
      expect(tree.root.contract).to be_a(NextGraph::NodeContract)
      expect(tree.contract).to equal(tree.root.contract)
      expect(tree.contract.address).to eq(tree.root.contract.address)
      expect(tree.to_a).to all(be_a(NextGraph::NodeContract))
      expect(tree.size).to eq(tree.contracts.size)
      expect(tree.map(&:id)).to eq(tree.contracts.map(&:id))

      tree.each do |contract|
        expect(contract.payload).not_to be_nil
        expect(contract.schema).to be_a(String)
        expect(contract.schema).not_to be_empty
        expect(contract.family).to be_a(NextGraph::NodeFamily)
        expect(contract.validation).to be_a(Array)
        expect(contract.provenance).to be_a(Hash)
        expect(contract.content_hash).to match(/\A[0-9a-f]{64}\z/)
      end

      kinds = tree.map(&:kind)
      expect(kinds).to include(
        "ceradoc:document@1", "metanorma:section@1", "metanorma:paragraph@1",
        "metanorma:table@1", "metanorma:formula@1", "metanorma:term@1",
      )
      table = tree.contracts.find { |node| node.kind == "metanorma:table@1" }
      expect(table.payload).to be_a(Ceradoc::CoreModel::Table)
      expect(table.title).to eq("Table title")
      term = tree.contracts.find { |node| node.kind == "metanorma:term@1" }
      expect(term.title).to eq("alpha")
      expect(term.payload).to be_a(Ceradoc::CoreModel::DefinitionItem)
      expect(tree.map(&:address).uniq.size).to eq(tree.size)
    end

    it "exposes expand/unzip through the contract, adapter and tree surfaces" do
      document = ceradoc_document
      tree = NextGraph::NodeTree.unzip(document)

      expanded = NextGraph::NodeTree.expand(document)
      expect(expanded.map(&:address)).to eq(tree.map(&:address))
      expect(expanded.map(&:kind)).to eq(tree.map(&:kind))

      contract_tree = NextGraph::NodeContract.expand(document)
      expect(contract_tree.map(&:id)).to eq(tree.map(&:id))
      expect(NextGraph::NodeContract.unzip(document).size).to eq(tree.size)

      adapter = NextGraph::NodeAdapters::Document.new
      expect(adapter.expand(document).map(&:id)).to eq(tree.map(&:id))
      expect(adapter.unzip(document).size).to eq(tree.size)

      root_contract = NextGraph::NodeContract.build(document)
      expect(root_contract.expand.map(&:id)).to eq(tree.map(&:id))
    end

    it "emits typed contains relations whose targets are child node contracts" do
      tree = NextGraph::NodeContract.expand(ceradoc_document)
      ids = tree.map(&:id)

      tree.each do |contract|
        next if contract.relations.empty?

        expect(contract.relations.map(&:type)).to all(eq("contains"))
        expect(contract.relations.map(&:target_id)).to all(be_a(String))
        expect(ids).to include(*contract.relations.map(&:target_id))
        orders = contract.relations.map(&:order)
        expect(orders).to eq(orders.sort)
      end

      root = tree.contract
      direct_children = root.relations.map(&:target_id)
      expect(direct_children).not_to be_empty
      direct_children.each do |child_id|
        expect(tree.find(child_id)).not_to be_nil
      end
    end

    it "keeps addresses stable across expansions and resolves them by id or address" do
      document = ceradoc_document
      first = NextGraph::NodeContract.expand(document)
      second = NextGraph::NodeContract.expand(document)

      expect(first.map { |node| [node.id, node.address] })
        .to eq(second.map { |node| [node.id, node.address] })

      table = first.contracts.find { |node| node.kind == "metanorma:table@1" }
      expect(first.find(table.id)).to equal(table)
      expect(first.find(table.address)).to equal(table)
      expect(first[table.address]).to equal(table)
      expect(first.find("no-such-node")).to be_nil
    end

    it "selects at any grain across families with typed model payloads" do
      tree = NextGraph::NodeContract.expand(standoc_document)

      expect(tree.select { |node| node.kind == "metanorma:clause@1" }.map(&:title))
        .to eq(["Scope"])
      term = tree.find("anchor:term-one")
      expect(term.kind).to eq("metanorma:term@1")
      expect(term.payload).to be_a(Metanorma::Standoc::Document::Terms::Term)
      table = tree.contracts.find { |node| node.kind == "metanorma:table@1" }
      expect(table.payload)
        .to be_a(Metanorma::Document::Components::Tables::TableBlock)
      formula = tree.contracts.find { |node| node.kind == "metanorma:formula@1" }
      expect(formula.payload)
        .to be_a(Metanorma::Document::Components::AncillaryBlocks::FormulaBlock)
      bib = tree.contracts.find { |node| node.kind == "relaton:bibdata@1" }
      expect(bib.payload).to be_a(Relaton::Bib::ItemData)

      schema_tree = NextGraph::NodeContract.expand(expressir_schema)
      entity = schema_tree.contracts.find { |node| node.kind == "express:entity@1" }
      expect(entity.payload).to be_a(Expressir::Model::Declarations::Entity)
    end

    it "raises a resolution error for a model with no adapter" do
      expect { NextGraph::NodeTree.unzip(Object.new) }
        .to raise_error(NextGraph::GraphResolutionError, /cannot unzip/)
    end
  end

  describe "zip (collapse)" do
    it "round-trips an expanded tree back to the typed model root" do
      document = ceradoc_document
      tree = NextGraph::NodeContract.expand(document)
      zipped = NextGraph::NodeContract.zip(tree.to_a)

      expect(zipped.roots.size).to eq(1)
      expect(zipped.root.contract).to equal(tree.contract)
      expect(zipped.root.children.map(&:contract))
        .to eq(tree.root.children.map(&:contract))
      expect(zipped.model).to equal(document)
      expect(zipped.contract.address).to eq(tree.contract.address)
    end

    it "re-nests selected contracts under their parent through contains" do
      tree = NextGraph::NodeContract.expand(ceradoc_document)
      section = tree.contracts.find { |node| node.kind == "metanorma:section@1" }
      paragraph_id = section.relations.map(&:target_id).find do |id|
        tree.find(id)&.kind == "metanorma:paragraph@1"
      end
      paragraph = tree.find(paragraph_id)
      expect(section.relations.map(&:target_id)).to include(paragraph.id)

      zipped = NextGraph::NodeContract.zip([section, paragraph])
      expect(zipped.roots.size).to eq(1)
      expect(zipped.root.contract).to equal(section)
      expect(zipped.root.children.map(&:contract)).to eq([paragraph])
      expect(zipped.root.children.first.payload).to equal(paragraph.payload)
      expect(zipped.model).to equal(section.payload)
      expect(zipped.model).to be_a(Ceradoc::CoreModel::SectionElement)
    end

    it "nests a selected descendant under its nearest selected ancestor" do
      tree = NextGraph::NodeContract.expand(nested_ceradoc_document)
      root = tree.roots.first
      section_node = root.children.find { |node| node.contract.kind == "metanorma:section@1" }
      subsection_node = section_node.children.find do |node|
        node.contract.title == "Subsection"
      end
      paragraph_node = subsection_node.children.find do |node|
        node.contract.kind == "metanorma:paragraph@1"
      end

      zipped = NextGraph::NodeTree.zip([section_node, paragraph_node])
      expect(zipped.roots.size).to eq(1)
      expect(zipped.root.contract).to equal(section_node.contract)
      expect(zipped.root.children.map(&:contract))
        .to eq([paragraph_node.contract])
      expect(zipped.root.children.first.payload)
        .to equal(paragraph_node.contract.payload)
      expect(zipped.model).to equal(section_node.contract.payload)
      expect(zipped.size).to eq(2)
    end

    it "composes multiple selected roots into a typed container" do
      document = ceradoc_document
      tree = NextGraph::NodeContract.expand(document)
      paragraphs = tree.select { |node| node.kind == "metanorma:paragraph@1" }
      expect(paragraphs.size).to be >= 2

      zipped = NextGraph::NodeContract.zip(paragraphs)
      expect(zipped.roots.size).to eq(paragraphs.size)
      expect(zipped.model).to be_a(Ceradoc::CoreModel::DocumentElement)
      expect(zipped.model.children.size).to eq(paragraphs.size)
      expect(zipped.model.children.map(&:class))
        .to eq(paragraphs.map { |node| node.payload.class })
      expect(zipped.map(&:payload))
        .to eq(paragraphs.map(&:payload))
    end

    it "accepts typed models directly and preserves their node contracts" do
      tree = NextGraph::NodeContract.expand(ceradoc_document)
      sections = tree.select { |node| node.kind == "metanorma:section@1" }
      expect(sections.size).to be >= 2

      zipped = NextGraph::NodeTree.zip(sections.map(&:payload))
      expect(zipped.model).to be_a(Ceradoc::CoreModel::DocumentElement)
      expect(zipped.model.children).to eq(sections.map(&:payload))
      expect(zipped.map(&:payload)).to eq(sections.map(&:payload))
      expect(zipped.map(&:address)).to eq(sections.map(&:address))
    end

    it "collapses a selected subset of a tree to its composed model" do
      tree = NextGraph::NodeContract.expand(ceradoc_document)
      sections = tree.select { |node| node.kind == "metanorma:section@1" }

      model = tree.zip(sections)
      expect(model).to be_a(Ceradoc::CoreModel::DocumentElement)
      expect(model.children).to eq(sections.map(&:payload))
      expect(tree.zip).to equal(tree.root.payload)
    end

    it "support collapsing through the adapter surface" do
      document = ceradoc_document
      adapter = NextGraph::NodeAdapters::Document.new
      tree = adapter.expand(document)
      sections = tree.select { |node| node.kind == "metanorma:section@1" }
      collapsed = adapter.zip(sections)
      expect(collapsed).to be_a(NextGraph::NodeTree)
      expect(collapsed.model).to be_a(Ceradoc::CoreModel::DocumentElement)
      expect(collapsed.map(&:payload)).to eq(sections.map(&:payload))
    end
  end
end
