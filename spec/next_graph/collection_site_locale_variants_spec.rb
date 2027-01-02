# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"
require "ceradoc"
require "relaton"
require "metanorma/mirror/output/pipeline"

# The collection-site action evaluates the rendering configuration's M4
# locale-variant projections against the collection graph and passes the
# OutputModel locale_variants view + per-entry derived data to the core
# SiteModel builder through the collection pipeline's builder options.
RSpec.describe "collection-site locale variants bridge" do
  let(:dir) { Dir.mktmpdir("collection-site-locale-variants") }

  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def core_locale_variant_wiring?
    Metanorma::Document::SiteModel::Route.instance_methods
      .include?(:variant_route)
  end

  def metadata_entry(key, value)
    Ceradoc::CoreModel::MetadataEntry.new(key: key, value: value)
  end

  def section_element(id:, title:, level:, children: [])
    Ceradoc::CoreModel::SectionElement.new(
      id: id, title: title, level: level, children: children,
      attributes: nil,
    )
  end

  def document_element(title:, docnumber:, sections:)
    metadata = Ceradoc::CoreModel::Metadata.new(entries: [
      metadata_entry("docnumber", docnumber),
      metadata_entry("language", "en"),
      metadata_entry("doctype", "standard"),
    ])
    Ceradoc::CoreModel::DocumentElement.new(
      title: title, attributes: metadata, children: sections,
    )
  end

  def bibdata_record(title:, identifier:, edition: "1")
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

  let(:xml_path) do
    write("part-a/presentation.xml", <<~XML)
      <?xml version="1.0" encoding="UTF-8"?>
      <metanorma xmlns="https://www.metanorma.org/ns/standoc" type="presentation" version="3.6.17" schema-version="v2.3.0" flavor="standoc">
      <bibdata type="standard"><title language="en" type="main">Demo Part</title><docidentifier type="test">DEMO-1</docidentifier></bibdata>
      <sections>
        <clause id="s1" obligation="normative">
          <title>Schema 1</title>
          <fmt-title depth="1" id="_ft_s1">Schema 1</fmt-title>
          <p id="p1">Schema 1 body.</p>
        </clause>
      </sections>
      </metanorma>
    XML
  end

  let(:graph) do
    part = bibdata_record(title: "Demo Part", identifier: "IHO S-4 Part A")
    document = document_element(
      title: "Demo Part", docnumber: "demo-1",
      sections: [section_element(id: "s1", title: "Schema 1", level: 1)],
    )
    doc_model = NextGraph::GraphModel.new(
      id: "parts/demo/part", kind: "ceradoc:document@1", content: document,
      attributes: NextGraph::GraphRecord.new([
        ["source_id", "part-a/demo/part"],
        ["relative_path", "part-a/demo.adoc"], ["flavor", "standoc"],
      ]),
    )
    NextGraph::MetanormaProcessor::CollectionGraph.new(
      bibdata: bibdata_record(title: "Demo", identifier: "IHO S-4",
                              edition: "1"),
      parts: [part], documents: [doc_model], collection: "demo",
      edition: "1",
    ).build
  end

  let(:child) do
    parser = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
    parsed = parser.flavor_class("standoc").from_xml(File.read(xml_path))
    NextGraph::GraphModel.new(
      id: "compiled/part-a/demo/part", kind: "file:metanorma+html",
      path: xml_path, content: parsed,
      attributes: NextGraph::GraphRecord.new([
        ["source_id", "part-a/demo/part"],
        ["presentation_xml", xml_path],
        ["relative_path", "document.html"], ["flavor", "standoc"],
        ["base_dir", dir],
      ]),
    )
  end

  def configuration(projections: true)
    projection_yaml = if projections
      <<~YAML
        projections:
          - name: demo-site-pages
            select:
              predicates:
                - field: kind
                  operator: in
                  values: [publication, edition, part, clause]
            derive:
              - name: locale-variant-routing
                parameters:
                  policy:
                    route_template: "{identity}/{locale}.html"
                    symbolic_route_template: "{identity}/{locale}/{selector}.html"
                    hreflang_field: locale
                    x_default: en
                    default_locale: en
            emit:
              - {kind: site-spa, destination: _site, path_template: "{slug}.html"}
              - {kind: site-static, destination: _site-static, path_template: "{slug}.html"}
      YAML
    else
      ""
    end
    write("views.yaml", <<~YAML)
      schema_version: "1"
      collection: demo
      edition: "1"
      views:
        - name: site-pages
          query:
            predicates:
              - field: kind
                operator: in
                values: [publication, edition, part, clause]
      layouts:
        - name: site-routes
          strategy: one-entry-per-route
          path_template: "{ancestor_path}/{slug}.html"
      outputs:
        - name: site_spa
          kind: site-spa
          view: site-pages
          layout: site-routes
          destination: _site
        - name: site_static
          kind: site-static
          view: site-pages
          layout: site-routes
          destination: _site-static
      #{projection_yaml}
    YAML
  end

  def site_process(output)
    processor = NextGraph::MetanormaProcessor.new(name: "metanorma")
    method = NextGraph::ProcessorMethod.new(
      processor: processor, name: "collection-site",
      output: NextGraph::ProcessorOutput.new(
        name: "site", kinds: ["metanorma:site-spa@1"],
      ),
    )
    NextGraph::GraphProcess.new(
      id: "site", processor: processor, method: method,
      args: NextGraph::GraphRecord.new([["output", output]]),
      output: "site",
    )
  end

  def run_site(output, configuration_path)
    inputs = NextGraph::GraphPortValues.new([
      ["configuration",
       NextGraph::GraphModel.new(id: "config", path: configuration_path)],
      ["graph", NextGraph::GraphModel.new(id: "graph", content: graph)],
      ["html",
       NextGraph::GraphModel.new(id: "html", kind: "metanorma:html-set@1",
                                 children: [child])],
    ])
    workspace = NextGraph::GraphWorkspace.new(
      sample: dir, source_root: dir, out_root: dir,
    )
    NextGraph::MetanormaCollectionSite.new(
      site_process(output), inputs, workspace,
    ).call
  end

  it "builds a site whose configuration declares a locale-variant projection" do
    configuration_path = configuration(projections: true)
    returned = run_site("site_spa", configuration_path)
    expect(returned.path).to eq(File.join(dir, "build", "targets", "site", "_site"))
    expect(File.file?(File.join(returned.path, "site-bundle.json"))).to be(true)
  end

  it "populates the locale_variants view and derived fields in the site outputs" do
    skip "core metanorma lacks SiteModel locale variant wiring" unless
      core_locale_variant_wiring?

    configuration_path = configuration(projections: true)
    spa = run_site("site_spa", configuration_path)
    bundle = JSON.parse(File.read(File.join(spa.path, "site-bundle.json")))

    view = bundle["locale_variants"]
    expect(view).not_to be_nil
    expect(view["parity"]).to include("green" => true)
    expect(view["routing"]["routes"].map { |route| route["locale"] })
      .to include("en")
    expect(view["routing"]["routes"].map { |route| route["path"] })
      .to include("/demo-en.html")

    routes = bundle["routes"].to_h { |route| [route["path"], route] }
    root = routes["/demo-en.html"]
    expect(root["hreflang"]).to eq("en")
    expect(root["html_dir"]).to eq("ltr")
    expect(root["writing_mode"]).to eq("horizontal-tb")
    expect(root["variant_route"]["locale"]).to eq("en")
    expect(root["variant_route"]["path"]).to eq("/demo-en.html")

    clause = routes["/demo-en/edition-1-en/part-a-en/part-a-en-clause-s1.html"]
    expect(clause["hreflang"]).to eq("en")
    expect(clause["variant_route"]["identity"])
      .to eq("urn:collection:demo:part:a:clause:s1")
    entry = bundle["view_entries"].find do |item|
      item["id"] == "demo-en"
    end
    expect(entry).to include(
      "hreflang" => "en", "html_dir" => "ltr",
      "writing_mode" => "horizontal-tb",
    )
    expect(entry["variant_route"]).not_to be_nil

    redirects = File.read(File.join(spa.path, "_redirects"))
    expect(redirects).to include("/en/latest.html /demo-en.html 301")
    expect(redirects.index("/en/latest.html"))
      .to be < redirects.index("/* ")

    static = run_site("site_static", configuration_path)
    files = Dir.glob(File.join(static.path, "**", "*.html"))
               .to_h { |path| [path.delete_prefix("#{static.path}/"), path] }
    page = File.read(files["demo-en.html"])
    expect(page).to include(
      '<html lang="en" dir="ltr" data-writing-mode="horizontal-tb">',
    )
    selector_path = files.keys.find { |path| path.end_with?("/en/latest.html") }
    expect(selector_path).not_to be_nil
    expect(File.read(files[selector_path]))
      .to include("url=/demo-en.html")
  end

  it "leaves a configuration without locale-variant projections unchanged" do
    configuration_path = configuration(projections: false)
    spa = run_site("site_spa", configuration_path)
    bundle = JSON.parse(File.read(File.join(spa.path, "site-bundle.json")))
    expect(bundle).not_to have_key("locale_variants")
    if core_locale_variant_wiring?
      expect(bundle["routes"].first).not_to have_key("hreflang")
    end
  end
end
