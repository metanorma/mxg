# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "spec_support"

RSpec.describe "AsyncAPI directive through the plugin pipeline" do
  let(:root) { File.expand_path("../../../..", __dir__) }
  let(:fixtures) { File.expand_path("fixtures", __dir__) }
  let(:docfile) { File.join(fixtures, "document.adoc") }

  let(:source_text) do
    <<~ADOC
      = Service

      == Scope

      [asyncapi,path=simple-asyncapi.yml]
      --
      --

      == After
    ADOC
  end

  it "leaves non-directive text untouched" do
    other = "[graphviz,path=diagram.dot]\n--\n--\n"
    NextGraph::Plugins.with_context(base_dir: fixtures,
                                    docfile: docfile) do
      expect(NextGraph::Plugins.preprocess_source(other, :asciidoc))
        .to eq(other)
    end
  end

  it "ignores non-AsciiDoc formats" do
    NextGraph::Plugins.with_context(base_dir: fixtures,
                                    docfile: docfile) do
      expect(NextGraph::Plugins.preprocess_source(source_text, :markdown))
        .to eq(source_text)
    end
  end

  # spec_helper loads metanorma/document (and with it Asciidoctor), so the
  # unloaded-plugin check runs in a clean child process. This runs without
  # lutaml-asyncapi: text without the directive never touches the gem.
  it "loads the family without loading Asciidoctor" do
    script = <<~RUBY
      require "next_graph/plugins"
      fixtures = #{fixtures.inspect}
      NextGraph::Plugins.with_context(
        base_dir: fixtures, docfile: File.join(fixtures, "document.adoc")
      ) do
        NextGraph::Plugins.preprocess_source("= Plain\\n\\nBody\\n", :asciidoc)
      end
      print defined?(Asciidoctor).inspect
    RUBY

    out, err, status = Open3.capture3(
      RbConfig.ruby, "-Ilib", "-e", script, chdir: root
    )
    expect(status).to be_success, err
    expect(out).to eq("nil")
  end

  context "with lutaml-asyncapi available" do
    before do
      skip AsyncapiSpecSupport::SKIP_REASON unless
        AsyncapiSpecSupport::AVAILABLE
    end

    it "expands the directive through Ceradoc.parse into sections" do
      core = NextGraph::Plugins.with_context(base_dir: fixtures,
                                             docfile: docfile) do
        Ceradoc.parse(source_text, format: :asciidoc)
      end
      titles = Ceradoc::Query.query(core, "section").to_a.map(&:title)
      expect(titles).to include(
        "Account Service", "Channels", "userSignedup", "Operations",
        "sendUserSignedup", "Messages", "After"
      )
    end

    it "runs the Ceradoc.parse smoke with Asciidoctor undefined" do
      script = <<~RUBY
        require "next_graph/plugins"
        require "ceradoc"
        fixtures = #{fixtures.inspect}
        source = <<~ADOC
          = Service

          == Scope

          [asyncapi,path=simple-asyncapi.yml]
          --
          --

          == After
        ADOC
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
      expect(out).to include("ASCIIDOCTOR=nil")
      expect(out).to include("Account Service")
      expect(out).to include("Channels")
      expect(out).to include("After")
    end

    it "keeps no per-document state on the shared plugin instance" do
      plugin = NextGraph::Plugins.plugin("asyncapi")
      expect(plugin).to equal(NextGraph::Plugins.plugin("asyncapi"))

      Dir.mktmpdir do |dir|
        first = File.join(dir, "first")
        second = File.join(dir, "second")
        Dir.mkdir(first)
        Dir.mkdir(second)
        FileUtils.cp(File.join(fixtures, "simple-asyncapi.yml"),
                     File.join(first, "api.yml"))
        File.write(File.join(second, "api.yml"), <<~YAML)
          asyncapi: 3.1.0
          info:
            title: Second Context
        YAML

        first_out = plugin.preprocess_source(
          "[asyncapi,path=api.yml]\n--\n--\n",
          NextGraph::Plugins::Context.new(
            base_dir: first, docfile: File.join(first, "doc.adoc"),
          ),
        )
        second_out = plugin.preprocess_source(
          "[asyncapi,path=api.yml]\n--\n--\n",
          NextGraph::Plugins::Context.new(
            base_dir: second, docfile: File.join(second, "doc.adoc"),
          ),
        )

        expect(first_out).to include("== Channels")
        expect(second_out).to start_with("== Second Context")
        expect(second_out).not_to include("== Channels")
      end
    end
  end
end
