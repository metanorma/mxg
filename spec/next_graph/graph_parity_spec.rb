# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::GraphParity do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def write_config(dir)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: site-demo
      data_sources:
        - {id: views, file: views.yaml, kind: file:yaml}
    YAML
    write(dir, "views.yaml", <<~YAML)
      schema_version: "1"
      collection: demo
      edition: "1"
      views:
        - name: site-pages
          query: {kind: document}
        - name: leaf-pages
          query: {kind: section}
      layouts:
        - {name: routes, strategy: one-entry-per-route}
        - {name: pdf-layout, strategy: grouped}
      outputs:
        - {name: site_spa, kind: site-spa, view: site-pages, layout: routes, destination: _site}
        - {name: site_static, kind: site-static, view: site-pages, layout: routes, destination: _site-static}
        - {name: complete_edition, kind: pdf, view: leaf-pages, layout: pdf-layout, destination: build/pdf}
      site:
        base_url: https://example.test/demo
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: site-demo-processes
      models:
        - {id: site-spa, kind: metanorma:site-spa@1}
        - {id: site-static, kind: metanorma:site-static@1}
        - {id: pdf, kind: file:metanorma+pdf}
      processes:
        - id: render-spa
          processor: metanorma
          method: collection-site
          input:
            configuration: views
          output: site-spa
        - id: render-static
          processor: metanorma
          method: collection-site
          input:
            configuration: views
          output: site-static
        - id: render-pdf
          processor: metanorma
          method: collection-pdf
          input:
            configuration: views
          output: pdf
    YAML
    write(dir, "output.yml", <<~YAML)
      schema_version: "1"
      id: site-demo-output
      outputs:
        - id: site-spa-out
          processor: files
          method: write
          input: {model: site-spa}
          args: {destination: _site}
        - id: site-static-out
          processor: files
          method: write
          input: {model: site-static}
          args: {destination: _site-static}
        - id: pdf-out
          processor: files
          method: write
          input: {model: pdf}
          args: {destination: build/pdf}
    YAML
    input
  end

  SITEMAP_HEAD = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
  XML

  def sitemap(*routes)
    entries = routes.map do |route|
      "  <url><loc>https://example.test/demo/#{route}</loc></url>"
    end
    "#{SITEMAP_HEAD}#{entries.join("\n")}\n</urlset>\n"
  end

  def static_page(title:, links: [], anchor: nil, path: "index.html")
    anchors = anchor ? %(<h2 id="#{anchor}">#{title} details</h2>) : ""
    links_html = links.map { |href| %(<a href="#{href}">link</a>) }.join("\n")
    <<~HTML
      <!DOCTYPE html>
      <html lang="en">
      <head>
        <meta charset="utf-8">
        <title>#{title}</title>
        <meta property="og:type" content="website">
        <meta property="og:title" content="#{title}">
        <meta property="og:url" content="https://example.test/demo/#{path}">
        <meta property="og:image" content="/assets/og.png">
        <meta property="og:image:alt" content="Demo">
        <script type="application/ld+json">{"@context":"https://schema.org","@type":"WebSite","name":"Demo","url":"https://example.test/demo"}</script>
        <script type="application/ld+json">{"@context":"https://schema.org","@type":"WebPage","name":"#{title}","url":"https://example.test/demo/#{path}"}</script>
      </head>
      <body>
        <a class="skip-link" href="#main-content">Skip to content</a>
        <main id="main-content">
          <h1>#{title}</h1>
          #{anchors}
          #{links_html}
        </main>
      </body>
      </html>
    HTML
  end

  def spa_shell
    <<~HTML
      <!DOCTYPE html>
      <html lang="en">
      <head>
        <meta charset="utf-8">
        <title>Demo</title>
        <meta property="og:type" content="website">
        <meta property="og:title" content="Demo">
        <meta property="og:url" content="https://example.test/demo">
        <meta property="og:image" content="/assets/og.png">
        <meta property="og:image:alt" content="Demo">
        <script type="application/ld+json">{"@context":"https://schema.org","@type":"WebSite","name":"Demo","url":"https://example.test/demo"}</script>
      </head>
      <body>
        <a class="skip-link" href="#main-content">Skip to content</a>
        <div id="app"></div>
      </body>
      </html>
    HTML
  end

  def write_site(dir)
    routes = ["index.html", "doc-1.html"]
    write(dir, "_site/site-bundle.json", JSON.pretty_generate(
      "schema_version" => "1",
      "metadata" => { "base_url" => "https://example.test/demo" },
      "routes" => [
        { "path" => "/index.html", "file_path" => "index.html",
          "title" => "Home", "kind" => "publication",
          "entry_ids" => ["home"], "data_chunk" => "data/index.json" },
        { "path" => "/doc-1.html", "file_path" => "doc-1.html",
          "title" => "Doc 1", "kind" => "document",
          "entry_ids" => ["doc-1"], "data_chunk" => "data/doc-1.json" },
      ],
      "view_entries" => [
        { "id" => "home", "route" => "/index.html", "node_type" => "publication",
          "title" => "Home" },
        { "id" => "doc-1", "route" => "/doc-1.html", "node_type" => "document",
          "title" => "Doc 1" },
      ],
      "search" => {
        "documents" => routes.map do |route|
          { "id" => route, "route" => "/#{route}", "title" => route }
        end,
      },
      "redirects" => [],
      "variants" => [],
    ))
    write(dir, "_site/data/index.json", JSON.pretty_generate(
      "route" => { "path" => "/index.html", "kind" => "publication" },
      "entries" => [
        { "id" => "home", "route" => "/index.html", "node_type" => "publication",
          "title" => "Home", "anchor" => "home",
          "links" => [{ "type" => "contains", "target" => "doc-1",
                        "route" => "/doc-1.html" }] },
      ],
    ))
    write(dir, "_site/data/doc-1.json", JSON.pretty_generate(
      "route" => { "path" => "/doc-1.html", "kind" => "document" },
      "entries" => [
        { "id" => "doc-1", "route" => "/doc-1.html", "node_type" => "document",
          "title" => "Doc 1", "anchor" => "doc-1", "links" => [] },
      ],
    ))
    write(dir, "_site/index.html", spa_shell)
    write(dir, "_site/404.html", spa_shell)
    write(dir, "_site/sitemap.xml", sitemap(*routes))
    write(dir, "_site/robots.txt", "User-agent: *\nAllow: /\n")
    write(dir, "_site/_redirects", "/* /index.html 200\n")

    write(dir, "_site-static/sitemap.xml", sitemap(*routes))
    write(dir, "_site-static/robots.txt", "User-agent: *\nAllow: /\n")
    write(dir, "_site-static/404.html",
          static_page(title: "Not found", path: "404.html"))
    write(dir, "_site-static/index.html",
          static_page(title: "Home", links: ["/doc-1.html#overview"],
                      path: "index.html"))
    write(dir, "_site-static/doc-1.html",
          static_page(title: "Doc 1", links: ["/index.html"],
                      anchor: "overview", path: "doc-1.html"))
    write(dir, "_site-static/assets/search-index.json", JSON.pretty_generate(
      "documents" => routes.map do |route|
        { "id" => route, "route" => "/#{route}", "title" => route }
      end,
    ))
  end

  def write_emission(dir, output_id, output_name, view:, routes:, entries:,
                     layout: "routes")
    write(dir, "build/collection/emissions/#{output_id}.json", JSON.pretty_generate(
      "output" => output_name, "view" => view, "layout" => layout,
      "routes" => routes, "entries" => entries,
    ))
  end

  def site_route(path, file_path, title, kind, entry_ids)
    { "path" => path, "file_path" => file_path, "title" => title,
      "kind" => kind, "entry_ids" => entry_ids }
  end

  def site_entry(id, route, node_type, title, links = [])
    { "id" => id, "route" => route, "node_type" => node_type, "title" => title,
      "anchor" => id, "links" => links }
  end

  def healthy_emissions(dir, static_route: "/doc-1.html", static_file: "doc-1.html")
    write_emission(
      dir, "site-spa-out", "site_spa", view: "site-pages",
      routes: [
        site_route("/index.html", "index.html", "Home", "publication", ["home"]),
        site_route("/doc-1.html", "doc-1.html", "Doc 1", "document", ["doc-1"]),
      ],
      entries: [
        site_entry("home", "/index.html", "publication", "Home",
                   [{ "type" => "contains", "target" => "doc-1",
                      "route" => "/doc-1.html" }]),
        site_entry("doc-1", "/doc-1.html", "document", "Doc 1"),
      ],
    )
    write_emission(
      dir, "site-static-out", "site_static", view: "site-pages",
      routes: [
        site_route("/index.html", "index.html", "Home", "publication", ["home"]),
        site_route(static_route, static_file, "Doc 1", "document", ["doc-1"]),
      ],
      entries: [
        site_entry("home", "/index.html", "publication", "Home",
                   [{ "type" => "contains", "target" => "doc-1",
                      "route" => static_route }]),
        site_entry("doc-1", static_route, "document", "Doc 1"),
      ],
    )
  end

  def parity(dir, input)
    resolver = NextGraph::GraphResolver.new([input])
    workspace = NextGraph::GraphWorkspace.new(sample: dir, source_root: dir,
                                              out_root: dir)
    described_class.new(resolver: resolver, workspace: workspace)
  end

  it "passes on a healthy site (routes, entries, links, search, sitemap, a11y)" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir)
      expect(parity(dir, input).diagnostics).to eq([])
    end
  end

  it "reads emission records from the build store (GraphRecord emissions)" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      store = NextGraph::GraphStore.new
      spa_record = NextGraph::GraphRecord.from(
        "output" => "site_spa", "view" => "site-pages", "layout" => "routes",
        "routes" => [
          site_route("/index.html", "index.html", "Home", "publication", ["home"]),
          site_route("/doc-1.html", "doc-1.html", "Doc 1", "document", ["doc-1"]),
        ],
        "entries" => [
          site_entry("home", "/index.html", "publication", "Home",
                     [{ "type" => "contains", "target" => "doc-1",
                        "route" => "/doc-1.html" }]),
          site_entry("doc-1", "/doc-1.html", "document", "Doc 1"),
        ],
      )
      static_record = NextGraph::GraphRecord.from(
        "output" => "site_static", "view" => "site-pages", "layout" => "routes",
        "routes" => [
          site_route("/index.html", "index.html", "Home", "publication", ["home"]),
          site_route("/doc-1.html", "doc-1.html", "Doc 1", "document", ["doc-1"]),
        ],
        "entries" => [
          site_entry("home", "/index.html", "publication", "Home",
                     [{ "type" => "contains", "target" => "doc-1",
                        "route" => "/doc-1.html" }]),
          site_entry("doc-1", "/doc-1.html", "document", "Doc 1"),
        ],
      )
      [
        ["site-spa", "metanorma:site-spa@1", spa_record],
        ["site-static", "metanorma:site-static@1", static_record],
      ].each do |id, kind, emission|
        store << NextGraph::GraphModel.new(id: id, kind: kind,
                                           emission: emission)
      end

      resolver = NextGraph::GraphResolver.new([input])
      workspace = NextGraph::GraphWorkspace.new(sample: dir, source_root: dir,
                                                out_root: dir)
      diagnostics = described_class.new(resolver: resolver, workspace: workspace,
                                        store: store).diagnostics
      expect(diagnostics.select { |d| d.severity == "error" }).to eq([])
    end
  end

  it "reports a renamed node in one emission with both sides" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir, static_route: "/doc-two.html", static_file: "doc-two.html")
      diagnostics = parity(dir, input).diagnostics
      renamed_route = diagnostics.find { |item| item.code == "mxg:parity/renamed-route" }
      expect(renamed_route).not_to be_nil
      expect(renamed_route.params["left_route"]).to eq("doc-1.html")
      expect(renamed_route.params["right_route"]).to eq("doc-two.html")
      expect(renamed_route.params["title"]).to eq("Doc 1")
      renamed_entry = diagnostics.find { |item| item.code == "mxg:parity/renamed-entry" }
      expect(renamed_entry).not_to be_nil
      entry_params = NextGraph::GraphDiagnosticReport.record_value(renamed_entry.params)
      expect(entry_params).to include(
        "entry" => "doc-1", "left_route" => "doc-1.html",
        "right_route" => "doc-two.html"
      )
    end
  end

  it "reports a missing route and entry in one emission with both sides" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      write_emission(
        dir, "site-spa-out", "site_spa", view: "site-pages",
        routes: [
          site_route("/index.html", "index.html", "Home", "publication", ["home"]),
          site_route("/doc-1.html", "doc-1.html", "Doc 1", "document", ["doc-1"]),
        ],
        entries: [
          site_entry("home", "/index.html", "publication", "Home",
                     [{ "type" => "contains", "target" => "doc-1",
                        "route" => "/doc-1.html" }]),
          site_entry("doc-1", "/doc-1.html", "document", "Doc 1"),
        ],
      )
      write_emission(
        dir, "site-static-out", "site_static", view: "site-pages",
        routes: [
          site_route("/index.html", "index.html", "Home", "publication", ["home"]),
        ],
        entries: [site_entry("home", "/index.html", "publication", "Home")],
      )
      diagnostics = parity(dir, input).diagnostics
      missing_route = diagnostics.find { |item| item.code == "mxg:parity/missing-route" }
      expect(missing_route).not_to be_nil
      route_params = NextGraph::GraphDiagnosticReport.record_value(missing_route.params)
      expect(route_params).to include(
        "route" => "doc-1.html", "left" => "site-spa-out",
        "right" => "site-static-out"
      )
      missing_entry = diagnostics.find { |item| item.code == "mxg:parity/missing-entry" }
      expect(missing_entry).not_to be_nil
      entry_params = NextGraph::GraphDiagnosticReport.record_value(missing_entry.params)
      expect(entry_params).to include(
        "entry" => "doc-1", "left" => "site-spa-out",
        "right" => "site-static-out"
      )
    end
  end

  it "reports unresolved internal links and anchors" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      write(dir, "_site-static/index.html",
            static_page(title: "Home",
                        links: ["/doc-1.html#missing", "/nope.html"]))
      diagnostics = parity(dir, input).diagnostics
      codes = diagnostics.map(&:code)
      expect(codes).to include("mxg:parity/unresolved-anchor",
                               "mxg:parity/unresolved-link")
      anchor = diagnostics.find { |item| item.code == "mxg:parity/unresolved-anchor" }
      expect(anchor.params["fragment"]).to eq("missing")
      link = diagnostics.find { |item| item.code == "mxg:parity/unresolved-link" }
      expect(link.params["target"]).to eq("nope.html")
    end
  end

  it "reports incomplete search indexes, broken redirects and missing files" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      bundle_path = File.join(dir, "_site", "site-bundle.json")
      bundle = JSON.parse(File.read(bundle_path))
      bundle["search"]["documents"] = [bundle["search"]["documents"].first]
      bundle["redirects"] = [{ "from" => "/old.html", "to" => "/gone.html" }]
      File.write(bundle_path, JSON.pretty_generate(bundle))
      write(dir, "_site-static/assets/search-index.json", JSON.pretty_generate(
        "documents" => [{ "id" => "index.html", "route" => "/index.html" }],
      ))
      File.delete(File.join(dir, "_site", "robots.txt"))

      diagnostics = parity(dir, input).diagnostics
      codes = diagnostics.map(&:code)
      expect(codes.count("mxg:site/search-index-incomplete")).to eq(2)
      expect(codes).to include("mxg:site/unresolved-redirect",
                               "mxg:site/missing-file")
    end
  end

  it "runs accessibility checks on the static routes" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      broken = File.read(File.join(dir, "_site-static", "index.html"))
                   .sub('<html lang="en">', "<html>")
                   .sub('id="main-content"', 'id="content"')
                   .sub("<h1>Home</h1>",
                        "<h1>Home</h1><div id=\"dup\"></div><div id=\"dup\"></div>" \
                        "<button></button><img src=\"diagram.png\">")
      File.write(File.join(dir, "_site-static", "index.html"), broken)

      diagnostics = parity(dir, input).diagnostics
      codes = diagnostics.map(&:code)
      expect(codes).to include(
        "mxg:a11y/missing-language", "mxg:a11y/missing-main-landmark",
        "mxg:a11y/duplicate-id", "mxg:a11y/unlabelled-control",
        "mxg:a11y/image-alt", "mxg:parity/unresolved-asset"
      )
      image = diagnostics.find { |item| item.code == "mxg:a11y/image-alt" }
      expect(image.severity).to eq("warning")
    end
  end


  it "resolves relative image srcs in SPA chunks against the page route" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir)
      write(dir, "_site/assets/present.png", "png")
      chunk_path = File.join(dir, "_site", "data", "doc-1.json")
      chunk = JSON.parse(File.read(chunk_path))
      chunk["entries"].first["content"] = {
        "html" => '<img src="assets/present.png"><img src="assets/missing.png">',
      }
      File.write(chunk_path, JSON.pretty_generate(chunk))

      diagnostics = parity(dir, input).diagnostics
      assets = diagnostics.select { |item| item.code == "mxg:parity/unresolved-asset" }
      expect(assets.map { |item| item.params["src"] }).to eq(["assets/missing.png"])
    end
  end

  it "checks the start route and symbolic variant routing" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir)
      bundle_path = File.join(dir, "_site", "site-bundle.json")
      bundle = JSON.parse(File.read(bundle_path))
      bundle["metadata"]["start_route"] = "/nope.html"
      bundle["variants"] = [
        { "name" => "edition",
          "values" => [
            { "value" => "1", "route" => "/index.html", "default" => true,
              "prerelease" => false },
            { "value" => "2", "route" => "/missing.html",
              "prerelease" => false },
          ] },
      ]
      File.write(bundle_path, JSON.pretty_generate(bundle))
      diagnostics = parity(dir, input).diagnostics
      codes = diagnostics.map(&:code)
      expect(codes).to include(
        "mxg:site/unresolved-start-route",
        "mxg:site/unresolved-variant-route",
        "mxg:site/variant-routing"
      )

      bundle["metadata"]["start_route"] = "/index.html"
      bundle["variants"].first["values"].last["route"] = "/doc-1.html"
      bundle["redirects"] = [{ "from" => "/latest/index.html", "to" => "/index.html" }]
      File.write(bundle_path, JSON.pretty_generate(bundle))
      fixed = parity(dir, input).diagnostics.map(&:code)
      expect(fixed).not_to include(
        "mxg:site/unresolved-start-route",
        "mxg:site/unresolved-variant-route",
        "mxg:site/variant-routing"
      )
    end
  end

  it "checks PDF emissions and cross-emission leaf coverage" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir)
      write_emission(
        dir, "pdf-out", "complete_edition", view: "leaf-pages",
        routes: [{ "path" => "/demo.pdf", "file_path" => "demo.pdf",
                   "title" => "Complete edition", "kind" => "pdf",
                   "entry_ids" => %w[doc-1 orphan] }],
        entries: [
          site_entry("doc-1", "/demo.pdf", "section", "Doc 1"),
          site_entry("orphan", "/demo.pdf", "section", "Orphan"),
        ],
      )
      write(dir, "build/registry.json", JSON.pretty_generate(
        "pdf-out" => { "destination" => "build/pdf", "files" => ["demo.pdf"] },
      ))
      write(dir, "build/pdf/demo.pdf", "%PDF-1.7\n")

      diagnostics = parity(dir, input).diagnostics
      missing = diagnostics.find { |item| item.code == "mxg:parity/missing-entry" }
      expect(missing).not_to be_nil
      expect(missing.params["entry"]).to eq("orphan")

      write(dir, "build/pdf/demo.pdf", "not a pdf")
      invalid = parity(dir, input).diagnostics.find do |item|
        item.code == "mxg:parity/invalid-pdf"
      end
      expect(invalid).not_to be_nil
    end
  end

  it "reports a PDF emission route that no written artifact file carries" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir)
      route = "editions/demo-en/demo-complete-edition.pdf"
      write_emission(
        dir, "pdf-out", "complete_edition", view: "leaf-pages",
        routes: [{ "path" => "/#{route}", "file_path" => route,
                   "title" => "Complete edition", "kind" => "pdf",
                   "entry_ids" => ["doc-1"] }],
        entries: [site_entry("doc-1", "/#{route}", "section", "Doc 1")],
      )
      write(dir, "build/registry.json", JSON.pretty_generate(
        "pdf-out" => { "destination" => ".", "files" => ["demo-complete-edition.pdf"] },
      ))
      write(dir, "demo-complete-edition.pdf", "%PDF-1.7\n")

      diagnostics = parity(dir, input).diagnostics
      unwritten = diagnostics.find do |item|
        item.code == "mxg:parity/unwritten-route"
      end
      expect(unwritten).not_to be_nil
      expect(unwritten.params["output"]).to eq("pdf-out")
      expect(unwritten.params["route"]).to eq(route)
      expect(unwritten.params["files"]).to eq(["demo-complete-edition.pdf"])

      # writing the PDF at the declared route path resolves the diagnostic
      write(dir, route, "%PDF-1.7\n")
      write(dir, "build/registry.json", JSON.pretty_generate(
        "pdf-out" => { "destination" => ".", "files" => [route] },
      ))
      fixed = parity(dir, input).diagnostics
      expect(fixed.map(&:code)).not_to include("mxg:parity/unwritten-route")
    end
  end

  it "does not route-compare a whole-publication PDF that shares the site view" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir)
      write_emission(
        dir, "pdf-out", "complete_edition", view: "site-pages",
        layout: "pdf-layout",
        routes: [{ "path" => "/demo.pdf", "file_path" => "demo.pdf",
                   "title" => "Complete edition", "kind" => "pdf",
                   "entry_ids" => %w[home doc-1] }],
        entries: [
          site_entry("home", "/demo.pdf", "publication", "Home"),
          site_entry("doc-1", "/demo.pdf", "document", "Doc 1"),
        ],
      )
      write(dir, "build/registry.json", JSON.pretty_generate(
        "pdf-out" => { "destination" => "build/pdf", "files" => ["demo.pdf"] },
      ))
      write(dir, "build/pdf/demo.pdf", "%PDF-1.7\n")

      codes = parity(dir, input).diagnostics.map(&:code)
      expect(codes).not_to include(
        "mxg:parity/renamed-route", "mxg:parity/missing-route",
        "mxg:parity/renamed-entry", "mxg:parity/missing-entry",
      )
    end
  end

  it "reports missing, invalid and mismatched JSON-LD structured data" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir)
      page_path = File.join(dir, "_site-static", "doc-1.html")
      html = File.read(page_path)

      File.write(page_path,
                 html.gsub(%r{<script type="application/ld\+json">.*?</script>}m, ""))
      missing = parity(dir, input).diagnostics.find do |item|
        item.code == "mxg:site/missing-structured-data"
      end
      expect(missing).not_to be_nil
      expect(missing.params["page"]).to eq("doc-1.html")

      invalid = html.sub(
        %r{<script type="application/ld\+json">.*?</script>}m,
        '<script type="application/ld+json">{not json</script>',
      )
      File.write(page_path, invalid)
      invalid_codes = parity(dir, input).diagnostics.map(&:code)
      expect(invalid_codes).to include("mxg:site/invalid-structured-data")

      wrong_url = html.sub(
        '"url":"https://example.test/demo/doc-1.html"',
        '"url":"https://example.test/demo/other.html"',
      )
      File.write(page_path, wrong_url)
      mismatch = parity(dir, input).diagnostics.find do |item|
        item.code == "mxg:site/invalid-structured-data"
      end
      expect(mismatch).not_to be_nil
      expect(mismatch.params["route"]).to eq("doc-1.html")
    end
  end

  it "reports missing Open Graph metadata, image alt and mismatched og:url" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir)
      page_path = File.join(dir, "_site-static", "doc-1.html")
      html = File.read(page_path)

      no_title = html.sub('<meta property="og:title" content="Doc 1">', "")
      File.write(page_path, no_title)
      missing = parity(dir, input).diagnostics.find do |item|
        item.code == "mxg:site/missing-open-graph" &&
          item.params["field"] == "og:title"
      end
      expect(missing).not_to be_nil

      no_alt = html.sub('<meta property="og:image:alt" content="Demo">', "")
      File.write(page_path, no_alt)
      alt = parity(dir, input).diagnostics.find do |item|
        item.code == "mxg:site/missing-open-graph" &&
          item.params["field"] == "og:image:alt"
      end
      expect(alt).not_to be_nil

      wrong_url = html.sub(
        '<meta property="og:url" content="https://example.test/demo/doc-1.html">',
        '<meta property="og:url" content="https://example.test/demo/other.html">',
      )
      File.write(page_path, wrong_url)
      mismatch = parity(dir, input).diagnostics.find do |item|
        item.code == "mxg:site/invalid-open-graph"
      end
      expect(mismatch).not_to be_nil
      expect(mismatch.params["route"]).to eq("doc-1.html")
    end
  end

  it "checks the SPA view entry index against routes and chunk payloads" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir)
      bundle_path = File.join(dir, "_site", "site-bundle.json")
      bundle = JSON.parse(File.read(bundle_path))

      dropped = JSON.parse(JSON.generate(bundle))
      dropped["view_entries"].reject! { |entry| entry["id"] == "doc-1" }
      File.write(bundle_path, JSON.pretty_generate(dropped))
      unknown = parity(dir, input).diagnostics.select do |item|
        item.code == "mxg:site/unresolved-view-entry"
      end
      expect(unknown.map { |item| item.params["entry"] }).to include("doc-1")
      expect(unknown.map { |item| item.params["route"] })
        .to include("doc-1.html")

      duplicated = JSON.parse(JSON.generate(bundle))
      duplicated["view_entries"] << { "id" => "home", "route" => "/index.html" }
      File.write(bundle_path, JSON.pretty_generate(duplicated))
      expect(parity(dir, input).diagnostics.map(&:code))
        .to include("mxg:site/duplicate-view-entry")

      dangling = JSON.parse(JSON.generate(bundle))
      dangling["view_entries"] << { "id" => "ghost", "route" => "/ghost.html" }
      File.write(bundle_path, JSON.pretty_generate(dangling))
      ghost = parity(dir, input).diagnostics.find do |item|
        item.code == "mxg:site/unresolved-view-entry" &&
          item.params["entry"] == "ghost"
      end
      expect(ghost).not_to be_nil
      expect(ghost.params["route"]).to eq("/ghost.html")

      absent = JSON.parse(JSON.generate(bundle))
      absent.delete("view_entries")
      File.write(bundle_path, JSON.pretty_generate(absent))
      expect(parity(dir, input).diagnostics.map(&:code))
        .to include("mxg:site/missing-view-entries")
    end
  end

  it "checks cross-document anchors and image alt in SPA chunk content" do
    Dir.mktmpdir("mxg-parity") do |dir|
      input = write_config(dir)
      write_site(dir)
      healthy_emissions(dir)
      write(dir, "_site/assets/present.png", "png")
      chunk_path = File.join(dir, "_site", "data", "doc-1.json")
      chunk = JSON.parse(File.read(chunk_path))
      chunk["entries"].first["content"] = {
        "html" => '<h2 id="overview">Overview</h2>' \
                  '<a href="/index.html#home">Home</a>' \
                  '<a href="/index.html#missing">Missing</a>' \
                  '<a href="#overview">Local</a>' \
                  '<a href="#nope">Local missing</a>' \
                  '<a href="/nope.html">Unknown route</a>' \
                  '<a href="https://example.test">External</a>' \
                  '<img src="assets/present.png">' \
                  '<img src="assets/present.png" alt="Diagram">',
      }
      File.write(chunk_path, JSON.pretty_generate(chunk))

      diagnostics = parity(dir, input).diagnostics
      anchors = diagnostics.select do |item|
        item.code == "mxg:parity/unresolved-anchor"
      end
      expect(anchors.map { |item| item.params["fragment"] })
        .to contain_exactly("missing", "nope")
      link = diagnostics.find { |item| item.code == "mxg:parity/unresolved-link" }
      expect(link).not_to be_nil
      expect(link.params["href"]).to eq("/nope.html")
      image = diagnostics.find do |item|
        item.code == "mxg:a11y/image-alt" &&
          item.params["page"] == "doc-1.html"
      end
      expect(image).not_to be_nil
      expect(image.severity).to eq("warning")
      expect(image.params["count"]).to eq(1)
    end
  end
end
