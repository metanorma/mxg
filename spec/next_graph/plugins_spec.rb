# frozen_string_literal: true

require "spec_helper"
require "ceradoc"

RSpec.describe NextGraph::Plugins do
  let(:context_class) { NextGraph::Plugins::Context }

  it "declares every plugin family in registry order" do
    expect(described_class::FAMILIES).to eq(
      %w[lutaml datastruct openapi asyncapi glossarist plantuml etassia],
    )
    expect(described_class.plugins.map(&:name)).to eq(described_class::FAMILIES)
  end

  it "resolves a family class without registering load-time hooks" do
    plugin = described_class.plugin("lutaml")
    expect(plugin).to be_a(NextGraph::Plugins::Lutaml)
    expect(plugin.name).to eq("lutaml")
    expect(plugin.provides_processor?("lutaml")).to be(true)
    expect(plugin.provides_processor?("metanorma")).to be(false)
    expect(described_class.registry.for_processor("lutaml")).to equal(plugin)
  end

  it "returns nil for an unknown family and raises when resolving its class" do
    expect(described_class.plugin("unknown")).to be_nil
    expect { described_class.family_class("unknown") }
      .to raise_error(ArgumentError, /unknown plugin family/)
  end

  describe NextGraph::Plugins::Context do
    it "sets the current context for the block and restores it afterwards" do
      expect(described_class.current).to be_nil
      yielded = nil
      NextGraph::Plugins.with_context(base_dir: "/tmp/doc", docfile: "/tmp/doc/main.adoc") do |ctx|
        yielded = ctx
        expect(described_class.current).to equal(ctx)
        expect(ctx.base_dir).to eq("/tmp/doc")
        expect(ctx.docfile).to eq("/tmp/doc/main.adoc")
        expect(ctx.attributes["docfile"]).to eq("/tmp/doc/main.adoc")
      end
      expect(yielded).to be_a(context_class)
      expect(described_class.current).to be_nil
    end

    it "restores the previous context when a nested block raises" do
      outer = nil
      NextGraph::Plugins.with_context(base_dir: "/tmp/outer") do |ctx|
        outer = ctx
        expect do
          NextGraph::Plugins.with_context(base_dir: "/tmp/inner") { raise "boom" }
        end.to raise_error("boom")
        expect(described_class.current).to equal(outer)
      end
      expect(described_class.current).to be_nil
    end

    it "shares the attributes hash and plugin state per parse" do
      attributes = {}
      NextGraph::Plugins.with_context(base_dir: "/tmp/doc",
                           attributes: attributes) do |ctx|
        expect(ctx.attributes).to equal(attributes)
        ctx.state("lutaml")["index"] = 3
        expect(ctx.state("lutaml")).to equal(attributes["plugin.lutaml"])
        expect(ctx.state("openapi")).to eq({})
      end
    end

    it "wraps a source context object and shares its attributes" do
      source = Struct.new(:base_dir, :docfile, :attributes).new(
        "/tmp/doc", "/tmp/doc/main.adoc", {}
      )
      wrapped = described_class.wrap(source)
      expect(wrapped).to be_a(NextGraph::Plugins::Context)
      expect(wrapped.base_dir).to eq("/tmp/doc")
      expect(wrapped.docfile).to eq("/tmp/doc/main.adoc")
      expect(wrapped.attributes).to equal(source.attributes)
      expect(described_class.wrap(wrapped)).to equal(wrapped)
    end
  end

  describe "document hooks" do
    it "installs the single ceradoc hook pair once" do
      expect(described_class.install!).to be(true)
      expect(described_class.installed?).to be(true)
      expect(described_class.install!).to be(true)
    end

    it "leaves text untouched outside a source context" do
      text = "= Title\n\n[lutaml_ea_xmi,model.xmi]\n--\n--\n"
      expect(described_class.preprocess_source(text, :asciidoc)).to eq(text)
    end

    it "only preprocesses and postprocesses asciidoc models" do
      NextGraph::Plugins.with_context(base_dir: "/tmp/doc", docfile: "/tmp/doc/doc.adoc") do
        expect(described_class.preprocess_source("plain text", :markdown))
          .to eq("plain text")
        core = Ceradoc::CoreModel::DocumentElement.new(children: [])
        expect(described_class.postprocess_core(core, :asciidoc, final: false))
          .to equal(core)
        expect(described_class.postprocess_core(core, :asciidoc, final: true))
          .to equal(core)
      end
    end

    it "defers postprocessing until a driver's final pass" do
      text = "= Doc\n\nSee lutaml_table::[class=\"Widget\",package=\"Demo\"].\n"
      attributes = {
        "lutaml_entity_id" => { "class:Demo:Widget" => "EAID_1" },
      }
      resolved = nil
      NextGraph::Plugins.with_context(
        base_dir: "/tmp/doc", docfile: "/tmp/doc/doc.adoc",
        attributes: attributes, defer_postprocess: true
      ) do
        core = Ceradoc.parse(text, format: :asciidoc)
        unresolved = Ceradoc.serialize(core, to: :asciidoc)
        expect(unresolved).to include("lutaml_table::")
        resolved = NextGraph::Plugins.postprocess_core(
          core, :asciidoc, final: true
        )
      end
      serialized = Ceradoc.serialize(resolved, to: :asciidoc)
      expect(serialized).not_to include("lutaml_table::")
      expect(serialized).to include("<<section-EAID_1>>")
    end

    it "does not load the legacy Asciidoctor LutaML modules" do
      require "open3"
      lib_dir = File.expand_path("../../lib", __dir__)
      script = <<~RUBY
        require "next_graph"
        NextGraph::Plugins.install!
        NextGraph::Plugins.with_context(base_dir: "/tmp/doc",
                                        docfile: "/tmp/doc/doc.adoc") do
          NextGraph::Plugins.preprocess_source("= Title\\n\\nBody\\n", :asciidoc)
        end
        legacy = %w[
          lutaml_ea_xmi_base lutaml_preprocessor base_preprocessor
          xmi_model_reference
        ]
        loaded = $LOADED_FEATURES.grep(/metanorma-plugin-lutaml/)
          .select { |path| legacy.any? { |name| path.include?(name) } }
        abort("legacy modules loaded: \#{loaded.inspect}") unless loaded.empty?
      RUBY
      output, status = Open3.capture2e(Gem.ruby, "-I", lib_dir, "-e", script)
      expect(status).to be_success, output
    end
  end

  describe NextGraph::Plugins::Plugin do
    let(:plugin_class) do
      Class.new(NextGraph::Plugins::Plugin) do
        plugin_name "sample"
        processor_names "sample"
      end
    end

    it "defaults the document hooks to the identity" do
      plugin = plugin_class.new
      expect(plugin.name).to eq("sample")
      expect(plugin.preprocess_source("text", nil)).to eq("text")
      core = Ceradoc::CoreModel::DocumentElement.new(children: [])
      expect(plugin.postprocess_core(core, nil)).to equal(core)
    end

    it "defaults processor_names to the plugin name" do
      unnamed = Class.new(NextGraph::Plugins::Plugin) do
        plugin_name "only_name"
      end
      expect(unnamed.processor_names).to eq(["only_name"])
      expect(unnamed.new.provides_processor?("only_name")).to be(true)
    end

    it "declares a hook priority, defaulting to 100" do
      expect(NextGraph::Plugins::Plugin.priority).to eq(100)
      early = Class.new(NextGraph::Plugins::Plugin) { priority 50 }
      expect(early.priority).to eq(50)
      expect(early.new.priority).to eq(50)
    end
  end
end
