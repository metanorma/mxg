# frozen_string_literal: true

require "spec_helper"
require "ceradoc"
require "open3"
require "rbconfig"
require "tmpdir"

RSpec.describe NextGraph::Plugins::Glossarist do
  let(:fixtures_dir) { File.expand_path("fixtures", __dir__) }
  let(:frontend_dir) { File.join(fixtures_dir, "model_frontend") }
  let(:plugin) { described_class.new }

  # Runs the plugin's preprocess hook for +text+ under a fresh document
  # context rooted at the fixture directory.
  def process(text, base_dir: frontend_dir,
              docfile: File.join(base_dir, "document.adoc"))
    NextGraph::Plugins.with_context(base_dir: base_dir, docfile: docfile) do |ctx|
      plugin.preprocess_source(text, ctx)
    end
  end

  def fixture_source(name)
    path = File.join(frontend_dir, "#{name}.adoc")
    process(File.read(path), base_dir: frontend_dir, docfile: path)
  end

  describe NextGraph::Plugins::Glossarist::Model::Document do
    it "resolves a relative path against the context base directory" do
      NextGraph::Plugins.with_context(base_dir: "/tmp/docs") do |ctx|
        doc = described_class.new(ctx)
        expect(doc.path_resolver.system_path("dataset", "/tmp/docs"))
          .to eq("/tmp/docs/dataset")
        expect(doc.path_resolver.system_path("/abs/dataset", "/tmp/docs"))
          .to eq("/abs/dataset")
        expect(doc.path_resolver.system_path("dataset"))
          .to eq("/tmp/docs/dataset")
      end
    end

    it "reads attributes by name" do
      NextGraph::Plugins.with_context(base_dir: "/tmp",
                                       docfile: "/tmp/doc.adoc") do |ctx|
        doc = described_class.new(ctx)
        expect(doc.attr("docfile")).to eq("/tmp/doc.adoc")
      end
    end
  end

  describe "directives" do
    it "expands :glossarist-dataset: and glossarist::render" do
      out = fixture_source("render")
      expect(out).to include("[[3.1.1.1]]")
      expect(out).to include("=== entity")
      expect(out).to include("concrete or abstract thing that exists")
      expect(out).not_to include(":glossarist-dataset:")
    end

    it "expands glossarist::import" do
      out = fixture_source("import")
      expect(out).to include("=== biological entity")
      expect(out).to include("=== entity")
      expect(out).to include("=== material entity")
      expect(out).to include("=== person")
    end

    it "applies import anchor-prefix and sort options" do
      out = process(<<~ADOC)
        :glossarist-dataset: ds:#{File.join(fixtures_dir,
                                            "dataset-glossarist-v2")}

        == Terms
        glossarist::import[ds, anchor-prefix=prefix-, sort_by=term]
      ADOC
      expect(out).to include("[[prefix-3.1.1.5]]")
      expect(out.index("biological entity"))
        .to be < out.index("=== entity")
    end

    it "expands glossarist::import_sections" do
      out = fixture_source("import_sections")
      expect(out).to include("=== Terms related to testing")
      expect(out).to include("parent concept")
      expect(out).not_to include("standalone concept")
    end

    it "applies section_exclude on glossarist::import_sections" do
      out = process(<<~ADOC)
        :glossarist-dataset: ds:#{File.join(fixtures_dir,
                                            "dataset-glossarist-v3")}

        == Terms
        glossarist::import_sections[ds, section_exclude=3]
      ADOC
      expect(out).not_to include("Terms related to testing")
    end

    it "expands a glossarist block with filters" do
      out = fixture_source("block")
      expect(out).to include("==== entity")
      expect(out).to include("==== material entity")
      expect(out).to include("concrete or abstract thing that exists")
      expect(out).not_to include("[glossarist,")
    end

    it "expands a glossarist block with an inline path and template folder" do
      out = fixture_source("block_template")
      expect(out).to include("==== entity")
      expect(out).to include("==== material entity")
      expect(out).to include("concrete or abstract thing that exists")
    end

    it "expands glossarist::render_bibliography" do
      out = fixture_source("bibliography")
      expect(out).to include("* [[[ISO_11179-1,ISO 11179-1]]]")
      expect(out).to include("* [[[ISO_TS_14812_2022,ISO/TS 14812:2022]]]")
      expect(out).to include("* [[[ISO_TS_14812_2023,ISO/TS 14812:2023]]]")
    end

    it "expands glossarist::render_bibliography_entry" do
      out = fixture_source("bibliography_entry")
      expect(out).to include("* [[[ISO_11179-1,ISO 11179-1]]]")
      expect(out).to include("* [[[ISO_TS_14812_2022,ISO/TS 14812:2022]]]")
      expect(out).not_to include("ISO_TS_14812_2023")
    end

    it "expands glossarist::render_figures, tables and formulas" do
      out = fixture_source("non_verbal")
      expect(out).to include("[[mixed-reflection]]")
      expect(out).to include(".Mixed reflection")
      expect(out).to include("image::figures/mixed-reflection.svg")
      expect(out).to include("[[unit-conversion]]")
      expect(out).to include(".SI base units")
      expect(out).to include("|===")
      expect(out).to include("|metre |m |L")
      expect(out).to include("[[wave-equation]]")
      expect(out).to include(".Electromagnetic wave equation")
      expect(out).to include("[stem]")
      expect(out).to include("++++")
    end

    it "renders concept-attached non-verbal refs" do
      out = fixture_source("concept_refs")
      expect(out).to include("parent concept")
      expect(out).to include("[[mixed-reflection]]")
      expect(out).to include("[[unit-conversion]]")
      expect(out).to include("[[wave-equation]]")
    end

    it "registers multiple datasets in one :glossarist-dataset: line" do
      v2 = File.join(fixtures_dir, "dataset-glossarist-v2")
      v3 = File.join(fixtures_dir, "dataset-glossarist-v3")
      out = process(<<~ADOC)
        :glossarist-dataset: a:#{v2};b:#{v3}

        glossarist::render[a, entity]
      ADOC
      expect(out).to include("=== entity")
    end

    it "handles an invalid dataset without raising" do
      invalid = File.join(fixtures_dir, "invalid_dataset")
      expect do
        process(<<~ADOC)
          [glossarist,#{invalid},concepts]
          ----
          {% for concept in concepts %}{{ concept.data.id }}{% endfor %}
          ----
        ADOC
      end.not_to raise_error
    end
  end

  describe "state across document and includes" do
    it "shares the registered dataset and heading depth between calls" do
      NextGraph::Plugins.with_context(
        base_dir: frontend_dir,
        docfile: File.join(frontend_dir, "document.adoc"),
      ) do |ctx|
        first = plugin.preprocess_source(<<~ADOC, ctx)
          :glossarist-dataset: ds:../dataset-glossarist-v2

          === Section
        ADOC
        expect(first).not_to include(":glossarist-dataset:")

        rendered = plugin.preprocess_source("glossarist::render[ds, entity]",
                                            ctx)
        expect(rendered).to include("==== entity")
      end
    end

    it "resets state for a new source parse" do
      process(":glossarist-dataset: ds:../dataset-glossarist-v2\n",
              docfile: File.join(frontend_dir, "document.adoc"))
      out = process("glossarist::render[ds, entity]",
                    docfile: File.join(frontend_dir, "document.adoc"))
      expect(out).not_to include("entity")
    end

    it "shares the registered dataset with included files" do
      Dir.mktmpdir("glossarist-include") do |dir|
        dataset = File.join(fixtures_dir, "dataset-glossarist-v2")
        main = File.join(dir, "main.adoc")
        part = File.join(dir, "part.adoc")
        File.write(part, <<~ADOC)
          == Included Terms
          glossarist::render_bibliography[ds]
        ADOC
        source = <<~ADOC
          = Includes
          :docnumber: 10
          :copyright-year: 2026
          :copyright-holder: Test
          :glossarist-dataset: ds:#{dataset}

          == Main
          include::part.adoc[]
        ADOC
        File.write(main, source)

        NextGraph::Plugins.with_context(base_dir: dir, docfile: main) do
          document = Ceradoc.parse_file(main)
          resolved = Ceradoc.resolve_includes(document, base_dir: dir,
                                                       source_path: main,
                                                       missing_include: :error,
                                                       max_depth: 10,
                                                       allow_unsafe: false)
          asciidoc = Ceradoc.serialize(resolved, to: :asciidoc)
          expect(asciidoc).to include("ISO 11179-1")
          expect(asciidoc).to include("ISO/TS 14812:2022")
        end
      end
    end
  end

  describe "plain text" do
    it "returns text without directives unchanged" do
      input = "= Title\n\n== Scope\nPlain text.\n"
      expect(process(input)).to eq(input)
    end

    it "preserves input without a trailing newline" do
      expect(process("plain text")).to eq("plain text")
    end

    it "returns an empty string for empty input" do
      expect(process("")).to eq("")
    end
  end

  describe "public plugin API" do
    it "loads the concepts of a dataset directory as managed concepts" do
      concepts = plugin.load_concepts(
        File.join(fixtures_dir, "dataset-glossarist-v2"),
      )
      expect(concepts.length).to eq(4)
      expect(concepts).to all(be_a(::Glossarist::ManagedConcept))
      expect(concepts.map(&:default_designation)).to include("entity")
    end

    it "loads a flat legacy V1 concept directory through the model provider" do
      concepts = plugin.load_concepts(
        File.expand_path("../../fixtures/plugins/glossarist", __dir__),
      )
      expect(concepts.map(&:default_designation)).to contain_exactly(
        "alpha", "beta",
      )
    end

    it "builds a Glossarist::ConceptSet over the dataset" do
      set = plugin.concept_set(
        File.join(fixtures_dir, "dataset-glossarist-v2"),
      )
      expect(set).to be_a(::Glossarist::ConceptSet)
      expect(set.concepts.to_a.length).to eq(4)
    end

    it "renders one concept to AsciiDoc through the concept template" do
      concepts = plugin.load_concepts(
        File.join(fixtures_dir, "dataset-glossarist-v2"),
      )
      entity = concepts.find { |concept| concept.default_designation == "entity" }
      rendered = plugin.render_concept(entity, depth: 2)
      expect(rendered).to include("[[3.1.1.1]]")
      expect(rendered).to include("=== entity")
      expect(rendered).to include("concrete or abstract thing that exists")
    end

    it "renders a concept collection as a nested concept tree" do
      concepts = plugin.load_concepts(
        File.join(fixtures_dir, "dataset-glossarist-v2"),
      )
      rendered = plugin.render_concepts(concepts, depth: 2)
      expect(rendered).to include("=== biological entity")
      expect(rendered).to include("=== entity")
    end
  end

  describe "ceradoc integration" do
    it "expands directives before ceradoc parses the document" do
      path = File.join(frontend_dir, "bibliography.adoc")
      NextGraph::Plugins.with_context(base_dir: frontend_dir,
                                      docfile: path) do |ctx|
        out = NextGraph::Plugins.preprocess_source(File.read(path), :asciidoc)
        expect(out).to include("* [[[ISO_11179-1,ISO 11179-1]]]")
        expect(ctx).to be_a(NextGraph::Plugins::Context)
      end
    end

    it "parses a glossary document into the ceradoc CoreModel" do
      path = File.join(frontend_dir, "bibliography.adoc")
      document = NextGraph::Plugins.with_context(base_dir: frontend_dir,
                                                 docfile: path) do
        Ceradoc.parse_file(path)
      end
      asciidoc = Ceradoc.serialize(document, to: :asciidoc)
      expect(asciidoc).to include("ISO_11179-1")
      expect(asciidoc).to include("ISO_TS_14812_2022")
    end

    it "runs preprocess_source and Ceradoc.parse_file without loading Asciidoctor" do
      lib = File.expand_path("../../../../lib", __dir__)
      script = <<~RUBY
        require "next_graph"
        require "ceradoc"
        dir = #{frontend_dir.inspect}
        path = File.join(dir, "bibliography.adoc")
        NextGraph::Plugins.with_context(base_dir: dir, docfile: path) do
          out = NextGraph::Plugins.preprocess_source(File.read(path), :asciidoc)
          raise "directive not expanded" unless out.include?("ISO_11179-1")
          doc = Ceradoc.parse_file(path)
          raise "no document" unless doc
        end
        if defined?(Asciidoctor)
          raise "Asciidoctor loaded: \#{defined?(Asciidoctor)}"
        end
        puts "smoke ok"
      RUBY
      out, err, status = Open3.capture3(RbConfig.ruby, "-I#{lib}", "-e", script)
      expect(status).to be_success, "smoke failed: #{err}"
      expect(out).to include("smoke ok")
    end

    it "keeps Asciidoctor out of the plugin files" do
      files = Dir.glob(File.join(__dir__, "../../../..", "lib",
                                 "next_graph/plugins/glossarist",
                                 "**", "*.rb")) +
        [File.expand_path("../../../../lib/next_graph/plugins/glossarist.rb",
                          __dir__)]
      expect(files).not_to be_empty
      files.each do |file|
        code = File.read(file)
        expect(code).not_to match(/require\s+["']asciidoctor/)
        expect(code).not_to include("Asciidoctor::")
      end
    end
  end
end
