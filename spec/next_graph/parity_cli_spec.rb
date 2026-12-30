# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

# The run wiring of the cross-artifact parity harness (#19): the
# `mxg parity CONFIG...` command over built outputs and its JSON/report
# surfaces, and the `mxg build --parity` flag.
RSpec.describe "parity harness run wiring" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def run_cli(*args)
    original = $stdout
    $stdout = StringIO.new
    error = nil
    begin
      NextGraph::CLI.start(args)
    rescue StandardError => e
      error = e
    end
    [$stdout.string, error]
  ensure
    $stdout = original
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
      layouts:
        - {name: routes, strategy: one-entry-per-route}
      outputs:
        - {name: site_spa, kind: site-spa, view: site-pages, layout: routes, destination: _site}
        - {name: site_static, kind: site-static, view: site-pages, layout: routes, destination: _site-static}
      site:
        base_url: https://example.test/demo
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: site-demo-processes
      models:
        - {id: site-spa, kind: metanorma:site-spa@1}
        - {id: site-static, kind: metanorma:site-static@1}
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
    YAML
    input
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

  SITEMAP = <<~XML
    <?xml version="1.0" encoding="UTF-8"?>
    <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
      <url><loc>https://example.test/demo/index.html</loc></url>
      <url><loc>https://example.test/demo/doc-1.html</loc></url>
    </urlset>
  XML

  def write_site(dir)
    routes = ["index.html", "doc-1.html"]
    write(dir, "_site/site-bundle.json", JSON.pretty_generate(
      "schema_version" => "1",
      "metadata" => { "base_url" => "https://example.test/demo" },
      "routes" => [
        { "path" => "/index.html", "title" => "Home", "kind" => "publication",
          "entry_id" => "home", "data_chunk" => "data/index.json" },
        { "path" => "/doc-1.html", "title" => "Doc 1", "kind" => "document",
          "entry_id" => "doc-1", "data_chunk" => "data/doc-1.json" },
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
    write(dir, "_site/sitemap.xml", SITEMAP)
    write(dir, "_site/robots.txt", "User-agent: *\nAllow: /\n")
    write(dir, "_site/_redirects", "/* /index.html 200\n")

    write(dir, "_site-static/sitemap.xml", SITEMAP)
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

    write_emission(dir, "site-spa-out", "site_spa")
    write_emission(dir, "site-static-out", "site_static")
  end

  def write_emission(dir, output_id, output_name)
    write(dir, "build/collection/emissions/#{output_id}.json",
          JSON.pretty_generate(
            "output" => output_name, "view" => "site-pages",
            "layout" => "routes",
            "routes" => [
              { "path" => "/index.html", "file_path" => "index.html",
                "title" => "Home", "kind" => "publication",
                "entry_ids" => ["home"] },
              { "path" => "/doc-1.html", "file_path" => "doc-1.html",
                "title" => "Doc 1", "kind" => "document",
                "entry_ids" => ["doc-1"] },
            ],
            "entries" => [
              { "id" => "home", "route" => "/index.html",
                "node_type" => "publication", "title" => "Home",
                "anchor" => "home", "links" => [
                  { "type" => "contains", "target" => "doc-1",
                    "route" => "/doc-1.html" },
                ] },
              { "id" => "doc-1", "route" => "/doc-1.html",
                "node_type" => "document", "title" => "Doc 1",
                "anchor" => "doc-1", "links" => [] },
            ],
          ))
  end

  it "runs mxg parity over healthy built outputs and reports ok" do
    Dir.mktmpdir("mxg-parity-cli") do |dir|
      input = write_config(dir)
      write_site(dir)

      output, error = run_cli("parity", input)

      expect(error).to be_nil
      expect(output).to include("parity: ok (2 outputs)")
    end
  end

  it "emits the parity diagnostics as JSON and fails on a broken site" do
    Dir.mktmpdir("mxg-parity-cli") do |dir|
      input = write_config(dir)
      write_site(dir)
      page = File.join(dir, "_site-static", "doc-1.html")
      File.write(page, File.read(page).sub('href="/index.html"',
                                           'href="/missing.html"'))

      output, error = run_cli("parity", input, "--json")

      expect(error).to be_a(NextGraph::GraphValidationError)
      expect(error.message).to include("parity failed")
      document = JSON.parse(output)
      expect(document["passed"]).to eq(false)
      expect(document["diagnostics"].map { |item| item["code"] })
        .to include("mxg:parity/unresolved-link")
    end
  end

  it "writes the aggregated parity report to a file" do
    Dir.mktmpdir("mxg-parity-cli") do |dir|
      input = write_config(dir)
      write_site(dir)
      page = File.join(dir, "_site-static", "index.html")
      File.write(page, File.read(page).sub('href="/doc-1.html#overview"',
                                           'href="/doc-1.html#nope"'))
      report_path = File.join(dir, "parity-report.json")

      _output, error = run_cli("parity", input, "--json",
                               "--report", report_path)

      expect(error).to be_a(NextGraph::GraphValidationError)
      expect(File.file?(report_path)).to be(true)
      report = JSON.parse(File.read(report_path))
      expect(report["diagnostics"].map { |item| item["code"] })
        .to include("mxg:parity/unresolved-anchor")
    end
  end

  def write_build_config(dir)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: demo
      data_sources:
        - {id: data-a, file: a.yaml, kind: file:yaml}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: demo-processes
      models:
        - {id: out-a, kind: file:metanorma+adoc}
      processes:
        - id: render-a
          processor: datastruct
          method: data2text
          input:
            data: data-a
          output: out-a
    YAML
    write(dir, "output.yml", <<~YAML)
      schema_version: "1"
      id: demo-output
      outputs:
        - id: out-a
          processor: files
          method: write
          input:
            model: out-a
          args:
            destination: out-a
    YAML
    write(dir, "a.yaml", "title: A\nvalue: 1\n")
    input
  end

  it "runs the parity hook from mxg build --parity" do
    Dir.mktmpdir("mxg-parity-cli") do |dir|
      input = write_build_config(dir)

      output, error = run_cli("build", input, "--parity")

      expect(error).to be_nil
      expect(output).to include("validate: ok")
      report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
      expect(report["status"]).to eq("ok")
    end
  end
end
