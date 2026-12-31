# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::Delivery::SiteVerifier do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def build_site(dir)
    write(dir, "index.html", <<~HTML)
      <html><body>
      <a href="member_a.xml.0.html#sec">section</a>
      <a href="schema_docs/doc_demo_schema.html">schema</a>
      <a href="missing.html">dead</a>
      <a href="https://example.com/">external</a>
      <a href="#nowhere">intra</a>
      <a href="#top">top</a>
      <span id="top">top</span>
      <svg><a href="#missing-hotspot">hot</a><a href="#top">ok</a></svg>
      </body></html>
    HTML
    write(dir, "member_a.xml.0.html", <<~HTML)
      <html><body><h2 id="sec">Section A</h2></body></html>
    HTML
    write(dir, "sub/page.html", <<~HTML)
      <html><body><a href="../index.html#top">back</a></body></html>
    HTML
    write(dir, "iso10303-41_index.html",
          "<html><body><p>index</p></body></html>")
    write(dir, "schema_docs/doc_demo_schema.html", <<~HTML)
      <html><body>
      <p>This schema demonstrates the remark contract.</p>
      <pre><code>SCHEMA demo_schema; END_SCHEMA;</code></pre>
      </body></html>
    HTML
    write(dir, "schema_docs/doc_broken_schema.html", <<~HTML)
      <html><body><p>SCHEMA broken_schema;</p><p>END_SCHEMA;</p></body></html>
    HTML
    write(dir, "plain_schemas/demo_schema.exp", <<~EXP)
      SCHEMA demo_schema;
        (*"demo_schema" This schema demonstrates the remark contract.
        *)
        TYPE label = STRING;
        END_TYPE;

        ENTITY person;
          name : label;
        END_ENTITY;
      END_SCHEMA;
    EXP
    write(dir, "leak.html", <<~HTML)
      <html><body>
      <p>/home/builder/work/source/doc.adoc and image::foo.png[]</p>
      <pre>(*"demo_schema.__note")</pre>
      </body></html>
    HTML
    write(dir, "document.1.xml.0.err.html", <<~HTML)
      <html><body>
      <h2 id="Referencing">Referencing</h2>
      <table border="1">
      <thead><th>Line</th><th>ID</th><th>Error</th><th>Message</th><th>Context</th><th>Severity</th></thead>
      <tbody>
      <tr><td>1</td><th>id-1</th><td>ISO_56</td><td>undefined</td><td></td><td>2</td></tr>
      <tr><td>2</td><th>id-2</th><td>ISO_56</td><td>undefined</td><td></td><td>2</td></tr>
      </tbody></table>
      <h2 id="Style">Style</h2>
      <table border="1">
      <thead><th>Line</th><th>ID</th><th>Error</th><th>Message</th><th>Context</th><th>Severity</th></thead>
      <tbody>
      <tr><td>3</td><th>id-3</th><td>STANDOC_48</td><td>x</td><td></td><td>1</td></tr>
      </tbody></table>
      </body></html>
    HTML
  end

  around do |example|
    Dir.mktmpdir("mxg-delivery-site") do |dir|
      @site = File.join(dir, "site")
      FileUtils.mkdir_p(@site)
      build_site(@site)
      example.run
    end
  end

  it "censuses links, fragments, hotspots, inventory, page shape and diagnostics" do
    report = described_class.new(@site).verify

    expect(report.total_links).to eq(4)
    expect(report.resolved_links).to eq(3)
    expect(report.broken_links.map(&:href)).to eq(["missing.html"])
    expect(report.broken_links.first.source).to eq("index.html")
    expect(report.cross_document_links).to eq(1)
    expect(report.total_fragments).to eq(2)
    expect(report.resolved_fragments).to eq(2)
    expect(report.broken_fragments).to eq([])
    expect(report.total_intra_fragments).to eq(4)
    expect(report.resolved_intra_fragments).to eq(2)
    expect(report.broken_intra_fragments.map(&:fragment))
      .to eq(["nowhere", "missing-hotspot"])
    expect(report.hotspots).to eq(2)
    expect(report.hotspots_broken.map(&:href)).to eq(["#missing-hotspot"])

    expect(report.inventory.sections).to eq(1)
    expect(report.inventory.index_pages).to eq(1)
    expect(report.inventory.schema_attachments).to eq(1)
    expect(report.inventory.schema_docs).to eq(2)

    expect(report.build_dir_occurrences).to eq(1)
    expect(report.build_dir_pages).to eq(["leak.html"])
    expect(report.asciidoc_leak_occurrences).to eq(1)
    expect(report.asciidoc_leak_pages).to eq(["leak.html"])
    expect(report.keyed_remark_occurrences).to eq(1)
    expect(report.keyed_remark_pages).to eq(["leak.html"])
    expect(report.incomplete_listings).to eq(["schema_docs/doc_broken_schema.html"])
    expect(report.missing_schema_remarks).to eq([])
    expect(report.diagnostics).to eq(
      "Referencing" => { "ISO_56" => 2 },
      "Style" => { "STANDOC_48" => 1 },
    )
    expect(report.page_inventory["index.html"]).to eq(
      "imgs" => 0, "links" => 8
    )
    expect(report.broken_count).to eq(1)
  end

  it "reports missing schema remarks when a schema-doc page omits the remark" do
    write(@site, "schema_docs/doc_demo_schema.html",
          "<html><body><pre><code>END_SCHEMA;</code></pre></body></html>")
    report = described_class.new(@site).verify
    expect(report.missing_schema_remarks).to eq(["demo_schema"])
  end

  it "skips fragment checking with check_fragments: false" do
    report = described_class.new(@site, check_fragments: false).verify
    expect(report.total_fragments).to eq(0)
    expect(report.broken_fragments).to eq([])
    expect(report.total_links).to eq(4)
  end

  it "resolves root-absolute hrefs against the site root" do
    write(@site, "sub/absolute.html", <<~HTML)
      <html><body><a href="/index.html#top">root</a><a href="/missing.html">dead</a></body></html>
    HTML
    report = described_class.new(@site).verify
    expect(report.broken_links.map(&:href)).to include("/missing.html")
    expect(report.broken_links.map(&:href)).not_to include("/index.html#top")
    expect(report.resolved_fragments).to be >= 1
  end

  it "uses the configured forbidden path prefixes instead of the default list" do
    write(@site, "custom.html", "<html><body><p>/opt/build/x adoc</p></body></html>")
    default = described_class.new(@site).verify
    expect(default.build_dir_occurrences).to eq(1)
    custom = described_class.new(@site, forbidden_path_prefixes: ["/opt/"]).verify
    expect(custom.build_dir_occurrences).to eq(1)
    expect(custom.build_dir_pages).to include("custom.html")
    expect(custom.build_dir_pages).not_to include("leak.html")
  end
end

RSpec.describe NextGraph::Delivery::DiagnosticCensus do
  it "counts err.html rows by category and rule and merges sites" do
    Dir.mktmpdir("mxg-census") do |dir|
      html = <<~HTML
        <html><body>
        <h2>Referencing</h2>
        <table><thead><th>Line</th><th>ID</th><th>Error</th></thead><tbody>
        <tr><td>1</td><th>id</th><td>XrefElement</td><td>m</td><td>c</td><td>2</td></tr>
        <tr><td>2</td><th>id</th><td>XrefElement</td><td>m</td><td>c</td><td>2</td></tr>
        </tbody></table>
        </body></html>
      HTML
      File.write(File.join(dir, "a.err.html"), html)
      File.write(File.join(dir, "b.err.html"), html)
      census = described_class.count_site(dir)
      expect(census.census).to eq("Referencing" => { "XrefElement" => 4 })
      expect(census.rule_count("Referencing", "XrefElement")).to eq(4)
      expect(census.rule_count("Referencing", "Other")).to eq(0)
      expect(census.rows).to eq(4)
      expect(census.total("Referencing")).to eq(4)
    end
  end
end
