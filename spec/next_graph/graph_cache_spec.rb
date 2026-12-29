# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::GraphCache do
  let(:dir) { Dir.mktmpdir("mxg-cache") }
  after { FileUtils.remove_entry(dir) }

  def cache(enabled: true)
    described_class.new(File.join(dir, "cache"), enabled: enabled)
  end

  def output_file(name)
    path = File.join(dir, "out", name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "content of #{name}\n")
    path
  end

  it "round-trips a model with serializable content, attributes, aliases and emission" do
    path = output_file("a.adoc")
    emission = NextGraph::GraphRecord.from(
      "output" => "a", "routes" => [{ "path" => "/a.html" }]
    )
    model = NextGraph::GraphModel.new(
      id: "target-a", kind: "file:metanorma+adoc", path: path,
      content: "rendered text", aliases: ["alias-a"],
      attributes: NextGraph::GraphRecord.from("source_id" => "src-a"),
      provenance: NextGraph::GraphProvenance.new(processor: "datastruct",
                                                  method: "data2text",
                                                  step: "render-a"),
      emission: emission,
    )
    store = cache
    expect(store.write("key-1", model)).to be(true)
    restored = store.read("key-1")
    expect(restored.id).to eq("target-a")
    expect(restored.kind).to eq("file:metanorma+adoc")
    expect(restored.path).to eq(path)
    expect(restored.content).to eq("rendered text")
    expect(restored.aliases).to eq(["alias-a"])
    expect(restored.attributes["source_id"]).to eq("src-a")
    expect(restored.provenance.processor).to eq("datastruct")
    expect(restored.emission["output"]).to eq("a")
  end

  it "keeps a child model graph (content omitted when the action allows it)" do
    html = output_file("doc.html")
    child = NextGraph::GraphModel.new(
      id: "target-a/doc", kind: "file:metanorma+html", path: html,
      content: Object.new
    )
    parent = NextGraph::GraphModel.new(
      id: "target-a", kind: "metanorma:html-set@1", root: File.dirname(html),
      content: [child], children: [child]
    )
    store = cache
    expect(store.write("key-html", parent, allow_content_omission: false)).to be(false)
    expect(store.write("key-html", parent, allow_content_omission: true)).to be(true)

    restored = store.read("key-html")
    expect(restored.children.size).to eq(1)
    expect(restored.children.first.path).to eq(html)
    expect(restored.children.first.content).to be_nil
    expect(restored.content).to eq(restored.children)
  end

  it "misses when the referenced output file is gone and when disabled" do
    path = output_file("b.adoc")
    model = NextGraph::GraphModel.new(id: "b", kind: "file:adoc", path: path)
    store = cache
    store.write("key-b", model)
    expect(store.read("key-b")).not_to be_nil
    File.delete(path)
    expect(store.read("key-b")).to be_nil

    disabled = described_class.new(File.join(dir, "disabled"), enabled: false)
    expect(disabled.write("key-c", model)).to be(false)
    expect(disabled.read("key-c")).to be_nil
  end
end
