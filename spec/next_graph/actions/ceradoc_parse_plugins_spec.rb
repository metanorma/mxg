# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::CeradocParse do
  around do |example|
    Dir.mktmpdir("mxg-ceradoc-parse") do |dir|
      @dir = dir
      example.run
    end
  end

  def fixtures
    File.expand_path("../plugins/lutaml/fixtures", __dir__)
  end

  def parse_document(path)
    config_path = File.join(@dir, "input.yml")
    File.write(config_path, <<~YAML)
      schema_version: "1"
      id: ceradoc-parse-plugins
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

  it "runs the plugin preprocessors on the document source" do
    FileUtils.cp(File.join(fixtures, "parentless_union.xmi"), @dir)
    doc = File.join(@dir, "doc.adoc")
    File.write(doc, <<~ADOC)
      = Doc

      lutaml_klass_table::parentless_union.xmi[name="NilReason"]
    ADOC
    model = parse_document(doc)
    serialized = Ceradoc.serialize(model.content, to: :asciidoc)
    expect(serialized).not_to include("lutaml_klass_table::")
    expect(serialized).to include("Union")
  end

  it "preprocesses plugin directives inside included files" do
    FileUtils.cp(File.join(fixtures, "parentless_union.xmi"), @dir)
    clause = File.join(@dir, "clause.adoc")
    File.write(clause, <<~ADOC)
      == Included

      lutaml_klass_table::parentless_union.xmi[name="NilReason"]
    ADOC
    doc = File.join(@dir, "doc.adoc")
    File.write(doc, <<~ADOC)
      = Doc

      include::clause.adoc[]
    ADOC
    model = parse_document(doc)
    serialized = Ceradoc.serialize(model.content, to: :asciidoc)
    expect(serialized).to include("Union")
    expect(serialized).not_to include("lutaml_klass_table::")
  end
end
