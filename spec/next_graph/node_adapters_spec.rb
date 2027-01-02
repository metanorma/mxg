# frozen_string_literal: true

require "spec_helper"
require "ceradoc"
require "relaton/bib"
require "pubid"
require "glossarist"
require "expressir"
require "plurimath"
require "unitsml"
require "lutaml/model"
require "lutaml/lml"

RSpec.describe "node-family adapters (#14/#27)" do
  def fixtures_path
    File.expand_path("fixtures/plugins", __dir__)
  end

  def ceradoc_document
    Ceradoc.parse(<<~ADOC, format: :asciidoc)
      = Demo Standard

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

  def standoc_document
    require "metanorma/standoc/document"
    Metanorma::Standoc::Document::Root.from_xml(<<~XML)
      <metanorma xmlns="http://riboseinc.com/isoxml">
        <bibdata type="standard">
          <title language="en" type="title-main">Demo Standard</title>
          <docidentifier type="ISO" primary="true">ISO 1:2020</docidentifier>
          <language>en</language>
          <edition>2</edition>
        </bibdata>
        <sections>
          <clause id="c1" anchor="c1"><title>Scope</title>
            <p id="p1">Hello <em>world</em></p>
            <table id="t1" anchor="t1"><name>Table 1</name>
              <tbody><tr><td>A</td></tr></tbody></table>
            <formula id="f1" anchor="f1"><stem type="AsciiMath">x^2</stem></formula>
            <note id="n1"><p>Note text</p></note>
            <example id="e1"><p>Example text</p></example>
          </clause>
          <terms id="terms" anchor="terms"><title>Terms and definitions</title>
            <term id="term-one" anchor="term-one">
              <preferred><expression><name>term one</name></expression></preferred>
              <definition><verbal-definition><p>A definition.</p></verbal-definition></definition>
            </term>
          </terms>
        </sections>
      </metanorma>
    XML
  end

  let(:relaton_bibdata) do
    Relaton::Bib::Bibdata.from_yaml(<<~YAML)
      title:
        - language: en
          type: title-main
          content: Demo Standard
      type: standard
      docidentifier:
        - type: ISO
          primary: true
          content: ISO 1:2020
      edition:
        content: "3"
      language: [en]
    YAML
  end

  let(:pubid_identifier) { Pubid::Iso.parse("ISO 1:2020") }

  let(:glossarist_concept) do
    Glossarist::V1::Concept
      .from_yaml(File.read(File.join(fixtures_path, "glossarist/concept-alpha.yaml")))
      .to_managed_concept
  end

  let(:expressir_schema) do
    Expressir::Express::Parser
      .from_file(File.join(fixtures_path, "mini.exp"))
      .schemas.first
  end

  let(:plurimath_formula) { Plurimath::Math.parse("x^2 + 1", :asciimath) }

  let(:unitsml_unit) do
    Unitsml::Model::Unit.new(
      id: "U1",
      name: Unitsml::Model::Units::Name.new(name: "metre"),
    )
  end

  describe NextGraph::NodeAdapters do
    it "registers an adapter for every family and resolves every kind in models.yml" do
      kinds = NextGraph::GraphKinds.load(File.join(NextGraph::ROOT, "models.yml"))
      expect(kinds.select { |kind| NextGraph::NodeFamilies.for_kind(kind.kind).nil? }).to eq([])
      expect(kinds.select { |kind| NextGraph::NodeFamilies.adapter_for_kind(kind.kind).nil? }).to eq([])

      expect(described_class.adapters.map(&:family_name)).to include(
        "document", "bibliography", "identifier", "concept", "schema",
        "math", "data"
      )
      expect(described_class.adapter_for_model(ceradoc_document))
        .to be_a(NextGraph::NodeAdapters::Document)
      expect(described_class.adapter_for_model(relaton_bibdata))
        .to be_a(NextGraph::NodeAdapters::Relaton)
      expect(described_class.adapter_for_model(pubid_identifier))
        .to be_a(NextGraph::NodeAdapters::Pubid)
      expect(described_class.adapter_for_model(glossarist_concept))
        .to be_a(NextGraph::NodeAdapters::Glossarist)
      expect(described_class.adapter_for_model(expressir_schema))
        .to be_a(NextGraph::NodeAdapters::Expressir)
      expect(described_class.adapter_for_model(plurimath_formula))
        .to be_a(NextGraph::NodeAdapters::Plurimath)
      expect(described_class.adapter_for_model(unitsml_unit))
        .to be_a(NextGraph::NodeAdapters::Unitsml)
    end

    it "routes kind references to the adapter of their namespace" do
      expect(NextGraph::NodeFamilies.for_kind("ceradoc:document@1").adapter)
        .to be_a(NextGraph::NodeAdapters::Document)
      expect(NextGraph::NodeFamilies.for_kind("relaton:bibdata@1").adapter)
        .to be_a(NextGraph::NodeAdapters::Relaton)
      expect(NextGraph::NodeFamilies.for_kind("pubid:pfs@1").adapter)
        .to be_a(NextGraph::NodeAdapters::Pubid)
      expect(NextGraph::NodeFamilies.for_kind("glossarist:concept@3").adapter)
        .to be_a(NextGraph::NodeAdapters::Glossarist)
      expect(NextGraph::NodeFamilies.for_kind("express:schema@1").adapter)
        .to be_a(NextGraph::NodeAdapters::Expressir)
      expect(NextGraph::NodeFamilies.adapter_for_kind("plurimath:formula@1"))
        .to be_a(NextGraph::NodeAdapters::Plurimath)
      expect(NextGraph::NodeFamilies.adapter_for_kind("unitsml:unit@1"))
        .to be_a(NextGraph::NodeAdapters::Unitsml)
      expect(NextGraph::NodeFamilies.adapter_for_kind("openapi:document@3.1"))
        .to be_a(NextGraph::NodeAdapters::LutamlData)
    end

    it "reports unknown kinds and unadapted models as diagnostics" do
      expect(NextGraph::NodeFamilies.for_kind("unknown:thing@1")).to be_nil
      expect(NextGraph::NodeFamilies.adapter_for_kind("unknown:thing@1")).to be_nil

      graph_object = NextGraph::GraphModel.new(id: "x", kind: "unknown:thing@1")
      expect { NextGraph::NodeContract.build(graph_object) }
        .to raise_error(NextGraph::GraphResolutionError, /no registered node family/)
      expect { NextGraph::NodeContract.build(Object.new) }
        .to raise_error(ArgumentError, /cannot build a node contract/)

      adapter = NextGraph::NodeAdapters::Document.new
      diagnostics = adapter.validate(ceradoc_document, kind: "unknown:thing@1")
      expect(diagnostics.map { |entry| entry["code"] })
        .to include("mxg:node/unknown-family")
    end

    it "registers a custom node family through the registry (OCP)" do
      model_class = Class.new(Lutaml::Model::Serializable) do
        attribute :id, :string
        attribute :label, :string
        key_value do
          map "id", to: :id
          map "label", to: :label
        end
      end
      adapter_class = Class.new(NextGraph::NodeAdapters::Base) do
        define_method(:family_name) { "test-custom" }
        define_method(:namespaces) { ["testcustom"] }
        define_method(:description) { "test custom family" }
        define_method(:handles_model?) { |model| model.is_a?(model_class) }
        define_method(:kind_for) do |_model, hint: nil|
          hint.to_s.empty? ? "testcustom:record@1" : hint.to_s
        end
        define_method(:title) { |model| model.label.to_s }
      end

      saved_families = NextGraph::NodeFamilies.registered_families.dup
      saved_adapters = NextGraph::NodeAdapters.registry.dup
      begin
        NextGraph::NodeFamilies.register_adapter(adapter_class)
        family = NextGraph::NodeFamilies.for_kind("testcustom:record@1")
        expect(family.name).to eq("test-custom")
        expect(family.namespaces).to include("testcustom")
        expect(NextGraph::NodeFamilies.adapter_for_kind("testcustom:record@1"))
          .to be_a(adapter_class)

        model = model_class.new(id: "r1", label: "Custom Record")
        contract = NextGraph::NodeContract.build(model)
        expect(contract.kind).to eq("testcustom:record@1")
        expect(contract.schema).to eq("testcustom:record@1")
        expect(contract.family.name).to eq("test-custom")
        expect(contract.title).to eq("Custom Record")
        expect(contract.id).to eq("r1")
        expect(contract.payload).to equal(model)
      ensure
        NextGraph::NodeFamilies.registered_families.replace(saved_families)
        NextGraph::NodeAdapters.registry.replace(saved_adapters)
      end
    end
  end

  describe "document components adapter" do
    it "adapts a ceradoc document model to the node contract" do
      document = ceradoc_document
      contract = NextGraph::NodeContract.build(document)

      expect(contract.kind).to eq("ceradoc:document@1")
      expect(contract.schema).to eq("ceradoc:document@1")
      expect(contract.family.name).to eq("document")
      expect(contract.title).to eq("Demo Standard")
      expect(contract.address).to start_with("anchor:")
      expect(contract.payload).to equal(document)
      expect(contract.content_hash).to match(/\A[0-9a-f]{64}\z/)
      expect(contract.attributes).to include("type" => "DocumentElement")
      expect(contract.valid?).to be(true)
      expect(contract.provenance).to include(
        "adapter" => "document",
        "model_class" => "Ceradoc::CoreModel::DocumentElement",
      )
      expect(contract.serialize(:json)).to eq(document.to_json)
      expect(contract.relations.map(&:type)).to all(eq("contains"))
      expect(contract.relations.map(&:target_id)).not_to be_empty
      expect(contract.relations.map(&:target_id))
        .to all(be_a(String))
    end

    it "adapts a Metanorma::Document model tree and its bibdata across families" do
      document = standoc_document
      contract = NextGraph::NodeContract.build(document)

      expect(contract.kind).to eq("metanorma:document@1")
      expect(contract.family.name).to eq("document")
      expect(contract.id).to eq("ISO 1:2020")
      expect(contract.title).to eq("Demo Standard")
      expect(contract.address).to eq("anchor:ISO 1:2020")
      expect(contract.variants).to include(
        "language" => "en", "locale" => "en", "edition" => "2"
      )
      expect(contract.attributes).to include("docidentifier" => "ISO 1:2020")

      tree = NextGraph::NodeContract.unzip(document)
      bib = tree.contracts.find { |node| node.kind == "relaton:bibdata@1" }
      expect(bib).not_to be_nil
      expect(bib.family.name).to eq("bibliography")
      expect(bib.title).to eq("Demo Standard")
      expect(bib.payload).to be_a(Relaton::Bib::ItemData)
      expect(bib.address).to eq("ISO 1:2020")

      clause = tree.find("anchor:c1")
      expect(clause.kind).to eq("metanorma:clause@1")
      expect(clause.title).to eq("Scope")
      expect(clause.payload)
        .to be_a(Metanorma::Standoc::Document::Sections::ClauseSection)

      expect(tree.select { |node| node.kind == "metanorma:table@1" }.map(&:title))
        .to include("Table 1")
      expect(tree.select { |node| node.kind == "metanorma:formula@1" }
                  .map { |node| node.payload.class.name })
        .to include("Metanorma::Document::Components::AncillaryBlocks::FormulaBlock")
      expect(tree.select { |node| node.kind == "metanorma:note@1" }
                  .map { |node| node.payload.class.name })
        .to include("Metanorma::Document::Components::Blocks::NoteBlock")
      expect(tree.select { |node| node.kind == "metanorma:example@1" }
                  .map { |node| node.payload.class.name })
        .to include("Metanorma::Document::Components::AncillaryBlocks::ExampleBlock")

      term = tree.find("anchor:term-one")
      expect(term.kind).to eq("metanorma:term@1")
      expect(term.title).to eq("term one")
      expect(term.payload).to be_a(Metanorma::Standoc::Document::Terms::Term)

      typed = tree.map(&:payload).all? do |payload|
        payload.is_a?(Lutaml::Model::Serializable) ||
          payload.is_a?(Relaton::Bib::ItemData)
      end
      expect(typed).to be(true)
      expect(tree.map(&:address).uniq.size).to eq(tree.size)
    end

    it "exposes the family adapter surface through the family registry" do
      family = NextGraph::NodeFamilies.for_kind("relaton:bibdata@1")
      contract = family.contract(relaton_bibdata)
      expect(contract.kind).to eq("relaton:bibdata@1")
      expect(family.kind_for(relaton_bibdata)).to eq("relaton:bibdata@1")
      expect(family.identity(relaton_bibdata).address)
        .to eq(NextGraph::NodeContract.address_for(
                 kind: "relaton:bibdata@1", id: "ISO12020",
                 canonical: "ISO 1:2020", anchor: "ISO12020"
               ))
      expect(family.expand(relaton_bibdata).size).to be > 1
    end
  end

  describe "bibliography adapter (Relaton)" do
    it "adapts Relaton bibdata and bibitem models" do
      contract = NextGraph::NodeContract.build(relaton_bibdata)

      expect(contract.kind).to eq("relaton:bibdata@1")
      expect(contract.schema).to eq("relaton:bibdata@1")
      expect(contract.family.name).to eq("bibliography")
      expect(contract.address).to eq("ISO 1:2020")
      expect(contract.title).to eq("Demo Standard")
      expect(contract.variants).to include(
        "edition" => "3", "language" => "en", "locale" => "en"
      )
      expect(contract.aliases).to include("ISO 1:2020")
      expect(contract.attributes).to include("type" => "standard", "language" => ["en"])
      expect(contract.valid?).to be(true)

      tree = NextGraph::NodeContract.expand(relaton_bibdata)
      expect(tree.map(&:kind)).to include(
        "relaton:bibdata@1", "relaton:title@1",
        "relaton:docidentifier@1", "relaton:edition@1"
      )
      title_node = tree.contracts.find { |node| node.kind == "relaton:title@1" }
      expect(title_node.payload).to be_a(Relaton::Bib::Title)
      expect(title_node.title).to eq("Demo Standard")

      bibitem = Relaton::Bib::Bibitem.new(id: "bib-1")
      bibitem.title = [
        Relaton::Bib::Title.new(content: "A Cited Standard", type: "main"),
      ]
      item_contract = NextGraph::NodeContract.build(bibitem)
      expect(item_contract.kind).to eq("relaton:bibitem@1")
      expect(item_contract.family.name).to eq("bibliography")
      expect(item_contract.id).to eq("bib-1")
      expect(item_contract.title).to eq("A Cited Standard")

      empty = Relaton::Bib::Bibdata.new
      codes = NextGraph::NodeContract.build(empty).validation.map { |entry| entry["code"] }
      expect(codes).to include("mxg:node/missing-identifier", "mxg:node/missing-title")
    end
  end

  describe "identifier adapter (Pubid)" do
    it "adapts Pubid parsed identifiers and their typed components" do
      identifier = pubid_identifier
      contract = NextGraph::NodeContract.build(identifier)

      expect(contract.kind).to eq("pubid:iso:international-standard@1")
      expect(contract.schema).to eq("pubid:iso:international-standard@1")
      expect(contract.family.name).to eq("identifier")
      expect(contract.id).to eq("ISO 1:2020")
      expect(contract.title).to eq("ISO 1:2020")
      expect(contract.address).to include("ISO 1:2020")
      expect(contract.attributes).to include(
        "_type" => "pubid:iso:international-standard",
        "number" => "1",
        "rendered" => "ISO 1:2020",
      )
      expect(contract.valid?).to be(true)
      expect(contract.payload).to equal(identifier)

      tree = NextGraph::NodeContract.expand(identifier)
      expect(tree.first.payload).to equal(identifier)
      expect(tree.size).to be > 1
      expect(tree.map(&:kind)).to include("pubid:date@1", "pubid:type@1")
      expect(tree.map(&:payload))
        .to all(be_a(Lutaml::Model::Serializable))

      bipm = Pubid::Bipm.parse("BIPM SI Brochure")
      expect(NextGraph::NodeContract.build(bipm).kind)
        .to eq("pubid:bipm:si-brochure@1")
    end
  end

  describe "concept adapter (Glossarist)" do
    it "adapts Glossarist concepts and composes a concept set" do
      concept = glossarist_concept
      contract = NextGraph::NodeContract.build(concept)

      expect(contract.kind).to eq("glossarist:managed-concept@3")
      expect(contract.family.name).to eq("concept")
      expect(contract.id).to eq(concept.uuid)
      expect(contract.address).to eq(concept.uuid)
      expect(contract.title).to eq("alpha")
      expect(contract.attributes).to include("uuid" => concept.uuid)
      expect(contract.valid?).to be(true)

      tree = NextGraph::NodeContract.expand(concept)
      localized = tree.contracts.find { |node| node.kind == "glossarist:localized-concept@3" }
      expect(localized).not_to be_nil
      expect(localized.payload).to be_a(Glossarist::LocalizedConcept)
      expect(localized.variants).to include("language" => "eng", "locale" => "eng")
      designation = tree.contracts.find { |node| node.kind == "glossarist:designation@3" }
      expect(designation.title).to eq("alpha")

      beta = Glossarist::V1::Concept
        .from_yaml(File.read(File.join(fixtures_path, "glossarist/concept-beta.yaml")))
        .to_managed_concept
      zipped = NextGraph::NodeContract.zip([contract, NextGraph::NodeContract.build(beta)])
      expect(zipped.model).to be_a(Glossarist::ConceptSet)
      expect(zipped.model.concepts.map(&:uuid))
        .to contain_exactly(concept.uuid, beta.uuid)
    end
  end

  describe "schema adapter (Expressir)" do
    it "adapts Expressir schema entities, types, functions, rules and attributes" do
      schema = expressir_schema
      contract = NextGraph::NodeContract.build(schema)

      expect(contract.kind).to eq("express:schema@1")
      expect(contract.family.name).to eq("schema")
      expect(contract.id).to eq("mini_schema")
      expect(contract.title).to eq("mini_schema")
      expect(contract.payload).to equal(schema)
      expect(contract.valid?).to be(true)

      repository = Expressir::Express::Parser
        .from_file(File.join(fixtures_path, "mini.exp"))
      repository_contract = NextGraph::NodeContract.build(repository)
      expect(repository_contract.kind).to eq("express:collection@1")
      expect(repository_contract.family.name).to eq("schema")

      tree = NextGraph::NodeContract.expand(schema)
      entity = tree.contracts.find { |node| node.kind == "express:entity@1" }
      expect(entity).not_to be_nil
      expect(entity.title).to eq("person")
      expect(entity.payload).to be_a(Expressir::Model::Declarations::Entity)
      expect(tree.map(&:id).uniq.size).to eq(tree.size)

      attribute = tree.contracts.find { |node| node.kind == "express:attribute@1" }
      expect(attribute.payload).to be_a(Expressir::Model::Declarations::Attribute)
      expect(attribute.id).to start_with("person/")

      type = tree.contracts.find { |node| node.kind == "express:type@1" }
      zipped = NextGraph::NodeContract.zip([entity, type])
      expect(zipped.model).to be_a(Expressir::Model::Declarations::Schema)
      expect(zipped.model.entities.map(&:id)).to eq(["person"])
      expect(zipped.model.types.map(&:id)).to eq(["label"])
    end
  end

  describe "math adapters (Plurimath, UnitsML)" do
    it "adapts Plurimath formula trees" do
      formula = plurimath_formula
      contract = NextGraph::NodeContract.build(formula)

      expect(contract.kind).to eq("plurimath:formula@1")
      expect(contract.family.name).to eq("math")
      expect(contract.title).to eq("x^2 + 1")
      expect(contract.attributes).to include(
        "input_string" => "x^2 + 1", "asciimath" => "x^(2) + 1"
      )
      expect(contract.attributes).not_to have_key("__class")
      expect(contract.attributes["mathml"]).to include("<math")
      expect(contract.valid?).to be(true)

      tree = NextGraph::NodeContract.expand(formula)
      expect(tree.first.payload).to equal(formula)
      power = tree.contracts.find { |node| node.kind == "plurimath:power@1" }
      expect(power.payload).to be_a(Plurimath::Math::Function::Power)
      expect(tree.map(&:kind))
        .to include("plurimath:symbol@1", "plurimath:number@1")
      numbers = tree.select { |node| node.kind == "plurimath:number@1" }
      expect(numbers.map(&:title)).to eq(["2", "1"])
    end

    it "adapts UnitsML unit models" do
      unit = unitsml_unit
      contract = NextGraph::NodeContract.build(unit)

      expect(contract.kind).to eq("unitsml:unit@1")
      expect(contract.family.name).to eq("math")
      expect(contract.id).to eq("U1")
      expect(contract.title).to eq("metre")
      expect(contract.attributes).to include("id" => "U1")
      expect(contract.valid?).to be(true)

      tree = NextGraph::NodeContract.expand(unit)
      expect(tree.first.payload).to equal(unit)
      name = tree.contracts.find { |node| node.kind == "unitsml:name@1" }
      expect(name.payload).to be_a(Unitsml::Model::Units::Name)
      expect(name.title).to eq("metre")
    end
  end

  describe "data adapter (generic LutaML models)" do
    it "adapts LML documents as typed data models" do
      model = Lutaml::Lml.parse(
        File.new(File.join(fixtures_path, "mini.lutaml"), encoding: "UTF-8"),
      )
      contract = NextGraph::NodeContract.build(model)

      expect(contract.kind).to eq("lml:document@2")
      expect(contract.schema).to eq("lml:document@2")
      expect(contract.family.name).to eq("schema")
      expect(contract.title).to eq("my diagram")
      expect(contract.payload).to equal(model)
      expect(contract.attributes).to include("name" => "MyView")
      expect(contract.valid?).to be(true)

      tree = NextGraph::NodeContract.expand(model)
      expect(tree.size).to be >= 4
      expect(tree.map(&:payload).all? { |item| item.is_a?(Lutaml::Model::Serializable) })
        .to be(true)
      expect(tree.map(&:kind)).to include("lml:document@2")
    end
  end

  describe "graph object contracts" do
    it "carries the typed content payload, schema and provenance" do
      document = ceradoc_document
      model = NextGraph::GraphModel.new(
        id: "doc-1", kind: "ceradoc:document@1", content: document,
        attributes: NextGraph::GraphRecord.from("anchor" => "doc-1"),
        provenance: NextGraph::GraphProvenance.new(
          processor: "ceradoc", method: "parse", step: "parse-doc",
        ),
      )
      contract = NextGraph::NodeContract.build(model)

      expect(contract.kind).to eq("ceradoc:document@1")
      expect(contract.schema).to eq("ceradoc:document@1")
      expect(contract.family.name).to eq("document")
      expect(contract.payload).to equal(document)
      expect(contract.provenance).to include(
        "processor" => "ceradoc", "method" => "parse", "step" => "parse-doc"
      )
      expect(contract.expand.first.payload).to equal(document)
    end
  end
end
