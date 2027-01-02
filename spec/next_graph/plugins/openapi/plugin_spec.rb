# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe "OpenAPI directive through the plugin pipeline" do
  let(:root) { File.expand_path("../../../..", __dir__) }
  let(:fixtures) { File.expand_path("fixtures", __dir__) }
  let(:docfile) { File.join(fixtures, "document.adoc") }

  let(:source_text) do
    <<~ADOC
      = Features

      == Scope

      [openapi,path=ogcapi-features-1-oas31.yaml]
      --
      --

      == After
    ADOC
  end

  it "expands the directive through Ceradoc.parse into sections" do
    core = NextGraph::Plugins.with_context(base_dir: fixtures,
                                           docfile: docfile) do
      Ceradoc.parse(source_text, format: :asciidoc)
    end
    titles = Ceradoc::Query.query(core, "section").to_a.map(&:title)
    expect(titles).to include(
      "Building Blocks specified in OGC API - Features - Part 1: Core",
      "Schemas", "collection", "After"
    )
  end

  # spec_helper loads metanorma/document (and with it Asciidoctor), so the
  # unloaded-plugin check runs in a clean child process.
  it "runs the Ceradoc.parse smoke with Asciidoctor undefined" do
    script = <<~RUBY
      require "next_graph/plugins"
      require "ceradoc"
      fixtures = #{fixtures.inspect}
      source = <<~ADOC
        = Features

        == Scope

        [openapi,path=ogcapi-features-1-oas31.yaml]
        --
        --

        == After
      ADOC
      NextGraph::Plugins.with_context(
        base_dir: fixtures, docfile: File.join(fixtures, "document.adoc")
      ) do
        NextGraph::Plugins.preprocess_source(source, :asciidoc)
      end
      print "PREPROCESS_ASCIIDOCTOR=\#{defined?(Asciidoctor).inspect}\\n"
      core = NextGraph::Plugins.with_context(
        base_dir: fixtures, docfile: File.join(fixtures, "document.adoc")
      ) do
        Ceradoc.parse(source, format: :asciidoc)
      end
      titles = Ceradoc::Query.query(core, "section").to_a.map(&:title)
      print "ASCIIDOCTOR=\#{defined?(Asciidoctor).inspect}\\n"
      print "TITLES=\#{titles.join('|')}\\n"
    RUBY

    out, err, status = Open3.capture3(
      RbConfig.ruby, "-Ilib", "-e", script, chdir: root
    )
    expect(status).to be_success, err
    expect(out).to include("PREPROCESS_ASCIIDOCTOR=nil")
    expect(out).to include("ASCIIDOCTOR=nil")
    expect(out).to include(
      "Building Blocks specified in OGC API - Features - Part 1: Core"
    )
    expect(out).to include("Schemas")
    expect(out).to include("After")
  end

  it "ignores non-AsciiDoc formats" do
    NextGraph::Plugins.with_context(base_dir: fixtures,
                                    docfile: docfile) do
      expect(NextGraph::Plugins.preprocess_source(source_text, :markdown))
        .to eq(source_text)
    end
  end

  it "only expands its own directive" do
    other = "[graphviz,path=diagram.dot]\n--\n--\n"
    NextGraph::Plugins.with_context(base_dir: fixtures,
                                    docfile: docfile) do
      expect(NextGraph::Plugins.preprocess_source(other, :asciidoc))
        .to eq(other)
    end
  end

  it "keeps no per-document state on the shared plugin instance" do
    plugin = NextGraph::Plugins.plugin("openapi")
    expect(plugin).to equal(NextGraph::Plugins.plugin("openapi"))

    Dir.mktmpdir do |dir|
      first = File.join(dir, "first")
      second = File.join(dir, "second")
      Dir.mkdir(first)
      Dir.mkdir(second)
      FileUtils.cp(File.join(fixtures, "ogcapi-features-1-oas31.yaml"),
                   File.join(first, "api.yaml"))
      File.write(File.join(second, "api.yaml"), <<~YAML)
        openapi: 3.1.0
        info:
          title: Second Context
      YAML

      first_out = plugin.preprocess_source(
        "[openapi,path=api.yaml]\n--\n--\n",
        NextGraph::Plugins::Context.new(
          base_dir: first, docfile: File.join(first, "doc.adoc"),
        ),
      )
      second_out = plugin.preprocess_source(
        "[openapi,path=api.yaml]\n--\n--\n",
        NextGraph::Plugins::Context.new(
          base_dir: second, docfile: File.join(second, "doc.adoc"),
        ),
      )

      expect(first_out).to include("== Schemas")
      expect(first_out).to include("=== featureCollectionGeoJSON")
      expect(second_out).to start_with("== Second Context")
      expect(second_out).not_to include("=== featureCollectionGeoJSON")
    end
  end
end
