# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "metanorma/mirror/output/pipeline"

RSpec.describe NextGraph::CollectionAction do
  let(:dir) { Dir.mktmpdir("collection-action") }

  after { FileUtils.remove_entry(dir) }

  def write(name, content)
    path = File.join(dir, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  class LeafPayloadAction < NextGraph::GraphProcessAction
    include NextGraph::CollectionAction

    def payloads(payload: nil)
      leaf_payloads(payload: payload)
    end
  end

  def action(leaves)
    html_set = NextGraph::GraphModel.new(
      id: "compiled", kind: "metanorma:html-set@1", children: leaves
    )
    inputs = NextGraph::GraphPortValues.new([["html", html_set]])
    LeafPayloadAction.new(nil, inputs, nil)
  end

  def leaf(source_id:, xml:, flavor: "standoc", content: nil)
    NextGraph::GraphModel.new(
      id: "compiled/#{source_id}", kind: "file:metanorma+html", path: xml,
      content: content,
      attributes: NextGraph::GraphRecord.new(
        [["source_id", source_id], ["presentation_xml", xml],
         ["flavor", flavor], ["base_dir", dir]]
      ),
    )
  end

  let(:xml_path) do
    write("doc-a.presentation.xml", <<~XML)
      <?xml version="1.0" encoding="UTF-8"?>
      <metanorma xmlns="https://www.metanorma.org/ns/standoc" type="presentation" version="3.6.17" schema-version="v2.3.0" flavor="standoc">
      <bibdata type="standard"><title language="en" type="main">Document A</title><docidentifier type="test">DOC-A</docidentifier></bibdata>
      <sections><clause id="_sec_a" obligation="normative"><title>Section A</title><fmt-title depth="1" id="_ft_a">Section A</fmt-title><p id="_p_a">Body</p></clause></sections>
      </metanorma>
    XML
  end

  def parsed_document
    parser = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
    parser.flavor_class("standoc").from_xml(File.read(xml_path))
  end

  it "uses the compiled document model as the leaf payload" do
    model = parsed_document
    payloads, roots = action([leaf(source_id: "doc-a", xml: xml_path,
                                   content: model)]).payloads
    expect(payloads["doc-a"]).to be(model)
    expect(roots["doc-a"]).to eq(dir)
  end

  it "uses a carried model without re-reading a missing presentation XML" do
    model = parsed_document
    missing = File.join(dir, "missing.presentation.xml")
    payloads, roots = action([leaf(source_id: "doc-a", xml: missing,
                                   content: model)]).payloads
    expect(payloads["doc-a"]).to be(model)
    expect(roots["doc-a"]).to eq(dir)
  end

  it "loads the presentation model from the XML in the recorded flavor" do
    payloads, roots = action([leaf(source_id: "doc-a", xml: xml_path)])
                     .payloads
    expect(payloads["doc-a"].sections.clause.map(&:id)).to eq(["_sec_a"])
    expect(roots["doc-a"]).to eq(dir)
  end

  it "keeps the legacy sections slice for payload: sections" do
    model = parsed_document
    payloads, = action([leaf(source_id: "doc-a", xml: xml_path,
                             content: model)]).payloads(payload: "sections")
    expect(payloads["doc-a"]).to eq(model.sections)
  end

  it "flattens the children of a document set" do
    model = parsed_document
    html_set = NextGraph::GraphModel.new(
      id: "compiled", kind: "metanorma:html-set@1",
      children: [leaf(source_id: "doc-a", xml: xml_path, content: model)]
    )
    inputs = NextGraph::GraphPortValues.new([["html", html_set]])
    payloads, = LeafPayloadAction.new(nil, inputs, nil).payloads
    expect(payloads.keys).to eq(["doc-a"])
  end
end
