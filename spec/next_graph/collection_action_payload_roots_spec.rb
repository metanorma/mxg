# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require "metanorma/mirror/output/pipeline"

RSpec.describe "CollectionAction payload roots" do
  let(:dir) { Dir.mktmpdir("collection-payload-roots") }
  let(:site_model) { Metanorma::Document::SiteModel }

  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  class PayloadRootsAction < NextGraph::GraphProcessAction
    include NextGraph::CollectionAction

    def payloads(payload: nil)
      leaf_payloads(payload: payload)
    end

    def asset_files(model, roots)
      payload_asset_files(model, roots)
    end
  end

  def action(leaves)
    html_set = NextGraph::GraphModel.new(
      id: "compiled", kind: "metanorma:html-set@1", children: leaves
    )
    inputs = NextGraph::GraphPortValues.new([["html", html_set]])
    PayloadRootsAction.new(nil, inputs, nil)
  end

  def leaf(source_id:, xml:, content: nil, base_dir: dir)
    NextGraph::GraphModel.new(
      id: "compiled/#{source_id}", kind: "file:metanorma+html", path: xml,
      content: content,
      attributes: NextGraph::GraphRecord.new(
        [["source_id", source_id], ["presentation_xml", xml],
         ["flavor", "standoc"], ["base_dir", base_dir]]
      ),
    )
  end

  def parsed_document
    parser = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
    parser.flavor_class("standoc").from_xml(File.read(xml_path))
  end

  let(:xml_path) do
    write("build/doc-a.presentation.xml", <<~XML)
      <?xml version="1.0" encoding="UTF-8"?>
      <metanorma xmlns="https://www.metanorma.org/ns/standoc" type="presentation" version="3.6.17" schema-version="v2.3.0" flavor="standoc">
      <bibdata type="standard"><title language="en" type="main">Document A</title><docidentifier type="test">DOC-A</docidentifier></bibdata>
      <sections><clause id="_sec_a" obligation="normative"><title>Section A</title><fmt-title depth="1" id="_ft_a">Section A</fmt-title><p id="_p_a">Body</p></clause></sections>
      </metanorma>
    XML
  end

  def asset(path)
    Metanorma::Document::SiteBundle::AssetRef.new(path: path)
  end

  def model_with_assets(*paths, embedded_files: nil)
    model = site_model.new(assets: paths.map { |path| asset(path) })
    model.embedded_files = embedded_files if embedded_files
    model
  end

  def content_path(source_id, relative)
    slug = Metanorma::Document::Collection::Graph.slug(source_id.to_s)
    "assets/content/#{slug}/#{relative}"
  end

  it "reads content assets from the payload root through the slugged key" do
    write("build/images/diagram.svg", "<svg>diagram</svg>")
    write("build/attachments/table.csv", "a,b\n1,2\n")
    roots = { "doc-a" => File.dirname(xml_path) }
    model = model_with_assets(
      content_path("doc-a", "images/diagram.svg"),
      content_path("doc-a", "attachments/table.csv"),
      "assets/content/unknown-doc/images/diagram.svg",
      "assets/theme/site.css",
    )
    files = action([]).asset_files(model, roots)

    expect(files.keys).to contain_exactly(
      content_path("doc-a", "images/diagram.svg"),
      content_path("doc-a", "attachments/table.csv"),
    )
    expect(files[content_path("doc-a", "images/diagram.svg")])
      .to eq("<svg>diagram</svg>")
    expect(files[content_path("doc-a", "attachments/table.csv")])
      .to eq("a,b\n1,2\n")
  end

  it "merges embedded files over the payload-root files" do
    write("build/images/logo.svg", "<svg>root</svg>")
    path = content_path("doc-a", "images/logo.svg")
    model = model_with_assets(
      path, content_path("doc-a", "images/embedded.png"),
      embedded_files: {
        path => "<svg>embedded</svg>",
        content_path("doc-a", "images/embedded.png") => "PNGDATA",
      },
    )
    files = action([]).asset_files(model, { "doc-a" => dir })

    expect(files[path]).to eq("<svg>embedded</svg>")
    expect(files[content_path("doc-a", "images/embedded.png")]).to eq("PNGDATA")
  end

  it "ignores paths that escape the payload root and files that do not exist" do
    write("secret.txt", "top secret")
    write("outside/other.txt", "outside")
    roots = { "doc-a" => File.join(dir, "build") }
    model = model_with_assets(
      content_path("doc-a", "../../secret.txt"),
      content_path("doc-a", "images/missing.svg"),
    )
    expect(action([]).asset_files(model, roots)).to eq({})
  end

  it "carries the payload roots from the compiled leaf to the asset lookup" do
    write("build/images/schema.svg", "<svg>schema</svg>")
    model = parsed_document
    payloads, roots = action([leaf(source_id: "doc-a", xml: xml_path,
                                   content: model)]).payloads
    expect(roots).to eq("doc-a" => File.dirname(xml_path))
    expect(payloads["doc-a"]).to be(model)

    site_model = model_with_assets(
      content_path("doc-a", "images/schema.svg"),
    )
    files = action([]).asset_files(site_model, roots)
    expect(files[content_path("doc-a", "images/schema.svg")])
      .to eq("<svg>schema</svg>")
  end

  it "uses the leaf base_dir as the root when the presentation XML is absent" do
    missing_xml = File.join(dir, "missing.presentation.xml")
    model = parsed_document
    payloads, roots = action([leaf(source_id: "doc-a", xml: missing_xml,
                                   content: model,
                                   base_dir: File.join(dir, "build"))]).payloads
    expect(payloads["doc-a"]).to be(model)
    expect(roots).to eq("doc-a" => File.join(dir, "build"))
  end

  it "slices sections for payload: sections while keeping the same root" do
    model = parsed_document
    payloads, roots = action([leaf(source_id: "doc-a", xml: xml_path,
                                   content: model)]).payloads(payload: "sections")
    expect(payloads["doc-a"]).to eq(model.sections)
    expect(roots).to eq("doc-a" => File.dirname(xml_path))
  end
end
