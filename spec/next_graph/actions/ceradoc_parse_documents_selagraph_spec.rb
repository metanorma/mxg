# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::CeradocParseDocuments do
  around do |example|
    Dir.mktmpdir("mxg-ceradoc-parse-mixed") do |dir|
      @dir = dir
      example.run
    end
  end

  def parse_documents(sources)
    config_path = File.join(@dir, "input.yml")
    File.write(config_path, <<~YAML)
      schema_version: "1"
      id: ceradoc-parse-mixed
      data_sources: []
    YAML
    loader = NextGraph::GraphConfigLoader.new([config_path])
    processor = loader.processors["ceradoc"]
    method = processor.method("parse-documents")
    process = NextGraph::GraphProcess.new(
      id: "parse-documents", processor: processor, method: method,
      input: NextGraph::GraphRecord.from("sources" => "sources"),
      args: method.resolve_args(NextGraph::GraphRecord.from({})),
      output: "documents",
    )
    workspace = NextGraph::GraphWorkspace.new(
      sample: @dir, source_root: @dir, out_root: @dir,
    )
    ports = NextGraph::GraphPortValues.new("sources" => sources)
    method.action.new(process, ports, workspace).call
  end

  it "parses a mixed AsciiDoc and Selagraph source set into one document set" do
    adoc = File.join(@dir, "doc.adoc")
    sel = File.join(@dir, "doc.sel")
    File.write(adoc, <<~ADOC)
      = AsciiDoc document
      :mn-document-class: generic
      :language: en

      == Scope

      The AsciiDoc body.
    ADOC
    File.write(sel, <<~SEL)
      meta {
        mn-document-class: generic
        language: en
      }

      = Selagraph document

      ~~ Scope
      type: iso-standard.section.scope

      The Selagraph body.
    SEL
    sources = [
      NextGraph::GraphModel.new(id: "adoc-src", kind: "file:metanorma+adoc", path: adoc),
      NextGraph::GraphModel.new(id: "sel-src", kind: "file:metanorma+selagraph", path: sel),
    ]
    model = parse_documents(sources)
    expect(model.kind).to eq("metanorma:document-set@1")
    expect(model.children.map(&:id)).to eq(%w[documents/adoc-src documents/sel-src])
    expect(model.children.map { |child| child.attributes["relative_path"] })
      .to eq(%w[doc.adoc doc.sel])
    expect(model.children.map { |child| child.content.class })
      .to all(eq(Ceradoc::CoreModel::DocumentElement))
    sel_section = model.children.last.content.children.grep(Ceradoc::CoreModel::SectionElement).first
    expect(sel_section.document_profile).to eq("scope")
  end
end
