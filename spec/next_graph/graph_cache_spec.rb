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

  it "round-trips a LUTAML model content through its own YAML mapping" do
    pin = NextGraph::Projection::RevisionPin.new(
      address: "urn:collection:demo:document:1", edition: "current",
      content_hash: "abc123",
    )
    model = NextGraph::GraphModel.new(
      id: "pin", kind: "metanorma:collection-graph@1", content: pin,
    )
    store = cache
    expect(store.write("key-lutaml", model)).to be(true)
    restored = store.read("key-lutaml")
    expect(restored.content).to be_a(NextGraph::Projection::RevisionPin)
    expect(restored.content.address).to eq("urn:collection:demo:document:1")
    expect(restored.content.edition).to eq("current")
    expect(restored.content.content_hash).to eq("abc123")
  end

  it "references a child's content instead of serializing it twice" do
    pin = NextGraph::Projection::RevisionPin.new(
      address: "urn:collection:demo:document:1", edition: "current",
      content_hash: "abc123",
    )
    child = NextGraph::GraphModel.new(
      id: "pin-child", kind: "metanorma:collection-graph@1", content: pin,
    )
    parent = NextGraph::GraphModel.new(
      id: "pin-parent", kind: "metanorma:collection-graph@1",
      content: pin, children: [child],
    )
    store = cache
    expect(store.write("key-shared", parent)).to be(true)

    raw = File.read(store.entry_path("key-shared"))
    data = JSON.parse(raw)
    expect(data["model"]["content"]).to eq({ "$child_content" => 0 })
    expect(raw.scan("$lutaml").size).to eq(1)

    restored = store.read("key-shared")
    expect(restored.content).to be(restored.children.first.content)
    expect(restored.content.address).to eq("urn:collection:demo:document:1")
  end

  it "round-trips needs and provides with their reference classes" do
    model = NextGraph::GraphModel.new(
      id: "parsed", kind: "ceradoc:document@1",
      needs: [
        NextGraph::InformationNodeNeed.new(
          reference: NextGraph::MetanormaProcessor::Anchor.new(id: "sec-1"),
          clause: "scope",
        ),
        NextGraph::InformationNodeNeed.new(
          reference: NextGraph::MetanormaProcessor::BibEntry.new(id: "ref-1"),
        ),
      ],
      provides: [
        NextGraph::InformationNodeProvide.new(
          reference: NextGraph::MetanormaProcessor::Anchor.new(id: "sec-1"),
          clause: "sec-1",
        ),
        NextGraph::InformationNodeProvide.new(
          reference: NextGraph::MetanormaProcessor::BibEntry.new(id: "ref-1"),
        ),
      ],
    )
    store = cache
    expect(store.write("key-roles", model)).to be(true)
    restored = store.read("key-roles")
    expect(restored.needs.map { |need| [need.reference.class, need.reference.id, need.clause] })
      .to eq([
               [NextGraph::MetanormaProcessor::Anchor, "sec-1", "scope"],
               [NextGraph::MetanormaProcessor::BibEntry, "ref-1", nil],
             ])
    expect(restored.provides.map { |provide| [provide.reference.class, provide.reference.id, provide.clause] })
      .to eq([
               [NextGraph::MetanormaProcessor::Anchor, "sec-1", "sec-1"],
               [NextGraph::MetanormaProcessor::BibEntry, "ref-1", nil],
             ])
  end

  it "rejects a cache entry whose LUTAML payload cannot be reconstructed" do
    pin = NextGraph::Projection::RevisionPin.new(
      address: "urn:collection:demo:document:1", edition: "current",
      content_hash: "abc123",
    )
    model = NextGraph::GraphModel.new(
      id: "pin-bad", kind: "metanorma:collection-graph@1", content: pin,
    )
    store = cache
    expect(store.write("key-bad-lutaml", model)).to be(true)
    entry = store.entry_path("key-bad-lutaml")
    data = JSON.parse(File.read(entry))
    data["model"]["content"]["$lutaml"]["yaml"] = "address: [unterminated"
    File.write(entry, JSON.pretty_generate(data))

    expect(store.read("key-bad-lutaml")).to be_nil
    expect(store.invalid_reads).to eq(1)
  end

  it "ignores corrupt, truncated and mismatched entries without deleting them" do
    path = output_file("c.adoc")
    model = NextGraph::GraphModel.new(id: "c", kind: "file:adoc", path: path)
    store = cache
    store.write("key-c", model)
    entry = store.entry_path("key-c")

    File.write(entry, "{not json")
    expect(store.read("key-c")).to be_nil
    expect(store.invalid_reads).to eq(1)
    expect(File.exist?(entry)).to be(true)

    # writing the same key again heals the entry atomically
    expect(store.write("key-c", model)).to be(true)
    expect(store.read("key-c").id).to eq("c")

    data = JSON.parse(File.read(entry))
    data["key"] = "another-key"
    File.write(entry, JSON.pretty_generate(data))
    expect(store.read("key-c")).to be_nil
    expect(store.invalid_reads).to eq(2)
    expect(File.exist?(entry)).to be(true)
  end

  it "ignores entries of another schema version and malformed child models" do
    path = output_file("d.adoc")
    model = NextGraph::GraphModel.new(id: "d", kind: "file:adoc", path: path)
    store = cache
    store.write("key-d", model)
    entry = store.entry_path("key-d")

    data = JSON.parse(File.read(entry))
    data["schema_version"] = "0"
    File.write(entry, JSON.pretty_generate(data))
    expect(store.read("key-d")).to be_nil
    expect(store.invalid_reads).to eq(1)

    data = JSON.parse(File.read(entry))
    data["schema_version"] = NextGraph::GraphCache::SCHEMA_VERSION
    data["model"]["children"] = [{ "id" => 42 }]
    File.write(entry, JSON.pretty_generate(data))
    expect(store.read("key-d")).to be_nil
    expect(store.invalid_reads).to eq(2)
  end

  it "writes atomically and leaves stale entries for other keys on disk" do
    path = output_file("e.adoc")
    model = NextGraph::GraphModel.new(id: "e", kind: "file:adoc", path: path)
    store = cache
    expect(store.write("key-old", model)).to be(true)
    expect(store.write("key-new", model)).to be(true)
    expect(Dir.children(store.dir).sort)
      .to eq(["key-new.json", "key-old.json"])
    expect(store.read("key-old").id).to eq("e")

    # clear only deletes cache entries this cache wrote; foreign files stay
    File.write(File.join(store.dir, "notes.txt"), "keep me\n")
    store.clear
    expect(Dir.children(store.dir)).to eq(["notes.txt"])
  end

  it "does not cache a model whose content cannot be represented" do
    path = output_file("f.adoc")
    model = NextGraph::GraphModel.new(
      id: "f", kind: "file:adoc", path: path, content: Object.new,
    )
    store = cache
    expect(store.write("key-f", model)).to be(false)
    expect(store.read("key-f")).to be_nil
  end
end
