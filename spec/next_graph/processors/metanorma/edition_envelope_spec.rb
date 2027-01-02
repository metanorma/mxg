# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "metanorma/mirror/output/pipeline"

RSpec.describe NextGraph::MetanormaProcessor::EditionEnvelope do
  let(:dir) { Dir.mktmpdir("edition-envelope") }

  after { FileUtils.remove_entry(dir) }

  def write(name, content)
    path = File.join(dir, name)
    File.write(path, content)
    path
  end

  def document_xml(title:, identifier:, body:, annex: false, references: "")
    annex_xml = if annex
                  %(<annex id="_anx_a"><title>Annex A</title>\
<fmt-title depth="1" id="_ft_anx">Annex A</fmt-title></annex>)
                else
                  ""
                end
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <metanorma xmlns="https://www.metanorma.org/ns/standoc" type="presentation" version="3.6.17" schema-version="v2.3.0" flavor="standoc">
      <bibdata type="standard"><title language="en" type="main">#{title}</title><docidentifier type="test">#{identifier}</docidentifier></bibdata>
      <preface><clause type="toc" id="_toc_#{identifier}"><fmt-title depth="1">Contents</fmt-title></clause></preface>
      <sections>#{body}#{references}</sections>
      #{annex_xml}
      </metanorma>
    XML
  end

  def entry(id:, title:, ref:, part: nil)
    crumbs = []
    if part
      crumbs << Metanorma::Document::SiteModel::Breadcrumb.new(
        id: part, kind: "part", title: "Part A"
      )
    end
    Metanorma::Document::SiteModel::ViewEntry.new(
      id: id, title: title,
      payload: Metanorma::Document::Collection::PayloadReference.new(
        family: "document", ref: ref
      ),
      breadcrumb: crumbs,
    )
  end

  def parse_standoc(xml)
    parser = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
    parser.flavor_class("standoc").from_xml(xml)
  end

  let(:bibdata) do
    Relaton::Bib::Bibdata.from_yaml(<<~YAML)
      title:
        - language: en
          type: title-intro
          content: Collection Title
      type: standard
      docidentifier:
        - type: test
          primary: true
          content: COL-1
      edition:
        content: "2.0"
    YAML
  end

  let(:path_a) do
    write("a.xml", document_xml(
      title: "Document A", identifier: "DOC-A",
      body: %(<clause id="_sec_a" obligation="normative">\
<title>Section A</title><fmt-title depth="1" id="_ft_a">Section A</fmt-title>\
<p id="_p_a">See <xref target="_sub_a">the sub</xref>.</p>\
<clause id="_sub_a"><title>Sub A</title>\
<fmt-title depth="2" id="_ft_a2">Sub A</fmt-title></clause></clause>),
      annex: true,
    ))
  end

  let(:path_b) do
    write("b.xml", document_xml(
      title: "Document B", identifier: "DOC-B",
      body: %(<clause id="_sec_b" obligation="normative">\
<title>Section B</title><fmt-title depth="1" id="_ft_b">Section B</fmt-title>\
<p id="_p_b">Body</p></clause>),
    ))
  end

  let(:xmls) { { "doc-a" => path_a, "doc-b" => path_b } }

  def compose(entries)
    described_class.new(entries: entries, xmls: xmls, bibdata: bibdata,
                        stylesheet: "unused", work_dir: dir).xml
  end

  it "composes the leaves through the document model with a TOC and unique ids" do
    entries = [
      entry(id: "doc-a-en", title: "Doc A", ref: "doc-a", part: "part-a"),
      entry(id: "doc-b-en", title: "Doc B", ref: "doc-b", part: "part-a"),
    ]
    xml = compose(entries)
    root = parse_standoc(xml)

    expect(root.preface).not_to be_nil
    expect(root.sections.clause.length).to eq(1)
    part = root.sections.clause.first
    expect(part.clause.map(&:id)).to eq(%w[doc-a-en doc-b-en])
    expect(root.bibdata.title.map(&:content)).to include("Collection Title")
    expect(root.bibdata.docidentifier.map(&:content)).to include("COL-1")

    expect(xml).to include('type="toc"')
    expect(xml).to include('id="doc-a-en--_sec_a"')
    expect(xml).to include('target="doc-a-en--_sub_a"')
    expect(xml).to include('id="doc-a-en--_anx_a"')

    ids = Metanorma::Document::SiteModel::ModelWalker.each_node(root).filter_map do |node|
      value = Metanorma::Document::SiteModel::ModelWalker.attribute(node, :id)
      value.to_s unless value.nil? || value.to_s.empty?
    end
    expect(ids).to eq(ids.uniq)
  end

  it "places flat documents directly under the sections without a part clause" do
    entries = [
      entry(id: "doc-a-en", title: "Doc A", ref: "doc-a"),
      entry(id: "doc-b-en", title: "Doc B", ref: "doc-b"),
    ]
    root = parse_standoc(compose(entries))
    expect(root.sections.clause.map(&:id)).to eq(%w[doc-a-en doc-b-en])
  end

  it "qualifies the bibliography entry ids of every leaf" do
    references = lambda do |suffix|
      %(<references id="_refs_#{suffix}" normative="true" obligation="informative">\
<bibitem id="ref10303-1" type="standard" anchor="ref10303-1" semx-id="_semx_#{suffix}">\
<formattedref>Reference #{suffix}</formattedref></bibitem></references>)
    end
    write("refs_a.xml", document_xml(
      title: "Document A", identifier: "DOC-A",
      body: %(<clause id="_sec_ra" obligation="normative"><title>Refs A</title>\
<fmt-title depth="1" id="_ft_ra">Refs A</fmt-title><p id="_p_ra">Body A</p></clause>),
      references: references.call("a"),
    ))
    write("refs_b.xml", document_xml(
      title: "Document B", identifier: "DOC-B",
      body: %(<clause id="_sec_rb" obligation="normative"><title>Refs B</title>\
<fmt-title depth="1" id="_ft_rb">Refs B</fmt-title><p id="_p_rb">Body B</p></clause>),
      references: references.call("b"),
    ))
    entries = [
      entry(id: "doc-a-en", title: "Doc A", ref: "refs_a"),
      entry(id: "doc-b-en", title: "Doc B", ref: "refs_b"),
    ]
    xml = described_class.new(
      entries: entries, xmls: { "refs_a" => File.join(dir, "refs_a.xml"),
                                "refs_b" => File.join(dir, "refs_b.xml") },
      bibdata: bibdata, stylesheet: "unused", work_dir: dir,
    ).xml
    expect(xml).to include('id="doc-a-en--ref10303-1"')
    expect(xml).to include('id="doc-b-en--ref10303-1"')
    expect(xml).to include('anchor="doc-a-en--ref10303-1"')
    expect(xml).to include('anchor="doc-b-en--ref10303-1"')

    root = parse_standoc(xml)
    walker = Metanorma::Document::SiteModel::ModelWalker
    item_ids = walker.each_reference_item(root).map(&:id)
    expect(item_ids).to contain_exactly("doc-a-en--ref10303-1",
                                        "doc-b-en--ref10303-1")
  end

  it "normalises a leaf whose presentation XML carries repeated edition elements" do
    # an unknown ext child (the flavor extension) makes the PDFA leaf's
    # StandardBibData keep its two editions as an array
    path = write("dup_edition.xml", <<~XML)
      <?xml version="1.0" encoding="UTF-8"?>
      <metanorma xmlns="https://www.metanorma.org/ns/standoc" type="presentation" version="3.6.17" schema-version="v2.3.0" flavor="pdfa">
      <bibdata type="standard"><ext><flavor>ribose</flavor></ext><title language="en" type="main">Dup Edition</title><docidentifier type="test">DOC-DUP</docidentifier><edition language="">1</edition><edition language="en">first edition</edition></bibdata>
      <sections><clause id="_sec_dup" obligation="normative"><title>Section</title><fmt-title depth="1" id="_ft_dup">Section</fmt-title><p id="_p_dup">Body</p></clause></sections>
      </metanorma>
    XML
    entries = [entry(id: "dup-en", title: "Dup", ref: "dup")]
    xml = described_class.new(
      entries: entries, xmls: { "dup" => path },
      bibdata: bibdata, stylesheet: "unused", work_dir: dir,
    ).xml
    NextGraph::MetanormaFlavors.load_document_classes(["pdfa"])
    root = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
                                                      .flavor_class("pdfa")
                                                      .from_xml(xml)

    expect(root.bibdata.edition.content).to eq("2.0")
    expect(xml.scan("<edition").length).to eq(1)
  end

  it "escapes entity-like text so the edition XML stays well formed" do
    path = write("entity.xml", document_xml(
      title: "Entity", identifier: "DOC-ENT",
      body: %(<clause id="_sec_ent" obligation="normative">\
<title>Section</title><fmt-title depth="1" id="_ft_ent">Section</fmt-title>\
<p id="_p_ent">Names such as &amp;Alpha; and &amp;euro; stay literal text.</p></clause>),
    ))
    entries = [entry(id: "ent-en", title: "Entity", ref: "ent")]
    xml = described_class.new(
      entries: entries, xmls: { "ent" => path },
      bibdata: bibdata, stylesheet: "unused", work_dir: dir,
    ).xml

    aggregate_failures do
      expect(xml).to include("&amp;Alpha;")
      expect(xml).to include("&amp;euro;")
      expect(xml).not_to include("&Alpha;")
      expect(xml).not_to include("&euro;")
      expect { parse_standoc(xml) }.not_to raise_error
    end
  end
end
