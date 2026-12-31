# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe "mxg delivery stitcher commands" do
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

  around do |example|
    Dir.mktmpdir("mxg-delivery-stitch-cli") do |dir|
      @dir = dir
      example.run
    end
  end

  it "runs plan and stitch through the CLI" do
    repo = File.join(@dir, "repo")
    write(repo, "collection-resources.yml", <<~YAML)
      manifest:
        docref:
          - file: documents/iso-10303-43/collection.yml
    YAML
    write(repo, "documents/iso-10303-43/collection.yml", <<~YAML)
      bibdata:
        docid:
          type: iso
          id: 10303-43
        copyright:
          from: 2025
      manifest:
        level: collection
        docref:
          - level: document
            docref:
              - fileref: document.adoc
                identifier: iso10303-43
    YAML
    write(repo, "documents/iso-10303-43/document.adoc",
          "= Representation\n:copyright-year: 2025\n")
    plan_path = File.join(@dir, "plan.json")

    output, error = run_cli(
      "delivery", "plan", "--repo-root", repo, "--out", plan_path
    )
    expect(error).to be_nil
    expect(output).to include("Planned 1 parts from collection-resources.yml")
    plan = JSON.parse(File.read(plan_path))
    expect(plan["parts"].first["iso_name"]).to eq("ISO_10303-43_2025")

    bundles = File.join(@dir, "parts")
    bundle = NextGraph::Delivery::Bundle.new(
      version: 1, part_dir: "iso-10303-43", iso_name: "ISO_10303-43_2025",
      doc_id: "10303-43", year: "2025",
      sections: ["ISO_10303-43_2025_index.html"],
      anchors: {}, unresolved_xrefs: [], errors: {},
    )
    write(bundles, "iso-10303-43/bundle.json", bundle.render_json)
    write(bundles, "iso-10303-43/site/ISO_10303-43_2025/ISO_10303-43_2025_index.html",
          "<html><body>index</body></html>")
    out = File.join(@dir, "merged", "_site")

    output, error = run_cli(
      "delivery", "stitch", bundles, "--plan", plan_path, "--out", out
    )
    expect(error).to be_nil
    expect(output).to include("Stitched 1 into")
    expect(File.file?(File.join(out, "index.html"))).to be(true)
  end

  it "runs resolve-fragments, bind-svgmaps and frame-nav through the CLI" do
    site = File.join(@dir, "site")
    write(site, "a.html",
          "<html><body><span id=\"target\">t</span><a href=\"#target\">l</a></body></html>")
    write(site, "b.html", "<html><body><a href=\"#target\">l</a></body></html>")

    output, error = run_cli("delivery", "resolve-fragments", site)
    expect(error).to be_nil
    expect(output).to include("Fragments:")

    docs = File.join(@dir, "schema_docs")
    write(docs, "alpha/doc_alpha.html",
          "<html><body><div id=\"fig\"><svg><a href=\"1\">h</a></svg></div></body></html>")
    write(docs, "alpha/doc_alpha.presentation.xml",
          "<root><svgmap><figure anchor=\"fig\"/>" \
          "<target href=\"1\"><eref bibitemid=\"express_beta.entity\"/></target>" \
          "</svgmap></root>")
    write(docs, "beta/doc_beta.html",
          "<html><body><span id=\"beta.entity\">e</span></body></html>")

    output, error = run_cli("delivery", "bind-svgmaps", docs)
    expect(error).to be_nil
    expect(output).to include("1 hotspots bound")

    frame_site = File.join(@dir, "frame")
    write(frame_site, "index.html",
          "<html><head></head><body><nav><a href=\"x_index.html\">x</a></nav></body></html>")
    write(frame_site, "x_index.html", "<html><body>index</body></html>")
    output, error = run_cli("delivery", "frame-nav", frame_site)
    expect(error).to be_nil
    expect(output).to include("Frame navigation applied")
    expect(File.read(File.join(frame_site, "index.html")))
      .to include("window.self===window.top")
  end

  it "publishes through the CLI and refuses a protected branch" do
    site = File.join(@dir, "site")
    write(site, "index.html", "<html><body>site</body></html>")
    write(site, "build-info.json", "{\"build_result\":\"SUCCESSFUL\"}\n")
    origin = File.join(@dir, "origin.git")
    ci = File.join(@dir, "ci")
    system("git", "init", "--bare", "--quiet", origin)
    system("git", "clone", "--quiet", origin, ci)
    system("git", "-C", ci, "config", "user.email", "publisher@example.test")
    system("git", "-C", ci, "config", "user.name", "Publisher Test")

    output, error = run_cli(
      "delivery", "publish", site, ci, "--branch", "site-branch"
    )
    expect(error).to be_nil
    expect(output).to include("Published site-branch @")

    _output, error = run_cli(
      "delivery", "publish", site, ci, "--branch", "main"
    )
    expect(error).to be_a(NextGraph::Delivery::Error)
    expect(error.message).to include("protected branch")
  end
end
