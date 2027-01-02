# frozen_string_literal: true

require "spec_helper"
require "ceradoc"
require "metanorma/standoc/document"

RSpec.describe "document graph nodes for svgmap and formula where" do
  def root_document
    Metanorma::Standoc::Document::Root.from_xml(<<~XML)
      <metanorma xmlns="http://riboseinc.com/isoxml">
        <bibdata type="standard">
          <title language="en" type="title-main">Demo Standard</title>
          <docidentifier type="ISO" primary="true">ISO 1:2020</docidentifier>
        </bibdata>
        <sections>
          <clause id="c1" anchor="c1"><title>Scope</title>
            <svgmap id="_s1"><figure id="_f1" anchor="figure1"><name>Diagram</name><image src="x.svg"/></figure><target href="1"><xref target="c2"/></target></svgmap>
            <formula id="_eq1" anchor="eq1"><stem type="AsciiMath">a = b</stem><key><dl id="_dl1"><dt>a</dt><dd id="_dd1"><p id="_p1">is the first</p></dd></dl></key></formula>
            <svgmap id="_s2"><figure id="_f2" anchor="figure2"><image src="y.svg"/></figure><target href="2"><eref bibitemid="express_a" citeas=""/></target></svgmap>
          </clause>
        </sections>
      </metanorma>
    XML
  end

  it "maps the svgmap model and its targets to typed graph nodes" do
    tree = NextGraph::NodeContract.expand(root_document)
    svgmap = tree.contracts.find { |node| node.kind == "metanorma:svgmap@1" }
    expect(svgmap).not_to be_nil
    expect(svgmap.payload).to be_a(
      Metanorma::Document::Components::AncillaryBlocks::SvgmapElement,
    )
    expect(svgmap.payload.figure.first.anchor).to eq("figure1")
    expect(svgmap.payload.target.map(&:href)).to eq(["1"])
    target = tree.contracts.find do |node|
      node.kind == "metanorma:svgmap-target@1"
    end
    expect(target).not_to be_nil
    expect(target.payload).to be_a(
      Metanorma::Document::Components::AncillaryBlocks::SvgTargetElement,
    )
    expect(target.payload.xref.target).to eq("c2")
  end

  it "keeps formula where definitions on the formula node's key" do
    tree = NextGraph::NodeContract.expand(root_document)
    formula = tree.contracts.find { |node| node.kind == "metanorma:formula@1" }
    expect(formula).not_to be_nil
    expect(formula.payload).to be_a(
      Metanorma::Document::Components::AncillaryBlocks::FormulaBlock,
    )
    expect(formula.payload.key).to be_a(
      Metanorma::Document::Components::AncillaryBlocks::KeyElement,
    )
    expect(formula.payload.key.dl.dt.size).to eq(1)
    expect(formula.payload.key.dl.dt.first.content.join).to eq("a")
    expect(formula.payload.key.dl.dd.first.p.first.text.join)
      .to eq("is the first")
    key = tree.contracts.find { |node| node.kind == "metanorma:key@1" }
    expect(key).not_to be_nil
    expect(key.payload).to eq(formula.payload.key)
  end

  it "maps a ceradoc svgmap example to the svgmap graph kind" do
    document = Ceradoc.parse(<<~ADOC, format: :asciidoc)
      = Demo Standard

      == Scope

      [[figure1]]
      .Diagram
      [.svgmap]
      ====
      image::x.svg[]

      * <<express:application_context_schema>>; 1
      ====
    ADOC
    tree = NextGraph::NodeContract.expand(document)
    svgmap = tree.contracts.find { |node| node.kind == "metanorma:svgmap@1" }
    expect(svgmap).not_to be_nil
    expect(svgmap.payload).to be_a(Ceradoc::CoreModel::ExampleBlock)
    expect(svgmap.payload.attr("role")).to include("svgmap")
  end
end
