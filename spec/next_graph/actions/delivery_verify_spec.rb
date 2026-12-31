# frozen_string_literal: true

require "json"
require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::DeliveryVerify do
  around do |example|
    Dir.mktmpdir("mxg-delivery-action") do |dir|
      @dir = dir
      @site = File.join(dir, "site")
      FileUtils.mkdir_p(File.join(@site, "schema_docs"))
      File.write(File.join(@site, "index.html"), <<~HTML)
        <html><body>
        <a href="part_index.html#intro">intro</a>
        <a href="schema_docs/doc_demo_schema.html">schema</a>
        </body></html>
      HTML
      File.write(File.join(@site, "part_index.html"),
                 "<html><body><h2 id=\"intro\">Intro</h2></body></html>")
      File.write(File.join(@site, "schema_docs", "doc_demo_schema.html"), <<~HTML)
        <html><body>
        <p>This schema demonstrates the remark contract.</p>
        <pre><code>END_SCHEMA;</code></pre>
        </body></html>
      HTML
      FileUtils.mkdir_p(File.join(@site, "plain_schemas"))
      File.write(File.join(@site, "plain_schemas", "demo_schema.exp"), <<~EXP)
        SCHEMA demo_schema;
          (*"demo_schema" This schema demonstrates the remark contract.
          *)
          TYPE label = STRING;
          END_TYPE;
        END_SCHEMA;
      EXP
      example.run
    end
  end

  def call_action(args = {}, site: @site, site_kind: "metanorma:site-static@1")
    input = File.join(@dir, "input.yml")
    File.write(input, <<~YAML)
      schema_version: "1"
      id: delivery-action
      data_sources: []
    YAML
    loader = NextGraph::GraphConfigLoader.new([input])
    processor = loader.processors["delivery"]
    method = processor.method("verify")
    process = NextGraph::GraphProcess.new(
      id: "verify", processor: processor, method: method,
      input: NextGraph::GraphRecord.from("site" => "site-target"),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: "verify-report",
    )
    workspace = NextGraph::GraphWorkspace.new(
      sample: @dir, source_root: @dir, out_root: @dir,
    )
    site_model = NextGraph::GraphModel.new(
      id: "site-target", kind: site_kind, root: site,
    )
    ports = NextGraph::GraphPortValues.new("site" => site_model)
    method.action.new(process, ports, workspace).call
  end

  it "verifies the site and writes the report JSON" do
    model = call_action

    expect(model.kind).to eq("metanorma:delivery-verify@1")
    expect(model.content).to be_a(NextGraph::Delivery::VerifyReport)
    expect(model.content.total_links).to eq(2)
    expect(File.file?(model.path)).to be(true)
    report = JSON.parse(File.read(model.path))
    expect(report["inventory"]["schema_docs"]).to eq(1)
    expect(report["inventory"]["sections"]).to eq(0)
    expect(report["broken_links"]).to eq([])
  end

  it "enforces an expectations manifest and fails with typed diagnostics" do
    manifest = File.join(@dir, "expectations.yaml")
    File.write(manifest, "sections_min: 5\nbroken_links_max: 0\n")
    out = File.join(@dir, "verify.json")

    error = nil
    begin
      call_action({ "expectations" => manifest, "out" => out })
    rescue NextGraph::GraphActionError => e
      error = e
    end

    expect(error).to be_a(NextGraph::GraphActionError)
    expect(error.message).to include("sections_min: got 0, expected at least 5")
    expect(error.diagnostics.map(&:code))
      .to eq(["mxg:delivery/expectation-violation"])
    expect(File.file?(out)).to be(true)
  end

  it "writes a SARIF diagnostics report" do
    manifest = File.join(@dir, "expectations.yaml")
    File.write(manifest, "sections_min: 5\n")
    sarif = File.join(@dir, "verify.sarif")
    expect do
      call_action({ "expectations" => manifest, "sarif" => sarif })
    end.to raise_error(NextGraph::GraphActionError)
    document = JSON.parse(File.read(sarif))
    expect(document["version"]).to eq("2.1.0")
    expect(document["runs"].first["results"].first["ruleId"])
      .to eq("mxg:delivery/expectation-violation")
  end

  it "raises when the site model carries no directory" do
    expect do
      call_action(site: File.join(@dir, "missing-site"))
    end.to raise_error(NextGraph::GraphActionError, /has no site directory/)
  end
end
