# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::Plugins::Datastruct::Source do
  let(:fixtures) { File.expand_path("fixtures", __dir__) }

  def document(base_dir: fixtures, docfile: nil)
    NextGraph::Plugins::Datastruct::Document.new(
      base_dir: base_dir,
      docfile: docfile || File.join(base_dir, "document.adoc"),
    )
  end

  def process(text, document: self.document)
    described_class.new(document).process(text)
  end

  it "is a no-op on source without structured-text directives" do
    text = "= Title\n\n== Section\n\nPlain paragraph.\n"
    expect(process(text)).to eq(text)

    bare = "= Title\n\nNo trailing newline"
    expect(process(bare)).to eq(bare)

    expect(process("")).to eq("")
  end

  it "leaves a source ending in a newline ending in a newline" do
    text = "= Title\n\nLine\n"
    expect(process(text)).to end_with("\n")
  end

  it "expands a yaml2text block relative to the document directory" do
    text = <<~ADOC
      [yaml2text,data.yaml,data]
      ----
      === {data.name}

      {data.desc}
      ----
    ADOC
    expect(process(text)).to eq("=== spaghetti\n\nwheat noodles\n")
  end

  it "resolves relative paths against the docfile directory" do
    Dir.mktmpdir do |dir|
      sub = File.join(dir, "nested")
      FileUtils.mkdir_p(sub)
      File.write(File.join(sub, "data.yaml"), "name: spaghetti\n")
      text = <<~ADOC
        [yaml2text,data.yaml,data]
        ----
        === {data.name}
        ----
      ADOC
      doc = document(base_dir: dir, docfile: File.join(sub, "doc.adoc"))
      expect(process(text, document: doc)).to eq("=== spaghetti\n")
    end
  end

  it "falls back to the base directory when no docfile is set" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "data.yaml"), "name: spaghetti\n")
      text = <<~ADOC
        [yaml2text,data.yaml,data]
        ----
        === {data.name}
        ----
      ADOC
      doc = NextGraph::Plugins::Datastruct::Document.new(base_dir: dir)
      expect(process(text, document: doc)).to eq("=== spaghetti\n")
    end
  end

  it "expands a json2text block and the keyiterator/values syntax" do
    text = <<~ADOC
      [json2text,data.json,data]
      ----
      {data.items.*,item,EOF}
      {item} = {data.items[item]}
      {EOF}

      {data.items.values[1]}
      ----
    ADOC
    result = process(text)
    expect(result).to include("a = alpha")
    expect(result).to include("b = beta")
    expect(result).to include("beta")
    expect(result).not_to include("[json2text")
  end

  it "expands a data2text block with multiple contexts and mixed formats" do
    text = <<~ADOC
      [data2text,item1=strings.yaml,item2=strings.json]
      ----
      {item1.name} is {item2.color}
      ----
    ADOC
    expect(process(text)).to eq("spaghetti is red\n")
  end

  it "expands a data2text block with a single name=path argument" do
    text = <<~ADOC
      [data2text,data=strings.yaml]
      ----
      Name: {data.name}
      ----
    ADOC
    expect(process(text)).to eq("Name: spaghetti\n")
  end

  it "supports Liquid arithmetic and for loops in a block" do
    text = <<~ADOC
      [json2text,data.json,data]
      ----
      {data.items.*,item,EOF}
      {item} -> {index + 1}
      {EOF}
      ----
    ADOC
    result = process(text)
    expect(result).to include("a -> 1")
    expect(result).to include("b -> 2")
  end

  it "loads a nested structured-text block into its own context" do
    text = <<~ADOC
      [yaml2text,outer.yaml,data]
      ----
      === {data.name}

      [yaml2text,inner.yaml,nested]
      --
      {nested.desc}
      --
      ----
    ADOC
    result = process(text)
    expect(result).to include("=== spaghetti")
    expect(result).to include("wheat noodles")
    expect(result).not_to include("[yaml2text")
  end

  it "loads nested context files through json2text blocks" do
    text = <<~ADOC
      [json2text,parent_file_1.json,paths]
      ----
      {% for path in paths %}
      [json2text,parent_file_2.json,attribute_names]
      ---
      {% for name in attribute_names %}
      [json2text,{{ path }},data]
      --
      == {{ data[name] }}
      --
      {% endfor %}
      ---
      {% endfor %}
      ----
    ADOC
    result = process(text)
    expect(result.scan(/^== .*$/).map(&:strip)).to eq(
      ["== nested file-main", "== nested description-main",
       "== nested2 name-main", "== nested2 description-main"],
    )
  end

  it "loads data from an anchored source block in the same text" do
    text = <<~ADOC
      [[abc]]
      ----
      - lorem
      - ipsum
      - dolor
      ----

      [yaml2text,#abc,data]
      ----
      The length of the array is {data.size}.
      ----
    ADOC
    result = process(text)
    expect(result).to include("[[abc]]")
    expect(result).to include("The length of the array is 3.")
  end

  it "loads JSON data from an anchored source block" do
    text = <<~ADOC
      [source#def,json]
      ----
      {"a": "b"}
      ----

      [json2text,#def,data]
      ----
      a: {data.a}
      ----
    ADOC
    expect(process(text)).to include("a: b")
  end

  it "loads anchored source blocks from an included file" do
    text = <<~ADOC
      include::file1.adoc[]

      [yaml2text,#abc,data]
      ----
      The length of the array is {data.size}.
      ----
    ADOC
    expect(process(text)).to include("The length of the array is 3.")
  end

  it "reuses anchored source blocks accumulated on the document" do
    doc = document
    first = "[[abc]]\n----\n- lorem\n- ipsum\n----\n"
    process(first, document: doc)
    second = <<~ADOC
      [yaml2text,#abc,data]
      ----
      The length of the array is {data.size}.
      ----
    ADOC
    expect(process(second, document: doc))
      .to eq("The length of the array is 2.\n")
  end

  it "loads files with the load_file filter relative to the document" do
    text = <<~ADOC
      [data2text,parent=parent.json]
      ----
      {% for path in parent.paths %}
      {% assign data = path | load_file %}
      {{ data.shape }} has color {{ data.color }}.
      {% endfor %}
      ----
    ADOC
    expect(process(text)).to include("circle has color red.")
  end

  it "loads a Liquid template from the template option" do
    text = <<~ADOC
      [data2text,data=strings.yaml,template=_template.liquid]
      ----
      ----
    ADOC
    expect(process(text)).to eq("Name: spaghetti\n")
  end

  it "resolves include_path for Liquid includes" do
    text = <<~ADOC
      [data2text,data=strings.yaml,include_path=templates]
      ----
      {% include 'part' %}
      ----
    ADOC
    expect(process(text)).to include("Included spaghetti")
  end

  it "drops a block whose data file is invalid JSON" do
    text = <<~ADOC
      [json2text,invalid.json,data]
      ----
      == {data.name}
      ----
    ADOC
    expect { expect(process(text)).to eq("") }
      .to output(/Failed to parse json2text block/).to_stderr
  end
end
