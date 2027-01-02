# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "zip"

RSpec.describe NextGraph::DeliveryCommand do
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

  def build_site(dir)
    write(dir, "index.html", <<~HTML)
      <html><body>
      <a href="part_index.html#intro">intro</a>
      <a href="schema_docs/doc_demo_schema.html">schema</a>
      </body></html>
    HTML
    write(dir, "part_index.html",
          "<html><body><h2 id=\"intro\">Intro</h2></body></html>")
    write(dir, "schema_docs/doc_demo_schema.html", <<~HTML)
      <html><body>
      <p>This schema demonstrates the remark contract.</p>
      <pre><code>END_SCHEMA;</code></pre>
      </body></html>
    HTML
    write(dir, "plain_schemas/demo_schema.exp", <<~EXP)
      SCHEMA demo_schema;
        (*"demo_schema" This schema demonstrates the remark contract.
        *)
        TYPE label = STRING;
        END_TYPE;
      END_SCHEMA;
    EXP
    write(dir, "member_doc.xml.0.html",
          "<html><body><h2 id=\"intro\">Member</h2></body></html>")
  end

  around do |example|
    Dir.mktmpdir("mxg-delivery-cli") do |dir|
      @dir = dir
      @site = File.join(dir, "site")
      FileUtils.mkdir_p(@site)
      build_site(@site)
      example.run
    end
  end

  def expectations_file(content)
    path = File.join(@dir, "expectations.yaml")
    File.write(path, content)
    path
  end

  it "verifies a site and writes the JSON report and summary" do
    report_path = File.join(@dir, "verify.json")

    output, error = run_cli("delivery", "verify", @site, "--out", report_path)

    expect(error).to be_nil
    expect(output).to include("verify: ok")
    expect(output).to include("Links: 2 total, 0 broken; fragments: 1 total, 0 broken")
    report = JSON.parse(File.read(report_path))
    expect(report.keys).to include(
      "total_links", "resolved_links", "broken_links", "total_fragments",
      "resolved_fragments", "broken_fragments", "cross_document_links",
      "total_intra_fragments", "resolved_intra_fragments",
      "broken_intra_fragments", "hotspots", "hotspots_broken",
      "missing_express_pages", "build_dir_pages", "build_dir_occurrences",
      "incomplete_listings", "missing_schema_remarks", "asciidoc_leak_pages",
      "asciidoc_leak_occurrences", "keyed_remark_pages",
      "keyed_remark_occurrences", "page_inventory", "inventory", "diagnostics"
    )
    expect(report["broken_links"]).to eq([])
    expect(report["inventory"]).to eq(
      "sections" => 1, "index_pages" => 1,
      "schema_attachments" => 1, "schema_docs" => 1
    )
    expect(report["diagnostics"]).to eq({})
  end

  it "fails without an expectations manifest when a link is broken" do
    write(@site, "index.html",
          "<html><body><a href=\"missing.html\">dead</a></body></html>")
    output, error = run_cli("delivery", "verify", @site)
    expect(error).to be_a(NextGraph::Delivery::Error)
    expect(error.message).to include("broken links found (1)")
    expect(error.diagnostics.map(&:code)).to include("mxg:delivery/broken-links")
  end

  it "enforces an expectations manifest and emits JSON and SARIF diagnostics" do
    manifest = expectations_file(<<~YAML)
      sections_min: 5
      missing_express_max: 0
      broken_links_max: 0
      incomplete_listings_max: 0
      asciidoc_leaks_max: 0
      keyed_remarks_max: 0
    YAML
    sarif_path = File.join(@dir, "verify.sarif")
    report_path = File.join(@dir, "diagnostics.json")

    output, error = run_cli(
      "delivery", "verify", @site,
      "--expectations", manifest, "--sarif", sarif_path, "--report", report_path
    )

    expect(error).to be_a(NextGraph::Delivery::Error)
    expect(error.message).to include("expectations violated: sections_min: got 1, expected at least 5")
    expect(output).to include("verify:").or include("expectations violated")

    sarif = JSON.parse(File.read(sarif_path))
    expect(sarif["$schema"]).to include("sarif-2.1.0")
    results = sarif["runs"].first["results"]
    expect(results.map { |item| item["ruleId"] })
      .to include("mxg:delivery/expectation-violation")

    diagnostics = JSON.parse(File.read(report_path))
    expect(diagnostics["valid"]).to be(false)
    expect(diagnostics["diagnostics"].first["code"])
      .to eq("mxg:delivery/expectation-violation")
    expect(diagnostics["diagnostics"].first["channel"]).to eq("delivery")
  end

  it "passes when the expectations manifest thresholds hold" do
    manifest = expectations_file(<<~YAML)
      sections_min: 1
      schema_attachments_min: 1
      schema_docs_min: 1
      missing_express_max: 0
      broken_links_max: 0
      incomplete_listings_max: 0
      asciidoc_leaks_max: 0
      keyed_remarks_max: 0
    YAML
    output, error = run_cli("delivery", "verify", @site, "--expectations", manifest)
    expect(error).to be_nil
    expect(output).to include("verify: ok")
  end

  it "skips fragment checking with --no-fragments" do
    write(@site, "index.html",
          "<html><body><a href=\"part_index.html#nowhere\">dead fragment</a></body></html>")
    report_path = File.join(@dir, "no-fragments.json")

    _output, error = run_cli(
      "delivery", "verify", @site, "--no-fragments", "--out", report_path
    )

    expect(error).to be_nil
    report = JSON.parse(File.read(report_path))
    expect(report["total_fragments"]).to eq(0)
    expect(report["broken_fragments"]).to eq([])
  end

  it "prints the verification report JSON with --json" do
    output, error = run_cli("delivery", "verify", @site, "--json")
    expect(error).to be_nil
    report = JSON.parse(output)
    expect(report["total_links"]).to eq(2)
  end

  it "gates on the page inventory baseline" do
    report_path = File.join(@dir, "inventory.json")
    _output, error = run_cli("delivery", "verify", @site, "--out", report_path)
    expect(error).to be_nil
    inventory = JSON.parse(File.read(report_path))["page_inventory"]
    baseline_path = File.join(@dir, "baseline.yml")
    File.write(baseline_path, inventory.to_yaml)

    _output, error = run_cli(
      "delivery", "verify", @site, "--inventory-baseline", baseline_path
    )
    expect(error).to be_nil

    drifted = inventory.dup
    drifted["index.html"] = { "imgs" => 7, "links" => 2 }
    File.write(baseline_path, drifted.to_yaml)
    _output, error = run_cli(
      "delivery", "verify", @site, "--inventory-baseline", baseline_path
    )
    expect(error).to be_a(NextGraph::Delivery::Error)
    expect(error.message).to include("page inventory changed")
  end

  describe "verify-published" do
    it "verifies a published site directory without rebuilding" do
      manifest = expectations_file("sections_min: 1\nbroken_links_max: 0\n")
      output, error = run_cli(
        "delivery", "verify-published", @site, "--expectations", manifest
      )
      expect(error).to be_nil
      expect(output).to include("verify: ok")
    end

    it "verifies a shipped zip artifact (the _site/ prefix)" do
      zip_path = File.join(@dir, "smol.zip")
      Zip::File.open(zip_path, create: true) do |zip|
        Dir.glob(File.join(@site, "**", "*")).select { |path| File.file?(path) }.each do |path|
          relative = path.delete_prefix("#{@site}/")
          zip.get_output_stream("_site/#{relative}") do |stream|
            stream.write(File.read(path))
          end
        end
      end
      manifest = expectations_file(<<~YAML)
        sections_min: 1
        schema_docs_min: 1
        broken_links_max: 0
        missing_express_max: 0
      YAML
      report_path = File.join(@dir, "published.json")

      output, error = run_cli(
        "delivery", "verify-published", zip_path,
        "--expectations", manifest, "--out", report_path
      )

      expect(error).to be_nil
      expect(output).to include("verify: ok")
      report = JSON.parse(File.read(report_path))
      expect(report["inventory"]["sections"]).to eq(1)
    end

    it "fails when the published artifact violates the manifest" do
      manifest = expectations_file("sections_min: 9\n")
      _output, error = run_cli(
        "delivery", "verify-published", @site, "--expectations", manifest
      )
      expect(error).to be_a(NextGraph::Delivery::Error)
      expect(error.message).to include("expectations violated: sections_min")
    end

    it "rejects a missing artifact" do
      _output, error = run_cli(
        "delivery", "verify-published", File.join(@dir, "absent")
      )
      expect(error).to be_a(NextGraph::Delivery::Error)
      expect(error.message).to include("published artifact not found")
    end
  end
end
