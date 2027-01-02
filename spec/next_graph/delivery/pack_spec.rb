# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::Delivery::Pack do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  around do |example|
    Dir.mktmpdir("mxg-delivery-pack") do |dir|
      @dir = dir
      @repo = File.join(dir, "repo")
      @base = File.join(dir, "srl-build")
      build_fixtures
      example.run
    end
  end

  def build_fixtures
    write(@repo, "documents/iso-10303-43/collection.yml", <<~YAML)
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
          - level: attachments
            docref:
              - fileref: ../../plain_schemas/resources/representation_schema/representation_schema.exp
                identifier: representation_schema.exp
              - fileref: ../../schema_docs/representation_schema/doc_representation_schema.html
                identifier: representation_schema.html
    YAML
    write(@repo, "documents/iso-10303-43/document.adoc",
          "= Representation\n:copyright-year: 2025\n")
    write(@repo, "schemas/resources/representation_schema/representation_schema.exp",
          "SCHEMA representation_schema; END_SCHEMA;\n")

    plan = NextGraph::Delivery::PlanDocument.new(
      version: 1,
      source_collection: "collection-resources.yml",
      build_commit: "abc123",
      build_timestamp: "2026-12-30T00:00:00Z",
      parts_count: 1,
      parts: [
        NextGraph::Delivery::PlanPart.new(
          part_dir: "iso-10303-43",
          source_dir: "documents/iso-10303-43",
          iso_name: "ISO_10303-43_2025",
          doc_id: "10303-43",
          year: "2025",
          doc_hash: "sha256:doc",
          deps_hash: "sha256:deps",
          input_files: ["documents/iso-10303-43/collection.yml"],
          exp_files: ["schemas/resources/representation_schema/representation_schema.exp"],
        ),
      ],
    )
    write(@base, "plan.json", plan.render_json)

    site = File.join(@base, "wt", "iso-10303-43", "_site")
    write(site, "document.xml.0.html", <<~HTML)
      <html><body>
      <h2 id="intro">Intro</h2>
      <a href="./document.xml.1.html#other">next</a>
      <a href="schema_docs/representation_schema/doc_representation_schema.html">schema</a>
      <span class="unresolved-eref" data-bibitemid="express_action_schema.action_ISO_10303-43_2025_ISO_10303-43_2025_s0" data-citeas="action">action</span>
      </body></html>
    HTML
    write(site, "document.xml.1.html",
          "<html><body><h2 id=\"other\">Other</h2></body></html>")
    write(site, "iso10303-43_index.html",
          "<html><body><a href=\"document.xml.0.html\">s0</a></body></html>")
    write(site, "schema_docs/representation_schema/doc_representation_schema.html",
          "<html><body><a href=\"../../plain_schemas/resources/representation_schema/representation_schema.exp\">exp</a></body></html>")
    write(site, "plain_schemas/resources/representation_schema/representation_schema.exp",
          "SCHEMA representation_schema; END_SCHEMA;\n")
  end

  it "normalizes the layout, scans anchors and writes the bundle" do
    result = described_class.new(
      part: "iso-10303-43", srl_build_base: @base, repo_root: @repo
    ).pack

    expect(result.iso_name).to eq("ISO_10303-43_2025")
    bundle_dir = File.join(@base, "parts", "iso-10303-43")
    expect(result.bundle_dir).to eq(bundle_dir)
    iso_dir = File.join(bundle_dir, "site", "ISO_10303-43_2025")
    expect(File.file?(File.join(iso_dir, "ISO_10303-43_2025_section_0.html"))).to be(true)
    expect(File.file?(File.join(iso_dir, "ISO_10303-43_2025_section_1.html"))).to be(true)
    expect(File.file?(File.join(iso_dir, "ISO_10303-43_2025_index.html"))).to be(true)

    section0 = File.read(File.join(iso_dir, "ISO_10303-43_2025_section_0.html"))
    expect(section0).to include("ISO_10303-43_2025_section_1.html#other")
    expect(section0).to include("../schema_docs/representation_schema/doc_representation_schema.html")

    bundle = NextGraph::Delivery::Bundle.from_json(
      File.read(File.join(bundle_dir, "bundle.json"))
    )
    expect(bundle.part_dir).to eq("iso-10303-43")
    expect(bundle.iso_name).to eq("ISO_10303-43_2025")
    expect(bundle.doc_hash).to eq("sha256:doc")
    expect(bundle.sections).to eq(
      ["ISO_10303-43_2025_index.html",
       "ISO_10303-43_2025_section_0.html",
       "ISO_10303-43_2025_section_1.html"]
    )
    expect(bundle.anchors["ISO_10303-43_2025_section_0.html"])
      .to eq(["intro"])
    expect(bundle.schema_docs).to eq(["representation_schema"])
    expect(bundle.plain_schemas).to eq(
      ["resources/representation_schema/representation_schema.exp"]
    )
    expect(bundle.unresolved_xrefs.size).to eq(1)
    xref = bundle.unresolved_xrefs.first
    expect(xref.source_file).to eq("ISO_10303-43_2025_section_0.html")
    expect(xref.bibitemid).to eq("express_action_schema.action_ISO_10303-43_2025_ISO_10303-43_2025_s0")
    expect(xref.schema_ref).to eq("action_schema")
    expect(xref.entity_ref).to eq("action")
    expect(xref.display_text).to eq("action")
    expect(xref.citeas).to eq("action")
    expect(File.file?(File.join(bundle_dir, "site", "schema_docs",
                               "representation_schema",
                               "doc_representation_schema.html"))).to be(true)
    expect(File.file?(File.join(bundle_dir, "site", "plain_schemas",
                               "resources", "representation_schema",
                               "representation_schema.exp"))).to be(true)
  end

  it "raises when the plan is missing or does not carry the part" do
    expect do
      described_class.new(
        part: "iso-10303-43", srl_build_base: File.join(@dir, "empty"),
        repo_root: @repo
      ).pack
    end.to raise_error(NextGraph::Delivery::Error, /Plan not found/)

    expect do
      described_class.new(
        part: "iso-10303-99", srl_build_base: @base, repo_root: @repo
      ).pack
    end.to raise_error(NextGraph::Delivery::Error, /Part 'iso-10303-99' not in plan/)
  end
end
