# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::Delivery::Plan do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def build_repo(repo)
    write(repo, "collection-resources.yml", <<~YAML)
      manifest:
        docref:
          - file: documents/iso-10303-43/collection.yml
          - file: documents/iso-10303-44/collection.yml
          - file: documents/not-there/collection.yml
    YAML
    write(repo, "documents/iso-10303-43/collection.yml", <<~YAML)
      bibdata:
        docid:
          type: iso
          id: 10303-43
        copyright:
          from: 2021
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
    YAML
    write(repo, "documents/iso-10303-43/document.adoc", <<~ADOC)
      = Representation
      :copyright-year: 2025
      body text
    ADOC
    write(repo, "documents/iso-10303-43/cover.html", "<html></html>")
    write(repo, "documents/iso-10303-43/sections/scope.adoc", "== Scope\n")
    write(repo, "schemas/resources/representation_schema/representation_schema.exp",
          "SCHEMA representation_schema; END_SCHEMA;\n")

    write(repo, "documents/iso-10303-44/collection.yml", <<~YAML)
      bibdata:
        docid:
          type: iso
          id: 10303-44
        copyright:
          from: 2022
      manifest:
        level: collection
        docref:
          - level: document
            docref:
              - fileref: document.adoc
                identifier: iso10303-44
    YAML
    write(repo, "documents/iso-10303-44/document.adoc", "= Product structure\n")
  end

  around do |example|
    Dir.mktmpdir("mxg-delivery-plan") do |dir|
      @dir = dir
      @repo = File.join(dir, "repo")
      FileUtils.mkdir_p(@repo)
      build_repo(@repo)
      example.run
    end
  end

  it "enumerates the parts with identity, inventory and content hashes" do
    out = File.join(@dir, "plan.json")
    plan = described_class.new(repo_root: @repo, out: out).generate

    expect(plan.parts_count).to eq(2)
    expect(plan.source_collection).to eq("collection-resources.yml")
    part = plan.part("iso-10303-43")
    expect(part.iso_name).to eq("ISO_10303-43_2025")
    expect(part.doc_id).to eq("10303-43")
    expect(part.year).to eq("2025")
    expect(part.source_dir).to eq("documents/iso-10303-43")
    expect(part.doc_hash).to start_with("sha256:")
    expect(part.deps_hash).to start_with("sha256:")
    expect(part.input_files).to include(
      "documents/iso-10303-43/collection.yml",
      "documents/iso-10303-43/document.adoc",
      "documents/iso-10303-43/sections/scope.adoc",
      "documents/iso-10303-43/cover.html",
      "schemas/resources/representation_schema/representation_schema.exp"
    )
    expect(part.exp_files).to eq(
      ["schemas/resources/representation_schema/representation_schema.exp"]
    )

    second = plan.part("iso-10303-44")
    expect(second.iso_name).to eq("ISO_10303-44_2022")
    expect(second.year).to eq("2022")

    document = JSON.parse(File.read(out))
    expect(document["version"]).to eq(1)
    expect(document["parts_count"]).to eq(2)
    expect(document["parts"].map { |entry| entry["part_dir"] })
      .to eq(["iso-10303-43", "iso-10303-44"])
    expect(document["parts"].first.keys).to include(
      "part_dir", "source_dir", "iso_name", "doc_id", "year", "doc_hash",
      "deps_hash", "input_files", "exp_files"
    )
  end

  it "derives identity from the bibdata docid and the copyright year" do
    identity = described_class.identity(File.join(@repo, "documents/iso-10303-44"))
    expect(identity.doc_id).to eq("10303-44")
    expect(identity.docid_type).to eq("iso")
    expect(identity.year).to eq("2022")
  end

  it "refuses a collection manifest with no docrefs" do
    repo = File.join(@dir, "empty")
    write(repo, "collection-resources.yml", "manifest:\n  docref: []\n")
    expect do
      described_class.new(repo_root: repo, out: File.join(@dir, "p.json")).generate
    end.to raise_error(NextGraph::Delivery::Error, /No manifest\.docref/)
  end
end
