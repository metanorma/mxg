# frozen_string_literal: true

require "spec_helper"
require "open3"
require "rbconfig"
require "tmpdir"
require "fileutils"
require "ceradoc"

# Exercises the etassia plugin family through the mxg plugin subsystem:
# no Asciidoctor extension, block processor or document is involved. The
# family's preprocess_source expands `[plantuml]`, `[sirena]` and
# `plantuml_image::` into AsciiDoc image blocks through Etassia, falling
# back to listings (and pass blocks for `[sirena]`) when the engine is
# absent or a diagram fails.
RSpec.describe NextGraph::Plugins::Etassia do
  let(:dir) { Dir.mktmpdir("etassia-model") }
  let(:docfile) { File.join(dir, "doc.adoc") }
  let(:plugin) { NextGraph::Plugins.plugin("etassia") }

  after { FileUtils.remove_entry(dir) }

  def parse(source, base_dir: nil, path: nil)
    context = NextGraph::Plugins::Context.new(
      base_dir: base_dir || dir, docfile: path || docfile,
    )
    transformed = plugin.preprocess_source(source, context)
    Ceradoc.parse(transformed, format: :asciidoc,
                              context: Ceradoc::Context.new)
  end

  def nodes_of(document, klass)
    collector = Ceradoc::Visitor::Collector.new(klass)
    document.accept(collector)
    collector.items
  end

  def images(document)
    nodes_of(document, Ceradoc::CoreModel::Image)
  end

  def source_blocks(document)
    nodes_of(document, Ceradoc::CoreModel::SourceBlock)
  end

  def pass_blocks(document)
    nodes_of(document, Ceradoc::CoreModel::PassBlock)
  end

  def copy_fixture(name)
    FileUtils.copy_file(
      File.join(__dir__, "fixtures", name),
      File.join(dir, name),
    )
  end

  describe NextGraph::Plugins::Etassia::DirectiveParser do
    it "parses a style and named attributes, unquoting values" do
      style, attrs = described_class.attrlist_line(
        "[sirena,target=a.svg,width=300,alt=\"A figure, with comma\"]\n",
      )

      expect(style).to eq("sirena")
      expect(attrs).to eq(
        "target" => "a.svg", "width" => "300",
        "alt" => "A figure, with comma"
      )
    end

    it "parses a plantuml_image block macro line" do
      macro = described_class.block_macro(
        "plantuml_image::sub/d.puml[id=fig1,width=300,alt=Pic]\n",
        %w[plantuml_image],
      )

      expect(macro).to eq(
        ["plantuml_image", "sub/d.puml",
         { "id" => "fig1", "width" => "300", "alt" => "Pic" }]
      )
    end

    it "parses a role/id-only attrlist without a style" do
      expect(described_class.attrlist_line("[.svgmap]\n"))
        .to eq([nil, { "role" => "svgmap" }])
      expect(described_class.attrlist_line("[#fig1.wide]\n"))
        .to eq([nil, { "id" => "fig1", "role" => "wide" }])
    end
  end

  describe NextGraph::Plugins::Etassia::Document do
    let(:context) do
      NextGraph::Plugins::Context.new(base_dir: dir, docfile: docfile)
    end

    it "carries the document paths and source attributes" do
      document = described_class.new(context)
      document.set_attribute("plantuml-image-format", "svg")

      expect(document.attributes["docfile"]).to eq(docfile)
      expect(document.attributes["docdir"]).to eq(dir)
      expect(document.attr("plantuml-image-format")).to eq("svg")
      expect(document.attr("plantuml_image_format")).to eq("svg")
    end

    it "keeps the diagram names handed out for the document" do
      document = described_class.new(context)
      document.used_names << "diagram"

      expect(document.used_names).to eq(["diagram"])
    end
  end

  describe "source preprocessing" do
    it "leaves a non-etassia attrlist untouched" do
      source = ":imagesdir: assets\n\n[.svgmap]\ntext\n"
      context = NextGraph::Plugins::Context.new(base_dir: dir, docfile: docfile)

      expect(plugin.preprocess_source(source, context)).to eq(source)
    end

    it "leaves directives inside other delimited blocks untouched" do
      source = <<~ADOC
        = Doc

        ----
        [plantuml]
        ....
        @startuml
        A -> B
        @enduml
        ....
        ----
      ADOC

      document = parse(source)

      expect(images(document)).to be_empty
      literal = source_blocks(document).first
      expect(literal.content).to include("[plantuml]")
    end

    it "renders a [plantuml] block to an SVG named after the diagram" do
      skip "etassia engine not available" unless plugin.available?

      source = <<~ADOC
        = Doc
        :imagesdir: images

        == Clause

        [plantuml,width=300,alt="A diagram",title="My Title"]
        ....
        @startsalt my diagram
        {
            hi
        }
        @endsalt
        ....
      ADOC

      document = parse(source)
      rendered = images(document)

      expect(rendered.size).to eq(1)
      image = rendered.first
      expect(image.src).to eq("../_plantuml_images/my_diagram.svg")
      expect(image.alt).to eq("A diagram")
      expect(image.width).to eq("300")
      expect(image.title).to eq("My Title")
      svg = File.join(dir, "_plantuml_images", "my_diagram.svg")
      expect(File).to exist(svg)
      expect(File.read(svg)).to include("<svg")
    end

    it "gives two named diagrams two files" do
      skip "etassia engine not available" unless plugin.available?

      block = <<~ADOC
        [plantuml]
        ....
        @startsalt my diagram
        {
            hi
        }
        @endsalt
        ....
      ADOC
      source = "= Doc\n\n#{block}\n#{block}\n"

      document = parse(source)

      expect(images(document).size).to eq(2)
      files = Dir.glob(File.join(dir, "_plantuml_images", "*.svg"))
        .map { |path| File.basename(path) }.sort
      expect(files).to eq(%w[my_diagram.svg my_diagram_2.svg])
    end

    it "renders a plantuml_image macro and includes beside the file" do
      skip "etassia engine not available" unless plugin.available?

      FileUtils.mkdir_p(File.join(dir, "sub"))
      File.write(File.join(dir, "sub", "inc.puml"),
                 "Alice -> Bob: from-include")
      File.write(File.join(dir, "sub", "m2.puml"),
                 "@startuml\n!include inc.puml\n@enduml")
      source = "= Doc\n\nplantuml_image::sub/m2.puml[]\n"

      document = parse(source)
      rendered = images(document)

      expect(rendered.size).to eq(1)
      svg_path = File.join(dir, rendered.first.src)
      expect(File.read(svg_path)).to include("from-include")
    end

    it "falls back to a listing for a missing macro file" do
      source = "= Doc\n\nplantuml_image::nope.puml[]\n"

      document = nil
      expect { document = parse(source) }
        .to output(/nope\.puml/).to_stderr

      block = source_blocks(document).first
      expect(block.language).to eq("plantuml")
      expect(block.content).to eq("nope.puml")
    end

    it "falls back when processing is disabled" do
      source = <<~ADOC
        = Doc
        :plantuml-disabled:

        [plantuml]
        ....
        @startsalt
        {
            hi
        }
        @endsalt
        ....
      ADOC

      document = nil
      expect { document = parse(source) }
        .to output(/PlantUML processing disabled/).to_stderr

      expect(images(document)).to be_empty
      block = source_blocks(document).first
      expect(block.language).to eq("plantuml")
      expect(block.content).to include("@startsalt")
    end

    it "lists the source when processing a macro is disabled" do
      copy_fixture("diagram.puml")
      source = "= Doc\n:plantuml-disabled:\n\nplantuml_image::diagram.puml[]\n"

      document = nil
      expect { document = parse(source) }
        .to output(/PlantUML processing disabled/).to_stderr

      block = source_blocks(document).first
      expect(block.content).to include("@startsalt")
    end

    it "falls back on a source with no @start directive" do
      source = "= Doc\n\n[plantuml]\n....\nA -> B\n....\n"

      document = nil
      expect { document = parse(source) }
        .to output(/must start with @start/).to_stderr

      block = source_blocks(document).first
      expect(block.language).to eq("plantuml")
      expect(block.content).to eq("A -> B")
    end

    it "falls back on a format Etassia cannot produce" do
      source = <<~ADOC
        = Doc

        [plantuml,format=png]
        ....
        @startsalt
        {
            hi
        }
        @endsalt
        ....
      ADOC

      document = nil
      expect { document = parse(source) }
        .to output(/SVG only/).to_stderr

      expect(images(document)).to be_empty
      block = source_blocks(document).first
      expect(block.content).to include("@startsalt")
      expect(Dir.glob(File.join(dir, "_plantuml_images", "*"))).to be_empty
    end

    it "renders the SVG of a mixed formats list and warns about the rest" do
      skip "etassia engine not available" unless plugin.available?

      source = <<~ADOC
        = Doc

        [plantuml,formats="svg,png"]
        ....
        @startsalt
        {
            hi
        }
        @endsalt
        ....
      ADOC

      document = nil
      expect { document = parse(source) }
        .to output(/SVG only.*png/m).to_stderr

      expect(images(document).size).to eq(1)
      expect(Dir.glob(File.join(dir, "_plantuml_images", "*.svg")).size)
        .to eq(1)
      expect(Dir.glob(File.join(dir, "_plantuml_images", "*.png"))).to be_empty
    end

    it "renders a [sirena] block with a digest name" do
      skip "etassia engine not available" unless plugin.available?

      source = <<~ADOC
        = Doc

        [sirena,format=png]
        ....
        graph TD
          A-->B
        ....
      ADOC

      document = parse(source)
      rendered = images(document)

      expect(rendered.size).to eq(1)
      expect(rendered.first.src).to match(/\Adiagram_\h{12}\.svg\z/)
      expect(Dir.glob(File.join(dir, "diagram_*.svg")).size).to eq(1)
    end

    it "creates a missing imagesdir for a targeted [sirena] block" do
      skip "etassia engine not available" unless plugin.available?

      source = <<~ADOC
        = Doc
        :imagesdir: img

        [sirena,target=a.svg,width=200,alt="Sirena"]
        ....
        graph TD
          A-->B
        ....
      ADOC

      document = parse(source)
      image = images(document).first

      expect(image.src).to eq("a.svg")
      expect(image.alt).to eq("Sirena")
      expect(image.width).to eq("200")
      expect(File).to exist(File.join(dir, "img", "a.svg"))
    end

    it "refuses a [sirena] target outside the images directory" do
      source = <<~ADOC
        = Doc

        [sirena,target=../esc.svg]
        ....
        graph TD
          A-->B
        ....
      ADOC

      document = nil
      expect { document = parse(source) }
        .to output(/outside the images directory/).to_stderr

      expect(images(document)).to be_empty
      expect(File).not_to exist(File.join(File.dirname(dir), "esc.svg"))
      pass_block = pass_blocks(document).first
      expect(pass_block.content)
        .to include("etassia: target '../esc.svg' is outside the images directory")
    end

    it "falls back with an unavailable-engine diagnostic when etassia is absent" do
      skip "etassia engine available" if plugin.available?

      source = <<~ADOC
        = Doc

        [plantuml]
        ....
        @startsalt
        {
            hi
        }
        @endsalt
        ....
      ADOC

      document = nil
      expect { document = parse(source) }
        .to output(/etassia engine is not available/).to_stderr

      expect(images(document)).to be_empty
      block = source_blocks(document).first
      expect(block.language).to eq("plantuml")
      expect(block.content).to include("@startsalt")
    end

    it "reports an unavailable engine for [sirena] when etassia is absent" do
      skip "etassia engine available" if plugin.available?

      source = <<~ADOC
        = Doc

        [sirena]
        ....
        graph TD
          A-->B
        ....
      ADOC

      document = nil
      expect { document = parse(source) }
        .to output(/etassia engine is not available/).to_stderr

      pass_block = pass_blocks(document).first
      expect(pass_block.content)
        .to include("etassia: etassia engine is not available")
    end
  end

  describe "public plugin API" do
    it "expands PlantUML !include directives from the includedirs" do
      File.write(File.join(dir, "part.puml"), "Alice -> Bob: included")
      source = "@startuml\n!include part.puml\n@enduml"

      expanded = plugin.expand_includes(source, includedirs: [dir])

      expect(expanded).to include("Alice -> Bob: included")
      expect(expanded).not_to include("!include")
    end

    it "refuses includes outside the includedirs and standard libraries" do
      expect do
        plugin.expand_includes("@startuml\n!include nope.puml\n@enduml",
                               includedirs: [dir])
      end.to raise_error(/not found in includedirs/)

      expect do
        plugin.expand_includes("@startuml\n!include <C4/C4.puml>\n@enduml",
                               includedirs: [dir])
      end.to raise_error(/standard library or the network/)
    end

    it "raises RenderError for a format Etassia cannot produce" do
      expect do
        plugin.render("graph TD\n  A-->B", format: "png")
      end.to raise_error(NextGraph::Plugins::Etassia::RenderError,
                         /SVG only/)
    end

    it "renders SVG when the engine is available" do
      skip "etassia engine not available" unless plugin.available?

      svg = plugin.render("@startsalt\n{\n  hi\n}\n@endsalt")

      expect(svg).to include("<svg")
    end

    it "raises RenderError when the engine is absent" do
      skip "etassia engine available" if plugin.available?

      expect do
        plugin.render("@startsalt\n{\n  hi\n}\n@endsalt")
      end.to raise_error(NextGraph::Plugins::Etassia::RenderError,
                         /etassia engine is not available/)
    end
  end

  describe "ceradoc hook integration" do
    it "runs the etassia family through Plugins.with_context" do
      source = <<~ADOC
        = Doc

        [sirena,target=../esc.svg]
        ....
        graph TD
          A-->B
        ....
      ADOC
      File.write(docfile, source)

      document = nil
      expect do
        NextGraph::Plugins.with_context(base_dir: dir, docfile: docfile) do
          document = Ceradoc.parse_file(docfile)
        end
      end.to output(/outside the images directory/).to_stderr

      pass_block = pass_blocks(document).first
      expect(pass_block.content)
        .to include("etassia: target '../esc.svg' is outside the images directory")
    end
  end

  describe "loading the plugin family" do
    it "does not load Asciidoctor" do
      lib = File.expand_path("../../../../lib", __dir__)
      out, err, status = Open3.capture3(
        RbConfig.ruby, "-I", lib, "-e",
        'require "next_graph"; ' \
        'NextGraph::Plugins.plugin("etassia"); ' \
        'print defined?(::Asciidoctor).inspect'
      )

      expect(status).to be_success, err
      expect(out).to eq("nil")
    end

    it "does not register a ceradoc hook of its own" do
      lib = File.expand_path("../../../../lib", __dir__)
      script = <<~RUBY
        require "next_graph"
        require "ceradoc"
        NextGraph::Plugins.plugin("etassia")
        names = Ceradoc::Hooks.list(:before_parse).map { |hook| hook[:id].to_s }
        unexpected = names.grep(/metanorma-plugin/)
        abort("unexpected plugin hooks: \#{unexpected.inspect}") unless unexpected.empty?
      RUBY
      _out, err, status = Open3.capture3(RbConfig.ruby, "-I", lib, "-e", script)

      expect(status).to be_success, err
    end
  end
end
