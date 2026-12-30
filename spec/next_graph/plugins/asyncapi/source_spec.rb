# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"
require_relative "spec_support"

RSpec.describe NextGraph::Plugins::Asyncapi::Source do
  let(:fixtures) { File.expand_path("fixtures", __dir__) }
  let(:simple) { File.join(fixtures, "simple-asyncapi.yml") }
  let(:corpus_2x) { File.join(fixtures, "asyncapi-corpus-2x.yaml") }
  let(:docfile) { File.join(fixtures, "document.adoc") }

  def process(text, docfile:, base_dir: nil)
    context = NextGraph::Plugins::Context.new(
      base_dir: base_dir || File.dirname(docfile), docfile: docfile,
    )
    described_class.new(context).process(text)
  end

  it "leaves text without the directive unchanged" do
    source = "= Plain\n\n== Scope\n\nNo API here.\n"
    expect(process(source, docfile: docfile)).to eq(source)

    bare = "= Plain\n\nNo trailing newline"
    expect(process(bare, docfile: docfile)).to eq(bare)

    other = "[graphviz,path=x.yml]\n--\n--\n"
    expect(process(other, docfile: docfile)).to eq(other)
  end

  it "raises when the opening -- envelope is missing" do
    expect do
      process("[asyncapi,path=simple-asyncapi.yml]\n", docfile: docfile)
    end.to raise_error(ArgumentError, /asyncapi block needs a -- -- envelope/)
  end

  it "raises when the directive has no path attribute" do
    expect do
      process("[asyncapi]\n--\n--\n", docfile: docfile)
    end.to raise_error(ArgumentError, /asyncapi block needs a path/)
  end

  context "with lutaml-asyncapi available" do
    before do
      skip AsyncapiSpecSupport::SKIP_REASON unless
        AsyncapiSpecSupport::AVAILABLE
    end

    it "replaces the directive envelope with the rendered sections" do
      adoc = process(<<~ADOC, docfile: docfile)
        = Service

        == Scope

        [asyncapi,path=simple-asyncapi.yml]
        --
        --

        == After

        Closing.
      ADOC

      expect(adoc).to start_with("= Service\n\n== Scope\n\n== Account Service")
      expect(adoc).to include("AsyncAPI version: 3.1.0")
      expect(adoc).to include("== Channels")
      expect(adoc).to include("=== userSignedup")
      expect(adoc).to include("Address: `user/signedup`")
      expect(adoc).to include("== Operations")
      expect(adoc).to include("=== sendUserSignedup")
      expect(adoc).to include("Action: `send`")
      expect(adoc).to include("== Messages")
      expect(adoc).to end_with("== After\n\nClosing.\n")
      expect(adoc).not_to include("[asyncapi")
    end

    it "renders 2.x publish/subscribe operations as operations" do
      adoc = process("[asyncapi,path=asyncapi-corpus-2x.yaml]\n--\n--\n",
                     docfile: docfile)
      expect(adoc).to include("== Operations")
      expect(adoc).to include("=== systems/{systemId}/events publish")
      expect(adoc).to include("=== systems/{systemId}/events subscribe")
    end

    it "accepts a quoted path and attribute lists around the path" do
      quoted = process(
        "[asyncapi,path=\"simple-asyncapi.yml\"]\n--\n--\n",
        docfile: docfile,
      )
      expect(quoted).to include("== Channels")

      with_attrs = process(
        "[asyncapi,role=api,path=simple-asyncapi.yml]\n--\n--\n",
        docfile: docfile,
      )
      expect(with_attrs).to include("== Channels")
    end

    it "resolves a quoted path containing spaces" do
      Dir.mktmpdir do |dir|
        FileUtils.cp(simple, File.join(dir, "api spec.yml"))
        adoc = process("[asyncapi,path=\"api spec.yml\"]\n--\n--\n",
                       docfile: File.join(dir, "document.adoc"))
        expect(adoc).to include("== Channels")
      end
    end

    it "skips blank lines before the opening -- envelope" do
      adoc = process("[asyncapi,path=simple-asyncapi.yml]\n\n\n--\n--\n",
                     docfile: docfile)
      expect(adoc).to include("== Channels")
    end

    it "treats the closing -- as optional" do
      adoc = process("[asyncapi,path=simple-asyncapi.yml]\n--\n",
                     docfile: docfile)
      expect(adoc).to include("== Channels")
    end

    it "splices every directive in a document" do
      adoc = process(<<~ADOC, docfile: docfile)
        [asyncapi,path=simple-asyncapi.yml]
        --
        --

        Between.

        [asyncapi,path=simple-asyncapi.yml]
        --
        --
      ADOC

      expect(adoc.scan("== Channels").length).to eq(2)
      expect(adoc).to include("Between.")
    end

    it "anchors relative paths at the docfile directory" do
      Dir.mktmpdir do |dir|
        sub = File.join(dir, "apis")
        Dir.mkdir(sub)
        FileUtils.cp(corpus_2x, File.join(sub, "api.yaml"))
        adoc = process("[asyncapi,path=api.yaml]\n--\n--\n",
                       docfile: File.join(sub, "document.adoc"),
                       base_dir: dir)
        expect(adoc).to include("== Operations")
      end
    end

    it "falls back to the context base directory with no docfile" do
      Dir.mktmpdir do |dir|
        FileUtils.cp(simple, File.join(dir, "api.yml"))
        context = NextGraph::Plugins::Context.new(base_dir: dir)
        adoc = described_class.new(context)
          .process("[asyncapi,path=api.yml]\n--\n--\n")
        expect(adoc).to include("== Channels")
      end
    end
  end
end
