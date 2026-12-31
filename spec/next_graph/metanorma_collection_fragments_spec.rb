# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"
require "base64"
require "ceradoc"
require "relaton"
require "metanorma/mirror/output/pipeline"

# Per-clause / per-section site pages rendered from the model tree as
# fragment payloads (#61/#62): routes, native fragment content, cross-entry
# anchors, model images and typed document-model integration in both the
# SPA and static serializers.
RSpec.describe "collection site fragment payload pages" do
  let(:dir) { Dir.mktmpdir("collection-fragments") }

  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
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

  def parsed_presentation(xml_path)
    parser = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
    parser.flavor_class("standoc").from_xml(File.read(xml_path))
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

  def build_graph(parts:, documents:, collection: "demo", edition: "1")
    NextGraph::MetanormaProcessor::CollectionGraph.new(
      bibdata: bibdata_record(title: "Demo", identifier: "IHO S-4",
                              edition: edition),
      parts: parts,
      documents: documents,
      collection: collection, edition: edition,
    ).build
  end

  def document_model(id:, source_id:, relative_path:, document:)
    NextGraph::GraphModel.new(
      id: id, kind: "ceradoc:document@1", content: document,
      attributes: NextGraph::GraphRecord.new([
        ["source_id", source_id],
        ["relative_path", relative_path],
        ["flavor", "standoc"],
      ]),
    )
  end

  def document_set(children)
    NextGraph::GraphModel.new(
      id: "parsed-documents", kind: "metanorma:document-set@1",
      content: children, children: children,
    )
  end

  def compiled_leaf(source_id:, xml_path:, model: nil)
    NextGraph::GraphModel.new(
      id: "compiled/#{source_id}", kind: "file:metanorma+html",
      path: xml_path, content: model,
      attributes: NextGraph::GraphRecord.new([
        ["source_id", source_id],
        ["presentation_xml", xml_path],
        ["relative_path", "document.html"],
        ["flavor", "standoc"],
        ["base_dir", dir],
      ]),
    )
  end

  def site_configuration(view_kinds:, depth: nil)
    depth_line = depth.nil? ? "" : "      depth: #{depth}\n"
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
                values: [#{view_kinds.join(', ')}]
      #{depth_line.chomp}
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
    YAML
  end

  def site_process(output, nav: nil)
    processor = NextGraph::MetanormaProcessor.new(name: "metanorma")
    method = NextGraph::ProcessorMethod.new(
      processor: processor, name: "collection-site",
      output: NextGraph::ProcessorOutput.new(
        name: "site", kinds: ["metanorma:site-spa@1"]
      ),
    )
    args = [["output", output]]
    args << ["nav", nav] unless nav.nil?
    NextGraph::GraphProcess.new(
      id: "site", processor: processor, method: method,
      args: NextGraph::GraphRecord.new(args),
      output: "site",
    )
  end

  def run_site(output:, configuration:, graph:, children:, slice: nil,
               nav: nil)
    inputs = NextGraph::GraphPortValues.new([
      ["configuration",
       NextGraph::GraphModel.new(id: "config", path: configuration)],
      ["graph", NextGraph::GraphModel.new(id: "graph", content: graph)],
      ["html",
       NextGraph::GraphModel.new(id: "html", kind: "metanorma:html-set@1",
                                 children: children)],
    ])
    workspace = NextGraph::GraphWorkspace.new(
      sample: dir, source_root: dir, out_root: dir
    )
    workspace.reinflate_slice = slice unless slice.nil?
    NextGraph::MetanormaCollectionSite.new(
      site_process(output, nav: nav), inputs, workspace
    ).call
  end

  def step_root
    File.join(dir, "build", "targets", "site")
  end

  def spa_bundle(root)
    JSON.parse(File.read(File.join(root, "site-bundle.json")))
  end

  def spa_chunk(root, route)
    JSON.parse(File.read(File.join(root, route["data_chunk"])))
  end

  def find_navigation_entries(node, found = [])
    case node
    when Array
      node.each { |item| find_navigation_entries(item, found) }
    when Hash
      found << node if node.key?("label")
      find_navigation_entries(node["entries"], found)
      find_navigation_entries(node["children"], found)
    end
    found
  end

  def static_page_files(root)
    Dir.glob(File.join(root, "**", "*.html"))
       .map { |path| path.delete_prefix("#{root}/") }
       .reject { |path| %w[index.html 404.html].include?(path) }
       .sort
  end

  describe "SMOL-style clause pages" do
    let(:png_bytes) { "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR".b }
    let(:png_base64) { Base64.strict_encode64(png_bytes) }

    let(:schema_image_path) do
      write("images/schema.svg",
            '<svg xmlns="http://www.w3.org/2000/svg"></svg>')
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
            <p id="p1">Schema 1 body. See <xref target="s2">Schema 2</xref> and <xref target="s2-1">Clause 2.1</xref>.</p>
            <figure id="fig-1" autonum="1"><name>Figure 1</name><image id="_img1" src="data:image/png;base64,#{png_base64}" mimetype="image/png" alt="Diagram" width="auto" height="auto"/></figure>
            <figure id="fig-2" autonum="2"><name>Figure 2</name><image id="_img2" src="#{schema_image_path}" mimetype="image/svg+xml" alt="Schema diagram" width="auto" height="auto"/></figure>
          </clause>
          <clause id="s2" obligation="normative">
            <title>Schema 2</title>
            <fmt-title depth="1" id="_ft_s2">Schema 2</fmt-title>
            <p id="p2">Schema 2 body.</p>
            <clause id="s2-1" obligation="normative">
              <title>Clause 2.1</title>
              <fmt-title depth="2" id="_ft_s21">Clause 2.1</fmt-title>
              <p id="p21">Clause 2.1 body.</p>
            </clause>
          </clause>
        </sections>
        </metanorma>
      XML
    end

    let(:part) do
      bibdata_record(title: "Demo Part", identifier: "IHO S-4 Part A")
    end

    let(:document) do
      document_element(
        title: "Demo Part",
        docnumber: "demo-1",
        sections: [
          section_element(id: "s1", title: "Schema 1", level: 1),
          section_element(
            id: "s2", title: "Schema 2", level: 1,
            children: [
              section_element(id: "s2-1", title: "Clause 2.1", level: 2),
            ],
          ),
        ],
      )
    end

    let(:graph) do
      model = document_model(
        id: "parts/demo/part", source_id: "part-a/demo/part",
        relative_path: "part-a/demo.adoc", document: document,
      )
      build_graph(parts: [part], documents: [model])
    end

    let(:configuration) do
      site_configuration(view_kinds: %w[publication part clause], depth: 3)
    end

    def run_spa(model: parsed_presentation(xml_path))
      run_site(
        output: "site_spa", configuration: configuration, graph: graph,
        children: [compiled_leaf(source_id: "part-a/demo/part",
                                 xml_path: xml_path, model: model)],
      )
    end

    def run_static(model: parsed_presentation(xml_path))
      run_site(
        output: "site_static", configuration: configuration, graph: graph,
        children: [compiled_leaf(source_id: "part-a/demo/part",
                                 xml_path: xml_path, model: model)],
      )
    end

    it "renders each clause page from its model-tree fragment in the SPA" do
      returned = run_spa
      root = returned.path
      expect(root).to eq(File.join(step_root, "_site"))
      bundle = spa_bundle(root)
      clause_routes = bundle["routes"].select { |route| route["kind"] == "clause" }
      expect(clause_routes.map { |route| route["entry_id"] }).to contain_exactly(
        "part-a-en-clause-s1", "part-a-en-clause-s2"
      )
      schema1 = clause_routes.find { |route| route["path"].end_with?("clause-s1.html") }
      expect(schema1["path"]).to include("/part-a-en/")
      chunk = spa_chunk(root, schema1)
      content = chunk["entries"].first["content"]
      html = content["html"]
      expect(html).to include("Schema 1 body.")
      expect(html).not_to include("Schema 2 body.")
      expect(content["headings"].first)
        .to include("text" => "Schema 1", "level" => 1)
      schema2 = clause_routes.find { |route| route["path"].end_with?("clause-s2.html") }
      expect(html).to include("#{schema2['path']}#s2")
      expect(html).to include("#{schema2['path']}#s2-1")
      image_srcs = html.scan(/<img[^>]+src="([^"]+)"/).flatten
      expect(image_srcs.size).to eq(2)
      image_srcs.each do |src|
        expect(src).to start_with("/assets/content/")
        expect(File.file?(File.join(root, src.delete_prefix("/")))).to be(true)
      end
      expect(image_srcs).to include(a_string_matching(%r{/assets/content/part-a-demo-part/external/[0-9a-f]+/schema\.svg\z}))

      navigation = find_navigation_entries(bundle["navigation"])
      expect(navigation.map { |entry| entry["label"] })
        .to include("Schema 1", "Schema 2")
      expect(navigation.find { |entry| entry["label"] == "Schema 1" }["route"])
        .to eq(schema1["path"])

      emission_entries = returned.emission["entries"].select do |entry|
        entry["node_type"] == "clause"
      end
      expect(emission_entries.map { |entry| entry["id"] })
        .to contain_exactly("part-a-en-clause-s1", "part-a-en-clause-s2")
      expect(emission_entries.map { |entry| entry["route"] })
        .to match_array(clause_routes.map { |route| route["path"] })
    end

    it "renders the same clause pages in the static output and holds parity" do
      spa_root = run_spa.path
      bundle = spa_bundle(spa_root)
      clause_schema1 = bundle["routes"].find do |route|
        route["kind"] == "clause" && route["path"].end_with?("clause-s1.html")
      end
      spa_html = spa_chunk(spa_root, clause_schema1)["entries"].first["content"]["html"]

      static_root = run_static.path
      expect(static_root).to eq(File.join(step_root, "_site-static"))
      page_path = File.join(
        static_root,
        clause_schema1["path"].delete_prefix("/").sub(/\.html\z/, ".html"),
      )
      expect(File.file?(page_path)).to be(true)
      static_html = File.read(page_path)
      expect(static_html).to include("Schema 1 body.")
      expect(static_html).not_to include("Schema 2 body.")
      expect(static_html).to include("#{clause_schema1['path'].delete_prefix('/').sub(/\.html\z/, '.html')}")
      schema2 = bundle["routes"].find do |route|
        route["kind"] == "clause" && route["path"].end_with?("clause-s2.html")
      end
      expect(static_html).to include("#{schema2['path'].delete_prefix('/')}#s2-1")
      image_srcs = spa_html.scan(/<img[^>]+src="([^"]+)"/).flatten
      expect(image_srcs.size).to eq(2)
      image_srcs.each do |src|
        expect(static_html).to include(src)
        expect(File.file?(File.join(static_root, src.delete_prefix("/")))).to be(true)
      end

      redirect_pages = Array(bundle["redirects"]).map do |redirect|
        from = redirect["from"].to_s.delete_prefix("/")
        from.end_with?("/") ? "#{from}index.html" : from
      end
      expect(static_page_files(static_root))
        .to eq((bundle["routes"].map { |route| route["path"].delete_prefix("/") } +
                redirect_pages).uniq.sort)
    end

    it "writes site-static with a nav overlay through the streaming path" do
      plain_root = run_static.path
      plain_files = static_page_files(plain_root)
      FileUtils.rm_rf(plain_root)
      nav = NextGraph::GraphRecord.from(
        "groups" => [
          { "name" => "Schema clauses", "priority" => 10,
            "documents" => ["part-a-en-clause-s1"] },
        ]
      )
      returned = run_site(
        output: "site_static", configuration: configuration, graph: graph,
        children: [compiled_leaf(source_id: "part-a/demo/part",
                                 xml_path: xml_path,
                                 model: parsed_presentation(xml_path))],
        nav: nav,
      )
      nav_root = returned.path
      expect(nav_root).to eq(plain_root)
      expect(static_page_files(nav_root)).to eq(plain_files)
      clause_page = static_page_files(nav_root).find do |path|
        path.end_with?("clause-s1.html")
      end
      html = File.read(File.join(nav_root, clause_page))
      expect(html).to include("Schema 1 body.")
      expect(html).to include("Schema clauses")
    end

    it "renders clause pages from a carried model without the presentation XML" do
      model = parsed_presentation(xml_path)
      missing = File.join(dir, "part-a/missing.presentation.xml")
      returned = run_site(
        output: "site_spa", configuration: configuration, graph: graph,
        children: [compiled_leaf(source_id: "part-a/demo/part",
                                 xml_path: missing, model: model)],
      )
      bundle = spa_bundle(returned.path)
      schema1 = bundle["routes"].find do |route|
        route["kind"] == "clause" && route["path"].end_with?("clause-s1.html")
      end
      html = spa_chunk(returned.path, schema1)["entries"].first["content"]["html"]
      expect(html).to include("Schema 1 body.")
      expect(html.scan(/<img[^>]+src="([^"]+)"/).flatten.size).to eq(2)
    end

    it "uses the carried typed presentation model and falls back to the XML" do
      carried_root = run_spa(model: parsed_presentation(xml_path)).path
      carried_bundle = spa_bundle(carried_root)
      schema1 = carried_bundle["routes"].find do |route|
        route["kind"] == "clause" && route["path"].end_with?("clause-s1.html")
      end
      carried_html = spa_chunk(carried_root, schema1)["entries"].first["content"]["html"]

      reloaded_root = run_spa(model: nil).path
      reloaded_bundle = spa_bundle(reloaded_root)
      reloaded_schema1 = reloaded_bundle["routes"].find do |route|
        route["kind"] == "clause" && route["path"].end_with?("clause-s1.html")
      end
      reloaded_html = spa_chunk(reloaded_root, reloaded_schema1)["entries"].first["content"]["html"]

      expect(reloaded_bundle["routes"].map { |route| route["path"] })
        .to eq(carried_bundle["routes"].map { |route| route["path"] })
      expect(reloaded_html).to eq(carried_html)
    end
  end

  describe "pilot view configurations" do
    def view_query(path, view_name)
      unless File.file?(path)
        skip "pilot rendering configuration " \
             "#{path.delete_prefix("#{NextGraph::ROOT}/")} is not available"
      end

      loaded = Metanorma::Document::Collection::ConfigurationLoader.load_file(path)
      expect(loaded.valid?).to be(true)
      view = loaded.configuration.view(view_name)
      expect(view).not_to be_nil
      view.query
    end

    it "selects the S-4 section page grain with one-entry-per-route" do
      path = File.join(NextGraph::ROOT, "6-iho-s4", "s4-views.yaml")
      query = view_query(path, "site-pages")
      kinds = query.predicates.find { |predicate| predicate.field == "kind" }
      expect(kinds.values).to include("publication", "part", "section", "annex")

      loaded = Metanorma::Document::Collection::ConfigurationLoader.load_file(path)
      layout = loaded.configuration.layout("site-routes")
      expect(layout.strategy).to eq("one-entry-per-route")
      expect(layout.path_template).to eq("{ancestor_path}/{slug}.html")
    end

    it "selects the SMOL clause/schema page grain at depth 3" do
      path = File.join(NextGraph::ROOT, "3-suma-iso-10303", "smol-views.yaml")
      query = view_query(path, "site-pages")
      kinds = query.predicates.find { |predicate| predicate.field == "kind" }
      expect(kinds.values).to include("publication", "part", "clause")
      expect(query.depth).to eq(3)
    end
  end

  describe "S-4-style section pages" do
    def section_xml(number:, heading:, body:)
      write("part-a/a-#{number}.presentation.xml", <<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <metanorma xmlns="https://www.metanorma.org/ns/standoc" type="presentation" version="3.6.17" schema-version="v2.3.0" flavor="standoc">
        <bibdata type="standard"><title language="en" type="main">Section #{number} - #{heading}</title><docidentifier type="test">DEMO-#{number}</docidentifier></bibdata>
        <sections>
          <clause id="_sec_#{number}" number="#{number}" obligation="normative">
            <title>#{heading}</title>
            <fmt-title depth="1" id="_ft_#{number}">Section #{number} - #{heading}</fmt-title>
            <p id="p_#{number}">#{body}</p>
          </clause>
        </sections>
        </metanorma>
      XML
    end

    let(:part) do
      bibdata_record(title: "Demo Part", identifier: "IHO S-4 Part A")
    end

    let(:xml_100) do
      section_xml(number: "100", heading: "General",
                  body: "Section 100 body.")
    end

    let(:xml_200) do
      section_xml(number: "200", heading: "Schemes",
                  body: "Section 200 body.")
    end

    let(:documents) do
      [
        document_model(
          id: "parts/part-a/a-100", source_id: "part-a/a-100",
          relative_path: "a-100.adoc",
          document: document_element(
            title: "Section 100 - General", docnumber: "demo-100",
            sections: [section_element(id: "_sec_100",
                                       title: "Section 100 - General", level: 1)],
          ),
        ),
        document_model(
          id: "parts/part-a/a-200", source_id: "part-a/a-200",
          relative_path: "a-200.adoc",
          document: document_element(
            title: "Section 200 - Schemes", docnumber: "demo-200",
            sections: [section_element(id: "_sec_200",
                                       title: "Section 200 - Schemes", level: 1)],
          ),
        ),
      ]
    end

    let(:graph) do
      build_graph(parts: [part], documents: [document_set(documents)])
    end

    let(:configuration) do
      site_configuration(view_kinds: %w[publication part section], depth: 3)
    end

    def children(model: nil)
      [
        compiled_leaf(source_id: "part-a/a-100", xml_path: xml_100, model: model),
        compiled_leaf(source_id: "part-a/a-200", xml_path: xml_200, model: nil),
      ]
    end

    it "gives every section leaf its payload reference and fragment page" do
      sections = graph.nodes.select { |node| node.kind == "section" }
      expect(sections.map { |node| node.payload&.ref })
        .to contain_exactly("part-a/a-100", "part-a/a-200")
      expect(sections.map { |node| node.metadata["number"] })
        .to contain_exactly("100", "200")

      spa_root = run_site(
        output: "site_spa", configuration: configuration, graph: graph,
        children: children(model: parsed_presentation(xml_100)),
      ).path
      bundle = spa_bundle(spa_root)
      section_routes = bundle["routes"].select { |route| route["kind"] == "section" }
      expect(section_routes.map { |route| route["entry_id"] })
        .to contain_exactly("part-a-section-100-en", "part-a-section-200-en")
      pages = section_routes.to_h do |route|
        chunk = spa_chunk(spa_root, route)
        [route["entry_id"], chunk["entries"].first["content"]["html"]]
      end
      expect(pages["part-a-section-100-en"]).to include("Section 100 body.")
      expect(pages["part-a-section-100-en"]).not_to include("Section 200 body.")
      expect(pages["part-a-section-200-en"]).to include("Section 200 body.")
      expect(pages["part-a-section-200-en"]).not_to include("Section 100 body.")

      static_root = run_site(
        output: "site_static", configuration: configuration, graph: graph,
        children: children,
      ).path
      static_100 = File.join(
        static_root, "demo-en/edition-1-en/part-a-en/part-a-section-100-en.html"
      )
      static_200 = File.join(
        static_root, "demo-en/edition-1-en/part-a-en/part-a-section-200-en.html"
      )
      expect(File.read(static_100)).to include("Section 100 body.")
      expect(File.read(static_200)).to include("Section 200 body.")
      expect(static_page_files(static_root))
        .to eq(bundle["routes"].map { |route| route["path"].delete_prefix("/") }.sort)
    end
  end

  describe "bibliography anchors on fragment pages" do
    # A bibliography entry deserializes to Relaton item data, not to a
    # Lutaml node: the site model's content index must still route the
    # citations a clause page makes to it.
    def part_record(number)
      Relaton::Bib::Bibdata.from_yaml(<<~YAML)
        title:
          - language: en
            type: title-main
            content: Part #{number}
        type: standard
        docidentifier:
          - type: iso
            primary: true
            content: "10303-#{number}"
        edition:
          content: "1"
        language:
          - en
      YAML
    end

    def part_xml(number:, cited:)
      write("part-#{number}/presentation.xml", <<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <metanorma xmlns="https://www.metanorma.org/ns/standoc" type="presentation" version="3.6.17" schema-version="v2.3.0" flavor="standoc">
        <bibdata type="standard">
          <title language="en" type="title-intro">Automation systems and integration</title>
          <title language="en" type="title-main">Product data representation and exchange</title>
          <title language="en" type="title-part">Integrated generic resource: Part #{number}</title>
          <docidentifier type="test">DEMO-#{number}</docidentifier>
        </bibdata>
        <sections>
          <clause id="s1" obligation="normative">
            <title>Schema #{number}</title>
            <fmt-title depth="1" id="_ft_s1">Schema #{number}</fmt-title>
            <p id="p1">See <xref target="ref_other">Part #{cited}</xref> and <xref target="ext_ref">an external reference</xref>.</p>
          </clause>
        </sections>
        <bibliography><references id="_refs" normative="false" obligation="informative">
          <title>Bibliography</title>
          <bibitem id="ref_other" anchor="ref_other" type="standard">
            <formattedref>Part #{cited}</formattedref>
            <docidentifier type="test">DEMO-#{cited}</docidentifier>
            <title language="en" type="title-intro">Automation systems and integration</title>
            <title language="en" type="title-main">Product data representation and exchange</title>
            <title language="en" type="title-part">Integrated generic resource: Part #{cited}</title>
          </bibitem>
          <bibitem id="ext_ref" anchor="ext_ref" type="standard">
            <formattedref>External reference</formattedref>
            <docidentifier type="test">EXT-1</docidentifier>
            <title language="en" type="title-intro">Automation systems and integration</title>
            <title language="en" type="title-main">Product data representation and exchange</title>
            <title language="en" type="title-part">Integrated generic resource: Part 99</title>
          </bibitem>
        </references></bibliography>
        </metanorma>
      XML
    end

    let(:xml_41) { part_xml(number: "41", cited: "42") }
    let(:xml_42) { part_xml(number: "42", cited: "41") }

    let(:graph) do
      documents = %w[41 42].map do |number|
        document_model(
          id: "parts/iso-10303-#{number}/part",
          source_id: "part-#{number}/document",
          relative_path: "part-#{number}.adoc",
          document: document_element(
            title: "Part #{number}", docnumber: "demo-#{number}",
            sections: [section_element(id: "s1", title: "Schema #{number}",
                                       level: 1)],
          ),
        )
      end
      build_graph(parts: [part_record("41"), part_record("42")],
                  documents: documents)
    end

    let(:configuration) do
      site_configuration(view_kinds: %w[publication part clause], depth: 3)
    end

    def run_parts(output)
      leaves = [[41, xml_41], [42, xml_42]].map do |number, xml|
        compiled_leaf(source_id: "part-#{number}/document", xml_path: xml,
                      model: parsed_presentation(xml))
      end
      run_site(output: output, configuration: configuration, graph: graph,
               children: leaves)
    end

    def route_for(bundle, kind, part)
      bundle["routes"].find do |route|
        route["kind"] == kind && route["entry_id"].include?("part-#{part}-en")
      end
    end

    def spa_page(root, route)
      spa_chunk(root, route)["entries"].first["content"]["html"]
    end

    it "routes a clause page's citations to the cited document and to the " \
       "part page's bibliography without warnings" do
      returned = nil
      expect { returned = run_parts("site_spa") }
        .not_to output(a_string_including("has no route")).to_stdout

      bundle = spa_bundle(returned.path)
      part_41 = route_for(bundle, "part", "41")
      part_42 = route_for(bundle, "part", "42")
      clause_41 = route_for(bundle, "clause", "41")
      html = spa_page(returned.path, clause_41)
      expect(html).to include(%(href="#{part_42['path']}"))
      expect(html).to include(%(href="#{part_41['path']}#ext_ref"))
      expect(html).not_to include('href="#ext_ref"')
      part_html = spa_page(returned.path, part_41)
      expect(part_html).to include('id="ext_ref"')
      expect(part_html).to include('id="ref_other"')
    end

    it "resolves the other direction's citation and holds static parity" do
      spa = run_parts("site_spa")
      bundle = spa_bundle(spa.path)
      part_41 = route_for(bundle, "part", "41")
      part_42 = route_for(bundle, "part", "42")
      clause_42 = route_for(bundle, "clause", "42")
      expect(spa_page(spa.path, clause_42)).to include(%(href="#{part_41['path']}"))

      static_root = run_parts("site_static").path
      page = File.join(static_root, clause_42["path"].delete_prefix("/"))
      html = File.read(page)
      # Static pages link with the root-absolute route URLs that the rest
      # of the static chrome (navigation, breadcrumbs, assets) also uses.
      expect(html).to include(%(href="#{part_41['path']}"))
      expect(html).to include(%(href="#{part_42['path']}#ext_ref"))
      part_page = File.join(static_root, part_42["path"].delete_prefix("/"))
      expect(File.read(part_page)).to include('id="ext_ref"')
      expect(static_page_files(static_root))
        .to eq(bundle["routes"].map { |route| route["path"].delete_prefix("/") }.sort)
    end

    it "writes four disjoint reinflate slices whose union is the full static site" do
      numbers = %w[41 42 43 44]
      slice_graph = build_graph(
        parts: numbers.map { |number| part_record(number) },
        documents: numbers.map do |number|
          document_model(
            id: "parts/iso-10303-#{number}/part",
            source_id: "part-#{number}/document",
            relative_path: "part-#{number}.adoc",
            document: document_element(
              title: "Part #{number}", docnumber: "demo-#{number}",
              sections: [section_element(id: "s1", title: "Schema #{number}",
                                         level: 1)],
            ),
          )
        end,
      )
      leaves = numbers.map do |number|
        xml = part_xml(number: number, cited: number == "41" ? "42" : "41")
        compiled_leaf(source_id: "part-#{number}/document", xml_path: xml,
                      model: parsed_presentation(xml))
      end
      full = run_site(output: "site_static", configuration: configuration,
                      graph: slice_graph, children: leaves)
      routes = full.emission["routes"]
      page = lambda do |number|
        routes.find do |route|
          route["entry_ids"].include?("part-#{number}-en-clause-s1")
        end["file_path"]
      end
      full_files = static_page_files(full.path)
      FileUtils.rm_rf(File.join(dir, "build", "targets", "site"))

      root = File.join(dir, "build", "targets", "site", "_site-static")
      shard_pages = []
      manifests = []
      previous = []
      numbers.each_with_index do |number, index|
        returned = run_site(
          output: "site_static", configuration: configuration,
          graph: slice_graph, children: leaves,
          slice: { "index" => index, "total" => numbers.size,
                   "members" => ["part-#{number}"] },
        )
        now = static_page_files(returned.path)
        written = now - previous
        shard_pages << written
        expect(written).to include(page.call(number))
        expect(previous).not_to include(page.call(number))
        numbers.each do |other|
          next if other == number
          next if shard_pages.flatten.include?(page.call(other))

          expect(now).not_to include(page.call(other))
        end
        manifests << File.binread(File.join(root, "asset-manifest.json"))
        previous = now
      end
      expect(shard_pages.combination(2).all? { |a, b| (a & b).empty? }).to be(true)
      expect(shard_pages.flatten.sort).to eq(full_files)
      expect(manifests.uniq.size).to eq(1)
    end

    it "keys a sliced build apart from the full build and rejects slicing the SPA output" do
      full_workspace = NextGraph::GraphWorkspace.new(
        sample: dir, source_root: dir, out_root: dir
      )
      sliced_workspace = NextGraph::GraphWorkspace.new(
        sample: dir, source_root: dir, out_root: dir
      )
      slice = { "index" => 0, "total" => 2, "members" => ["part-41"] }
      sliced_workspace.reinflate_slice = slice
      expect(NextGraph::MetanormaCollectionSite.cache_variant(full_workspace)).to be_nil
      expect(NextGraph::MetanormaCollectionSite.cache_variant(sliced_workspace)).to eq(slice)

      leaves = [[41, xml_41], [42, xml_42]].map do |number, xml|
        compiled_leaf(source_id: "part-#{number}/document", xml_path: xml,
                      model: parsed_presentation(xml))
      end
      expect do
        run_site(output: "site_spa", configuration: configuration, graph: graph,
                 children: leaves, slice: slice)
      end.to raise_error(NextGraph::GraphActionError, /site-static outputs only/)
    end
  end

  describe "fragment diagnostics" do
    let(:part) { bibdata_record(title: "Demo Part", identifier: "IHO S-4 Part A") }

    let(:document) do
      document_element(
        title: "Demo Part", docnumber: "demo-1",
        sections: [section_element(id: "s1", title: "Schema 1", level: 1)],
      )
    end

    let(:graph) do
      model = document_model(
        id: "parts/demo/part", source_id: "part-a/demo/part",
        relative_path: "part-a/demo.adoc", document: document,
      )
      build_graph(parts: [part], documents: [model])
    end

    let(:configuration) do
      site_configuration(view_kinds: %w[publication part clause], depth: 3)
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
            <p id="p1">Schema 1 body with <xref target="missing_target">a dangling link</xref>.</p>
          </clause>
        </sections>
        </metanorma>
      XML
    end

    def run_with_leaf(xml:)
      run_site(
        output: "site_spa", configuration: configuration, graph: graph,
        children: [compiled_leaf(source_id: "part-a/demo/part",
                                 xml_path: xml, model: parsed_presentation(xml))],
      )
    end

    it "emits a clause page with a dangling link and reports it as a warning" do
      returned = nil
      expect do
        returned = run_with_leaf(xml: xml_path)
      end.to output(
        a_string_including("warning: Link from 'part-a-en-clause-s1' " \
                           "to 'missing_target' has no route")
      ).to_stdout
      bundle = spa_bundle(returned.path)
      clause = bundle["routes"].find { |route| route["kind"] == "clause" }
      expect(clause).not_to be_nil
      html = spa_chunk(returned.path, clause)["entries"].first["content"]["html"]
      expect(html).to include("Schema 1 body")

      static_root = run_site(
        output: "site_static", configuration: configuration, graph: graph,
        children: [compiled_leaf(source_id: "part-a/demo/part",
                                 xml_path: xml_path, model: nil)],
      ).path
      page = File.join(static_root, clause["path"].delete_prefix("/"))
      expect(File.read(page)).to include("Schema 1 body")
    end

    it "omits a clause page whose node is not in the payload model tree and warns" do
      mismatched = write("part-a/mismatched.presentation.xml", <<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <metanorma xmlns="https://www.metanorma.org/ns/standoc" type="presentation" version="3.6.17" schema-version="v2.3.0" flavor="standoc">
        <bibdata type="standard"><title language="en" type="main">Demo Part</title><docidentifier type="test">DEMO-1</docidentifier></bibdata>
        <sections>
          <clause id="other" obligation="normative">
            <title>Other</title>
            <fmt-title depth="1" id="_ft_other">Other</fmt-title>
            <p id="p_other">Other body.</p>
          </clause>
        </sections>
        </metanorma>
      XML
      returned = nil
      expect do
        returned = run_site(
          output: "site_spa", configuration: configuration, graph: graph,
          children: [compiled_leaf(source_id: "part-a/demo/part",
                                   xml_path: mismatched, model: nil)],
        )
      end.to output(
        a_string_including(
          "warning: View entry 'part-a-en-clause-s1' has no counterpart in " \
          "any payload model tree; its page is omitted",
        ),
      ).to_stdout
      bundle = spa_bundle(returned.path)
      clause_ids = bundle["routes"]
        .select { |route| route["kind"] == "clause" }
        .map { |route| route["entry_id"] }
      expect(clause_ids).not_to include("part-a-en-clause-s1")
    end
  end
end
