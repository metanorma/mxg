# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::MetanormaCollectionPdf do
  let(:dir) { Dir.mktmpdir("collection-pdf") }

  after { FileUtils.remove_entry(dir) }

  def write(name, content)
    path = File.join(dir, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def process(args)
    processor = NextGraph::MetanormaProcessor.new(name: "metanorma")
    method = NextGraph::ProcessorMethod.new(
      processor: processor, name: "collection-pdf",
      output: NextGraph::ProcessorOutput.new(
        name: "pdf", kinds: ["file:metanorma+pdf"]
      ),
    )
    NextGraph::GraphProcess.new(
      id: "pdf", processor: processor, method: method,
      args: NextGraph::GraphRecord.new(args.to_a), output: "pdf"
    )
  end

  def workspace
    NextGraph::GraphWorkspace.new(sample: dir, source_root: dir, out_root: dir)
  end

  def action(configuration:, children: [])
    inputs = NextGraph::GraphPortValues.new([
      ["configuration",
       NextGraph::GraphModel.new(id: "config", path: configuration)],
      ["html",
       NextGraph::GraphModel.new(id: "html", kind: "metanorma:html-set@1",
                                 children: children)],
    ])
    described_class.new(
      process({ "output" => "pdf" }), inputs, workspace
    )
  end

  it "reports a profile with no resolvable stylesheet as a step error with the reason" do
    configuration = write("missing.yaml", <<~YAML)
      schema_version: "1"
      collection: demo
      edition: current
      profiles:
        - name: pdf-profile
          kind: pdf
          source: local
          options:
            file: missing.xsl
      outputs:
        - name: pdf
          kind: pdf
          profile: pdf-profile
          destination: build/pdf
    YAML
    expect { action(configuration: configuration).call }.to raise_error(
      NextGraph::GraphActionError,
      /profile "pdf-profile" resolves no stylesheet.*Profile file 'missing\.xsl' was not found/
    )
  end

  it "resolves a local pdf profile stylesheet, then reports missing presentation XML" do
    write("style.xsl", <<~XSL)
      <?xml version="1.0"?>
      <xsl:stylesheet version="1.0"
        xmlns:xsl="http://www.w3.org/1999/XSL/Transform"/>
    XSL
    configuration = write("pdf.yaml", <<~YAML)
      schema_version: "1"
      collection: demo
      edition: current
      profiles:
        - name: pdf-profile
          kind: pdf
          source: local
          options:
            file: style.xsl
      outputs:
        - name: pdf
          kind: pdf
          profile: pdf-profile
          destination: build/pdf
    YAML
    expect { action(configuration: configuration).call }.to raise_error(
      NextGraph::GraphActionError,
      /metanorma\.collection-pdf: no presentation XML among the html sets/
    )
  end
end
