# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::CeradocParse do
  around do |example|
    Dir.mktmpdir("mxg-ceradoc-selagraph") do |dir|
      @dir = dir
      example.run
    end
  end

  def parse_document(path, kind: "file:metanorma+selagraph")
    config_path = File.join(@dir, "input.yml")
    File.write(config_path, <<~YAML)
      schema_version: "1"
      id: ceradoc-parse-selagraph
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
    source = NextGraph::GraphModel.new(id: "source", kind: kind, path: path)
    ports = NextGraph::GraphPortValues.new("source" => source)
    method.action.new(process, ports, workspace).call
  end

  it "parses a Selagraph source into the CoreModel document node" do
    doc = File.join(@dir, "doc.sel")
    File.write(doc, <<~SEL)
      meta {
        mn-document-class: generic
        docnumber: 17301
      }

      = Rice

      ~~ Scope
      type: iso-standard.section.scope

      This document specifies rice.
    SEL
    model = parse_document(doc)
    expect(model.kind).to eq("ceradoc:document@1")
    expect(model.content).to be_a(Ceradoc::CoreModel::DocumentElement)
    expect(model.content.title).to eq("Rice")
    section = model.content.children.grep(Ceradoc::CoreModel::SectionElement).first
    expect(section.title).to eq("Scope")
    expect(section.document_profile).to eq("scope")
    expect(model.attributes["source_id"]).to eq("source")
  end
end
