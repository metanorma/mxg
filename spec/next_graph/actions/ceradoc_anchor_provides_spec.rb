# frozen_string_literal: true

require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::CeradocParse do
  around do |example|
    Dir.mktmpdir("mxg-ceradoc-anchors") do |dir|
      @dir = dir
      example.run
    end
  end

  def parse_document(path)
    config_path = File.join(@dir, "input.yml")
    File.write(config_path, <<~YAML)
      schema_version: "1"
      id: ceradoc-anchor-provides
      data_sources: []
    YAML
    loader = NextGraph::GraphConfigLoader.new([config_path])
    processor = loader.processors["ceradoc"]
    method = processor.method("parse")
    process = NextGraph::GraphProcess.new(
      id: "parse", processor: processor, method: method,
      input: NextGraph::GraphRecord.from("source" => "source"),
      args: method.resolve_args(NextGraph::GraphRecord.from({})),
      output: "document",
    )
    workspace = NextGraph::GraphWorkspace.new(
      sample: @dir, source_root: @dir, out_root: @dir,
    )
    source = NextGraph::GraphModel.new(
      id: "source", kind: "file:metanorma+adoc", path: path,
    )
    ports = NextGraph::GraphPortValues.new("source" => source)
    method.action.new(process, ports, workspace).call
  end

  def provides_of(model, klass)
    model.provides.select { |provide| provide.reference.is_a?(klass) }
         .map { |provide| provide.reference.id }
  end

  it "provides the authored node anchors and bibliography anchors of the parsed document" do
    path = File.join(@dir, "doc.adoc")
    File.write(path, <<~ADOC)
      = Doc

      [[sec-anchor]]
      == Section One

      [[block-anchor]]
      A paragraph with <<block-anchor>> and <<missing-target>>.

      [bibliography]
      == References

      * [[[ref-1,ISO 1]]] A reference.
    ADOC

    model = parse_document(path)
    anchor_ids = provides_of(model, NextGraph::MetanormaProcessor::Anchor)
    bib_ids = provides_of(model, NextGraph::MetanormaProcessor::BibEntry)

    expect(anchor_ids).to include("sec-anchor", "block-anchor", "ref-1")
    expect(anchor_ids).not_to include("_doc")
    expect(bib_ids).to include("ref-1")
    expect(model.needs.map { |need| need.reference.id })
      .to eq(%w[block-anchor missing-target])
  end

  it "provides inline anchors when the parser materializes them" do
    probe = Ceradoc.parse("Text with [[inline-anchor]].\n", format: :asciidoc)
    unless NextGraph::CeradocAnchorIds.from_document(probe).include?("inline-anchor")
      skip "this ceradoc parser does not materialize body inline anchors"
    end

    path = File.join(@dir, "inline.adoc")
    File.write(path, "= Doc\n\nText with [[inline-anchor]].\n")

    model = parse_document(path)
    expect(provides_of(model, NextGraph::MetanormaProcessor::Anchor))
      .to include("inline-anchor")
  end
end
