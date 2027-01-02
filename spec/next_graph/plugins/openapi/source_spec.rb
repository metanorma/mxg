# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::Plugins::Openapi::Source do
  let(:fixtures) { File.expand_path("fixtures", __dir__) }
  let(:fixture) { File.join(fixtures, "ogcapi-features-1-oas31.yaml") }
  let(:docfile) { File.join(fixtures, "document.adoc") }

  def process(text, docfile:, base_dir: nil)
    context = NextGraph::Plugins::Context.new(
      base_dir: base_dir || File.dirname(docfile), docfile: docfile,
    )
    described_class.new(context).process(text)
  end

  it "replaces the directive envelope with the rendered sections" do
    adoc = process(<<~ADOC, docfile: docfile)
      = Features

      == Scope

      [openapi,path=ogcapi-features-1-oas31.yaml]
      --
      --

      == After

      Closing.
    ADOC

    expect(adoc).to start_with("= Features\n\n== Scope\n\n== Building Blocks")
    expect(adoc).to include("== Schemas")
    expect(adoc).to include("=== featureCollectionGeoJSON")
    expect(adoc).to include(".Properties of collection")
    expect(adoc).to end_with("== After\n\nClosing.\n")
    expect(adoc).not_to include("[openapi")
  end

  it "accepts a quoted path and attribute lists around the path" do
    quoted = process(
      "[openapi,path=\"ogcapi-features-1-oas31.yaml\"]\n--\n--\n",
      docfile: docfile,
    )
    expect(quoted).to include("== Schemas")

    with_attrs = process(
      "[openapi,role=api,path=ogcapi-features-1-oas31.yaml]\n--\n--\n",
      docfile: docfile,
    )
    expect(with_attrs).to include("== Schemas")
  end

  it "resolves a quoted path containing spaces" do
    Dir.mktmpdir do |dir|
      FileUtils.cp(fixture, File.join(dir, "api spec.yaml"))
      adoc = process("[openapi,path=\"api spec.yaml\"]\n--\n--\n",
                     docfile: File.join(dir, "document.adoc"))
      expect(adoc).to include("== Schemas")
    end
  end

  it "skips blank lines before the opening -- envelope" do
    adoc = process(
      "[openapi,path=ogcapi-features-1-oas31.yaml]\n\n\n--\n--\n",
      docfile: docfile,
    )
    expect(adoc).to include("== Schemas")
  end

  it "treats the closing -- as optional" do
    adoc = process("[openapi,path=ogcapi-features-1-oas31.yaml]\n--\n",
                   docfile: docfile)
    expect(adoc).to include("== Schemas")
  end

  it "raises when the opening -- envelope is missing" do
    expect do
      process("[openapi,path=ogcapi-features-1-oas31.yaml]\n",
              docfile: docfile)
    end.to raise_error(ArgumentError, /openapi block needs a -- -- envelope/)
  end

  it "raises when the directive has no path attribute" do
    expect do
      process("[openapi]\n--\n--\n", docfile: docfile)
    end.to raise_error(ArgumentError, /openapi block needs a path/)
  end

  it "splices every directive in a document" do
    adoc = process(<<~ADOC, docfile: docfile)
      [openapi,path=ogcapi-features-1-oas31.yaml]
      --
      --

      Between.

      [openapi,path=ogcapi-features-1-oas31.yaml]
      --
      --
    ADOC

    expect(adoc.scan("== Schemas").length).to eq(2)
    expect(adoc).to include("Between.")
  end

  it "leaves text without the directive unchanged" do
    source = "= Plain\n\n== Scope\n\nNo API here.\n"
    expect(process(source, docfile: docfile)).to eq(source)

    bare = "= Plain\n\nNo trailing newline"
    expect(process(bare, docfile: docfile)).to eq(bare)

    other = "[opencv,path=x.yaml]\n--\n--\n"
    expect(process(other, docfile: docfile)).to eq(other)
  end

  it "anchors relative paths at the docfile directory" do
    Dir.mktmpdir do |dir|
      sub = File.join(dir, "apis")
      Dir.mkdir(sub)
      FileUtils.cp(fixture, File.join(sub, "api.yaml"))
      adoc = process("[openapi,path=api.yaml]\n--\n--\n",
                     docfile: File.join(sub, "document.adoc"),
                     base_dir: dir)
      expect(adoc).to include("== Schemas")
    end
  end

  it "falls back to the context base directory with no docfile" do
    Dir.mktmpdir do |dir|
      FileUtils.cp(fixture, File.join(dir, "api.yaml"))
      context = NextGraph::Plugins::Context.new(base_dir: dir)
      adoc = described_class.new(context)
        .process("[openapi,path=api.yaml]\n--\n--\n")
      expect(adoc).to include("== Schemas")
    end
  end
end
