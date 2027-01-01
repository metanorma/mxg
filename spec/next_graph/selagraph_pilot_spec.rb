# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe "Selagraph MXG pilot parity" do
  def selagraph_source_supported?
    require "metanorma"
    return false unless defined?(Metanorma::Compile::Validator::SUPPORTED_FORMATS)

    Metanorma::Compile::Validator::SUPPORTED_FORMATS.include?(:selagraph)
  rescue LoadError
    false
  end

  def write_config(dir, kind:, file:)
    File.write(File.join(dir, "input.yml"), <<~YAML)
      schema_version: "1"
      id: pilot
      data_sources:
        - {id: doc, file: #{file}, kind: #{kind}}
    YAML
    File.write(File.join(dir, "processes.yml"), <<~YAML)
      schema_version: "1"
      id: pilot-processes
      models:
        - {id: document, kind: ceradoc:document@1}
        - {id: html, kind: file:metanorma+html}
      processes:
        - id: parse
          processor: ceradoc
          method: parse
          input: {source: doc}
          output: document
        - id: compile
          processor: metanorma
          method: html
          args: {validate: false}
          input: {document: document}
          output: html
    YAML
    File.write(File.join(dir, "output.yml"), <<~YAML)
      schema_version: "1"
      id: pilot-output
      outputs:
        - id: html
          processor: files
          method: write
          input: {model: html}
          args: {destination: out}
    YAML
    File.join(dir, "input.yml")
  end

  def normalized_html(text)
    text.gsub(/_[0-9a-f-]{36}/, "_ID").gsub(/\s+/, " ")
  end

  before do
    skip "pinned metanorma lacks .sel source support; merge metanorma#2199 and refresh the lock" unless
      selagraph_source_supported?
  end

  it "produces matching HTML and artifact routes from the paired AsciiDoc and Selagraph sources" do
    Dir.mktmpdir("mxg-selagraph-pilot") do |dir|
      fixtures = File.join(NextGraph::ROOT, "spec", "fixtures", "selagraph-pilot")
      adoc_dir = File.join(dir, "adoc")
      sel_dir = File.join(dir, "sel")
      FileUtils.mkdir_p([adoc_dir, sel_dir])
      FileUtils.cp(File.join(fixtures, "doc.adoc"), adoc_dir)
      FileUtils.cp(File.join(fixtures, "doc.sel"), sel_dir)
      adoc_config = write_config(adoc_dir, kind: "file:metanorma+adoc", file: "doc.adoc")
      sel_config = write_config(sel_dir, kind: "file:metanorma+selagraph", file: "doc.sel")
      adoc_build = NextGraph::Build.new([adoc_config], out_root: File.join(dir, "out-adoc"))
      sel_build = NextGraph::Build.new([sel_config], out_root: File.join(dir, "out-sel"))
      adoc_build.run
      sel_build.run
      adoc_html = File.join(dir, "out-adoc", "out", "doc.html")
      sel_html = File.join(dir, "out-sel", "out", "doc.html")
      expect(File).to exist(adoc_html)
      expect(File).to exist(sel_html)
      expect(normalized_html(File.read(sel_html)))
        .to eq(normalized_html(File.read(adoc_html)))
      adoc_xml = File.join(adoc_dir, "build", "targets", "html", "doc.presentation.xml")
      sel_xml = File.join(sel_dir, "build", "targets", "html", "doc.presentation.xml")
      expect(File).to exist(adoc_xml)
      expect(File).to exist(sel_xml)
      expect(normalized_html(File.read(sel_xml)))
        .to eq(normalized_html(File.read(adoc_xml)))
      expect(sel_build.artifacts.map(&:id)).to eq(adoc_build.artifacts.map(&:id))
      adoc_doc = adoc_build.model_graph.nodes.find { |n| n.kind == "ceradoc:document@1" }
      sel_doc = sel_build.model_graph.nodes.find { |n| n.kind == "ceradoc:document@1" }
      expect(sel_doc.needs.map { |n| [n.reference.class.name, n.reference.id] })
        .to eq(adoc_doc.needs.map { |n| [n.reference.class.name, n.reference.id] })
      # AsciiDoc models the document title as a generation-id HeaderElement
      # ("rice"); the Selagraph spoke stores the title on DocumentElement.
      adoc_provides = adoc_doc.provides.reject { |n| n.reference.id == "rice" }
      expect(sel_doc.provides.map { |n| [n.reference.class.name, n.reference.id] })
        .to eq(adoc_provides.map { |n| [n.reference.class.name, n.reference.id] })
    end
  end
end
