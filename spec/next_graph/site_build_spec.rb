# frozen_string_literal: true

require "spec_helper"
require "json"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::SiteBuild do
  let(:root) { Dir.mktmpdir("mxg-site-build") }
  let(:output) { File.join(root, "_site") }

  before do
    FileUtils.mkdir_p(output)
    FileUtils.mkdir_p(File.join(root, "documents"))
    File.write(File.join(root, "collection.yml"), "manifest: {}\n")
    File.write(File.join(root, "documents", "document.adoc"), "= Doc\n")
    File.write(File.join(output, "index.html"), "<html></html>")
  end

  after { FileUtils.remove_entry(root) }

  def site(**options)
    described_class.new(root: root, output_directory: output, **options)
  end

  it "is stale until it records a build" do
    expect(site.current?).to be(false)

    site.record
    expect(site.current?).to be(true)
  end

  it "records the state in _site/.suma-site-build.json" do
    site.record
    expect(site.state_path).to eq(File.join(output, ".suma-site-build.json"))
    expect(File.file?(site.state_path)).to be(true)
  end

  it "is stale when a source changes" do
    site.record
    File.write(File.join(root, "collection.yml"),
               "manifest: {changed: true}\n")

    expect(site.current?).to be(false)
  end

  it "is stale when a recorded output is missing" do
    site.record
    FileUtils.rm_f(File.join(output, "index.html"))

    expect(site.current?).to be(false)
  end

  it "ignores render artifacts and emitted manifests beside the sources" do
    site.record
    File.write(File.join(root, "documents", "document.xml"), "<x/>")
    File.write(File.join(root, "documents", "dummy_index.html"), "<html/>")
    File.write(File.join(root, "documents", "document.asciidoc.log.txt"),
               "log")
    File.write(File.join(root, "documents", "cover.html"), "<html/>")
    File.write(File.join(root, "collection-output.yaml"), "manifest: {}\n")
    File.write(File.join(root, "schemas.yml"), "schemas: {}\n")
    FileUtils.mkdir_p(File.join(root, "relaton"))
    File.write(File.join(root, "relaton", "cache.yaml"), "x: 1\n")

    expect(site.current?).to be(true)
  end

  it "ignores generated trees, the Relaton cache and the build work tree" do
    site = site(exclude: [File.join(root, "build")])
    key = site.key
    %w[schema_docs/demo/doc.html plain_schemas/demo.exp
       .metanorma-collection-cache/a.json .suma-cache/x .relaton/x.yml
       build/targets/x/y.html].each do |relative|
      path = File.join(root, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "generated\n")
    end

    expect(site.key).to eq(key)
  end

  it "keeps the key stable when the render emits files into the tree" do
    site.current?
    File.write(File.join(root, "documents", "armexpg1.svg"), "<svg/>")
    site.record

    expect(described_class.new(root: root, output_directory: output).current?)
      .to be(true)
  end

  it "counts an image that existed before the build as a source" do
    image = File.join(root, "documents", "figure1.svg")
    File.write(image, "<svg/>")
    site.record
    File.write(image, "<svg changed/>")

    expect(described_class.new(root: root, output_directory: output).current?)
      .to be(false)
  end

  it "does not count the bundler install directory as a source" do
    site.record
    gem_yaml = File.join(root, "vendor", "bundle", "ruby", "3.4.0",
                         "gems", "some-gem", "data.yml")
    FileUtils.mkdir_p(File.dirname(gem_yaml))
    File.write(gem_yaml, "locale: tr\n")

    expect(described_class.new(root: root, output_directory: output).key)
      .to eq(site.key)
  end

  it "keeps its own state out of the recorded outputs" do
    site.record
    state = JSON.parse(File.read(site.state_path))

    expect(state["outputs"]).to eq(["index.html"])
    expect(state["key"]).to match(/\A[0-9a-f]{64}\z/)
  end

  it "derives its key from source content" do
    key = site.key
    File.write(File.join(root, "collection.yml"),
               "manifest: {changed: true}\n")
    changed = described_class.new(root: root, output_directory: output).key

    expect(changed).not_to eq(key)
    expect(key).to match(/\A[0-9a-f]{64}\z/)
  end

  it "includes extra inputs in the key" do
    extra = File.join(root, "schemas.yaml")
    File.write(extra, "schemas: {}\n")
    key = described_class.new(root: root, output_directory: output,
                              inputs: [extra]).key
    File.write(extra, "schemas: {changed: true}\n")

    expect(described_class.new(root: root, output_directory: output,
                               inputs: [extra]).key).not_to eq(key)
  end

  it "records and returns the emission summary for a skipped render" do
    emission = { "output" => "site", "routes" => [{ "path" => "/a.html" }] }
    site.record(emission: emission)

    expect(site.state_emission).to eq(emission)
    File.write(File.join(root, "collection.yml"), "changed\n")
    expect(site.state_emission).to be_nil
  end

  describe ".relative_to" do
    let(:builder) do
      described_class.new(root: "/site", output_directory: "/site/_site")
    end

    it "resolves files under the root without the prefix" do
      expect(builder.relative_to("/site/documents/x/y.adoc", "/site"))
        .to eq("documents/x/y.adoc")
    end

    it "resolves files under the output directory" do
      expect(builder.relative_to("/site/_site/a/b.html", "/site/_site"))
        .to eq("a/b.html")
    end

    it "keeps the Pathname semantics for paths outside the base" do
      expect(builder.relative_to("/elsewhere/f.adoc", "/site/_site"))
        .to eq(Pathname.new("/elsewhere/f.adoc")
          .relative_path_from(Pathname.new("/site/_site")).to_s)
    end
  end
end
