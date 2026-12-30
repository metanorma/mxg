# frozen_string_literal: true

require "spec_helper"
require "open3"
require "rbconfig"

RSpec.describe "LutaML plugin family" do
  let(:fixtures) { File.expand_path("lutaml/fixtures", __dir__) }
  let(:docfile) { File.join(fixtures, "doc.adoc") }
  let(:plugin) { NextGraph::Plugins.plugin("lutaml") }

  def preprocess(text)
    NextGraph::Plugins.with_context(base_dir: fixtures, docfile: docfile) do
      NextGraph::Plugins.preprocess_source(text, :asciidoc)
    end
  end

  it "expands a lutaml_klass_table block macro through the plugin pipeline" do
    text = "= Doc\n\n" \
           "lutaml_klass_table::parentless_union.xmi[name=\"NilReason\"]\n"
    out = preprocess(text)
    expect(out).not_to include("lutaml_klass_table::")
    expect(out).to include("Union")
    expect(out.lines.size).to be > 10
  end

  it "renders a lutaml_gml_dictionary block through its Liquid template" do
    text = <<~ADOC
      = Doc

      [lutaml_gml_dictionary,"TrafficArea_function.xml",context=dict]
      --
      {% for entry in dict.dictionary_entry %}{{ entry.name }}
      {% endfor %}
      --
    ADOC
    out = preprocess(text)
    expect(out).to include("1000")
    expect(out).not_to include("lutaml_gml_dictionary")
  end

  it "leaves datastruct directives to the datastruct family" do
    text = <<~ADOC
      = Doc

      [yaml2text,data.yaml,item]
      ----
      Hello
      ----
    ADOC
    # Lutaml alone must be a no-op; Datastruct owns the directive.
    context = NextGraph::Plugins::Context.new(
      base_dir: fixtures, docfile: docfile,
    )
    expect(plugin.preprocess_source(text, context)).to eq(text)
  end

  it "expands lutaml_table references in the parsed CoreModel" do
    text = "= Doc\n\nSee lutaml_table::[class=\"Widget\",package=\"Demo\"].\n"
    attributes = {
      "lutaml_entity_id" => { "class:Demo:Widget" => "EAID_1" },
    }
    core = NextGraph::Plugins.with_context(
      base_dir: fixtures, docfile: docfile, attributes: attributes
    ) do
      Ceradoc.parse(text, format: :asciidoc)
    end
    serialized = Ceradoc.serialize(core, to: :asciidoc)
    expect(serialized).not_to include("lutaml_table::")
    expect(serialized).to include("<<section-EAID_1>>")
  end

  it "exposes the lutaml processor API used by the graph actions" do
    expect(plugin).to respond_to(:load_model)
    expect(plugin).to respond_to(:render_data)
    schema = plugin.load_model(
      :xsd, path: File.join(fixtures, "xsd_schemas/person.xsd")
    )
    expect(schema.element.map(&:name)).to include("Person")
  end

  it "runs the plugin pipeline without loading Asciidoctor" do
    lib = File.expand_path("../../../lib", __dir__)
    script = <<~RUBY
      require "next_graph/plugins"
      require "ceradoc"
      fixtures = #{fixtures.inspect}
      text = "= Doc\\n\\nlutaml_klass_table::parentless_union.xmi[name=\\"NilReason\\"]\\n"
      NextGraph::Plugins.with_context(
        base_dir: fixtures, docfile: File.join(fixtures, "doc.adoc")
      ) do
        out = NextGraph::Plugins.preprocess_source(text, :asciidoc)
        raise "not expanded" if out.include?("lutaml_klass_table::")
      end
      print "ASCIIDOCTOR=\#{defined?(Asciidoctor).inspect}\\n"
    RUBY
    out, err, status = Open3.capture3(
      RbConfig.ruby, "-I#{lib}", "-e", script
    )
    expect(status).to be_success, err
    expect(out.strip).to eq("ASCIIDOCTOR=nil")
  end
end
