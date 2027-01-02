# frozen_string_literal: true

require "spec_helper"
require "ceradoc"
require "json"
require "open3"
require "rbconfig"

RSpec.describe "Datastruct plugin" do
  let(:root) { File.expand_path("../../../..", __dir__) }
  let(:fixtures) { File.expand_path("fixtures", __dir__) }
  let(:docfile) { File.join(fixtures, "document.adoc") }
  let(:plugin) { NextGraph::Plugins.plugin("datastruct") }

  let(:source_text) do
    <<~ADOC
      = Brochure

      == Menu

      [yaml2text,data.yaml,data]
      ----
      === {data.name}

      {data.desc}
      ----
    ADOC
  end

  it "stays registered among every plugin family" do
    expect(NextGraph::Plugins.plugins.map(&:name))
      .to eq(NextGraph::Plugins::FAMILIES)
    expect(plugin).to be_a(NextGraph::Plugins::Datastruct)
    expect(plugin.name).to eq("datastruct")
    expect(plugin.provides_processor?("datastruct")).to be(true)
  end

  describe "document pipeline" do
    it "expands structured-text directives through Ceradoc.parse" do
      core = NextGraph::Plugins.with_context(base_dir: fixtures,
                                             docfile: docfile) do
        Ceradoc.parse(source_text, format: :asciidoc)
      end
      titles = Ceradoc::Query.query(core, "section").to_a.map(&:title)
      expect(titles).to eq(["Menu", "spaghetti"])
    end

    # spec_helper loads metanorma/document (and with it Asciidoctor), so the
    # unloaded-Asciidoctor smoke runs in a clean child process.
    it "runs the Ceradoc.parse smoke with Asciidoctor undefined" do
      script = <<~RUBY
        require "next_graph/plugins"
        require "ceradoc"
        fixtures = #{fixtures.inspect}
        source = <<~ADOC
          = Brochure

          == Menu

          [yaml2text,data.yaml,data]
          ----
          === {data.name}

          {data.desc}
          ----
        ADOC
        preprocessed = NextGraph::Plugins.with_context(
          base_dir: fixtures, docfile: File.join(fixtures, "document.adoc")
        ) { NextGraph::Plugins.preprocess_source(source, :asciidoc) }
        print "PREPROCESS_ASCIIDOCTOR=\#{defined?(Asciidoctor).inspect}\\n"
        print "PREPROCESSED=\#{preprocessed.inspect}\\n"
        core = NextGraph::Plugins.with_context(
          base_dir: fixtures, docfile: File.join(fixtures, "document.adoc")
        ) { Ceradoc.parse(source, format: :asciidoc) }
        titles = Ceradoc::Query.query(core, "section").to_a.map(&:title)
        plugin = NextGraph::Plugins.plugin("datastruct")
        api = plugin.render_data(
          data: {"items" => {"a" => "alpha", "b" => "beta"}, "name" => "spaghetti"},
          template: "{% keyiterator items, item %}{{ item }}={{ items[item] }};{% endkeyiterator %}{{ items | values | join: ',' }}",
        )
        nested = plugin.render_data(
          data: {"name" => "spaghetti"},
          template: '{% assign nested = "nested.yaml" | load_file %}{{ nested.shape }}',
          base_dir: fixtures,
        )
        print "API=\#{api}\\n"
        print "NESTED=\#{nested}\\n"
        print "ASCIIDOCTOR=\#{defined?(Asciidoctor).inspect}\\n"
        print "TITLES=\#{titles.join('|')}\\n"
        print "FAMILIES=\#{NextGraph::Plugins.plugins.map(&:name).join(',')}\\n"
        legacy = $LOADED_FEATURES.grep(/metanorma-plugin-datastruct|metanorma\\/plugin\\/datastruct/)
        print "LEGACY=\#{legacy.inspect}\\n"
      RUBY

      out, err, status = Open3.capture3(
        RbConfig.ruby, "-Ilib", "-e", script, chdir: root
      )
      expect(status).to be_success, err
      expect(out).to include("PREPROCESS_ASCIIDOCTOR=nil")
      expect(out).to include(
        'PREPROCESSED="= Brochure\\n\\n== Menu\\n\\n=== spaghetti' \
        '\\n\\nwheat noodles\\n"'
      )
      expect(out).to include("ASCIIDOCTOR=nil")
      expect(out).to include("API=a=alpha;b=beta;alpha,beta")
      expect(out).to include("NESTED=circle")
      expect(out).to include("TITLES=Menu|spaghetti")
      expect(out).to include(
        "FAMILIES=lutaml,datastruct,openapi,asyncapi,glossarist,plantuml,etassia"
      )
      expect(out).to include("LEGACY=[]")
    end

    it "leaves source without directives unchanged" do
      NextGraph::Plugins.with_context(base_dir: fixtures,
                                      docfile: docfile) do
        expect(NextGraph::Plugins.preprocess_source("= Title\n\nBody\n",
                                                     :asciidoc))
          .to eq("= Title\n\nBody\n")
      end
    end

    it "ignores non-AsciiDoc formats" do
      NextGraph::Plugins.with_context(base_dir: fixtures,
                                      docfile: docfile) do
        expect(NextGraph::Plugins.preprocess_source(source_text, :markdown))
          .to eq(source_text)
      end
    end

    it "shares document state across parses in one context" do
      attributes = {}
      expanded = NextGraph::Plugins.with_context(
        base_dir: fixtures, docfile: docfile, attributes: attributes
      ) do
        NextGraph::Plugins.preprocess_source(
          "[[abc]]\n----\n- lorem\n- ipsum\n----\n", :asciidoc
        )
        NextGraph::Plugins.preprocess_source(
          "[yaml2text,#abc,data]\n----\n{data.size}\n----\n", :asciidoc
        )
      end
      expect(expanded).to eq("2\n")
      document = attributes.dig("plugin.datastruct", "document")
      expect(document).to be_a(
        NextGraph::Plugins::Datastruct::Document,
      )
      expect(document.attributes["source_blocks"]["abc"])
        .to eq("- lorem\n- ipsum")
    end
  end

  describe "public Liquid API" do
    it "renders hash data through a template" do
      expect(
        plugin.render_data(data: { "name" => "spaghetti" },
                           template: "Name: {{ name }}", format: "adoc"),
      ).to eq("Name: spaghetti")
    end

    it "renders GraphRecord data as the Liquid root" do
      record = NextGraph::GraphRecord.from(
        "title" => "A", "items" => ["x", "y"],
      )
      text = plugin.render_data(
        data: record,
        template: "{{ title }}:{% for item in items %}{{ item }}{% endfor %}",
      )
      expect(text).to eq("A:xy")
    end

    it "renders through the plugin's custom Liquid tags and filters" do
      data = { "items" => { "a" => "alpha", "b" => "beta" },
               "name" => "spaghetti" }
      expect(
        plugin.render_data(
          data: data,
          template: "{% keyiterator items, item %}" \
                    "{{ item }}={{ items[item] }};{% endkeyiterator %}",
        ),
      ).to eq("a=alpha;b=beta;")
      expect(
        plugin.render_data(
          data: data,
          template: "{% assign vals = items | values %}" \
                    "{{ vals | join: ',' }}",
        ),
      ).to eq("alpha,beta")
      expect(
        plugin.render_data(
          data: data,
          template: '{{ name | replace_regex: "pag", "PAG" }}',
        ),
      ).to eq("sPAGhetti")
    end

    it "renders data without a template as pretty JSON" do
      data = { "title" => "A", "value" => 1 }
      expect(plugin.render_data(data: data)).to eq(JSON.pretty_generate(data))

      record = NextGraph::GraphRecord.from("title" => "A", "value" => 1)
      expect(JSON.parse(plugin.render_data(data: record, format: "adoc")))
        .to eq("title" => "A", "value" => 1)
    end

    it "exposes array and scalar data under the data variable" do
      expect(plugin.render_data(data: [1, 2], template: "{{ data[0] }}"))
        .to eq("1")
      expect(plugin.render_data(data: "lorem", template: "{{ data }}"))
        .to eq("lorem")
    end

    it "resolves template file references against base_dir" do
      data = { "name" => "spaghetti" }
      expect(
        plugin.render_data(
          data: data,
          template: '{% assign nested = "nested.yaml" | load_file %}' \
                    "{{ nested.shape }}",
          base_dir: fixtures,
        ),
      ).to eq("circle")
      expect(
        plugin.render_data(
          data: { "data" => data },
          template: "{% include 'templates/part' %}",
          base_dir: fixtures,
        ),
      ).to include("Included spaghetti")
    end

    it "resolves template file references against the active context" do
      text = NextGraph::Plugins.with_context(
        base_dir: fixtures, docfile: docfile
      ) do
        plugin.render_data(
          data: {},
          template: '{% assign nested = "nested.yaml" | load_file %}' \
                    "{{ nested.color }}",
        )
      end
      expect(text).to eq("red")
    end

    it "renders a template against a document context" do
      document = NextGraph::Plugins::Datastruct::Document.new(
        base_dir: fixtures, docfile: docfile,
      )
      text = plugin.render_template(
        document, "Name: {{ data.name }}",
        "data" => { "name" => "spaghetti" },
      )
      expect(text).to eq("Name: spaghetti")
    end

    it "renders a template against a plugin context" do
      context = NextGraph::Plugins::Context.new(
        base_dir: fixtures, docfile: docfile,
      )
      text = plugin.render_template(
        context,
        '{% assign nested = "nested.yaml" | load_file %}{{ nested.color }}',
        {},
      )
      expect(text).to eq("red")
    end

    it "warns on Liquid render errors through the document logger" do
      document = NextGraph::Plugins::Datastruct::Document.new(
        base_dir: fixtures,
      )
      expect do
        expect(
          plugin.render_template(document, "{{ missing.name }}",
                                 { "other" => 1 }),
        ).to eq("")
      end.to output(/Liquid render error/).to_stderr
    end
  end
end
