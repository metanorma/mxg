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

  def action(configuration:, children: [], ws: workspace)
    inputs = NextGraph::GraphPortValues.new([
      ["configuration",
       NextGraph::GraphModel.new(id: "config", path: configuration)],
      ["html",
       NextGraph::GraphModel.new(id: "html", kind: "metanorma:html-set@1",
                                 children: children)],
    ])
    described_class.new(
      process({ "output" => "pdf" }), inputs, ws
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

  it "resolves a taste package pdf profile through its resolved PdfProfile path" do
    configuration = write("pdfa.yaml", <<~YAML)
      schema_version: "1"
      collection: pdfa
      edition: current
      profiles:
        - name: pdfa-pdf
          kind: pdf
          source: metanorma-taste
          options:
            taste: pdfa
            file: data/pdfa/pdfa.xsl
      outputs:
        - name: pdf
          kind: pdf
          profile: pdfa-pdf
          destination: build/pdf
    YAML
    expect { action(configuration: configuration).call }.to raise_error(
      NextGraph::GraphActionError,
      /metanorma\.collection-pdf: no presentation XML among the html sets/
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

  it "selects per-document PDFs for a flat collection's per-entry layout and the envelope for opt-in layouts" do
    configuration = Metanorma::Document::Collection::RenderingConfiguration.new(
      layouts: [
        Metanorma::Document::Collection::OutputLayout.new(
          name: "per-document", strategy: "one-entry-per-file",
          path_template: "{slug}.pdf"
        ),
        Metanorma::Document::Collection::OutputLayout.new(
          name: "per-route", strategy: "one-entry-per-route",
          path_template: "{slug}.pdf"
        ),
        Metanorma::Document::Collection::OutputLayout.new(
          name: "envelope", strategy: "single-publication",
          path_template: "{root}.pdf"
        ),
        Metanorma::Document::Collection::OutputLayout.new(
          name: "grouped", strategy: "grouped", group_by: "part",
          path_template: "{group}.pdf"
        ),
      ],
      outputs: [
        Metanorma::Document::Collection::OutputConfig.new(
          name: "pdf-documents", kind: "pdf", view: "pages",
          layout: "per-document", destination: "build/pdf"
        ),
        Metanorma::Document::Collection::OutputConfig.new(
          name: "pdf-routes", kind: "pdf", view: "pages",
          layout: "per-route", destination: "build/pdf"
        ),
        Metanorma::Document::Collection::OutputConfig.new(
          name: "pdf-envelope", kind: "pdf", view: "pages",
          layout: "envelope", destination: "build/pdf"
        ),
        Metanorma::Document::Collection::OutputConfig.new(
          name: "pdf-grouped", kind: "pdf", view: "pages",
          layout: "grouped", destination: "build/pdf"
        ),
      ],
    )
    policy = described_class
    expect(policy.per_entry_layout?(configuration, "pdf-documents")).to eq(true)
    expect(policy.per_entry_layout?(configuration, "pdf-routes")).to eq(true)
    expect(policy.per_entry_layout?(configuration, "pdf-envelope")).to eq(false)
    expect(policy.per_entry_layout?(configuration, "pdf-grouped")).to eq(false)
    expect(policy.per_entry_layout?(configuration, "missing")).to be_nil
  end

  it "records the output-destination-relative path of a single emitted PDF" do
    configuration = write("pdf.yaml", <<~YAML)
      schema_version: "1"
      collection: demo
      edition: current
      outputs:
        - name: pdf
          kind: pdf
          view: documents
          layout: complete-edition-envelopes
          destination: editions
    YAML
    extracted = workspace
    extracted.build_options = NextGraph::BuildOptions.new(compile: false)
    step = extracted.step_dir("pdf")
    emitted = File.join(step, "editions", "s4-en", "demo-complete-edition.pdf")
    FileUtils.mkdir_p(File.dirname(emitted))
    File.binwrite(emitted, "%PDF-1.7\n")

    result = action(configuration: configuration, ws: extracted).call
    expect(result.path).to eq(emitted)
    expect(result.root).to be_nil
    expect(result.attributes["relative_path"])
      .to eq("s4-en/demo-complete-edition.pdf")
  end

  it "keeps each per-document PDF's relative path when several are emitted" do
    configuration = write("pdf.yaml", <<~YAML)
      schema_version: "1"
      collection: demo
      edition: current
      outputs:
        - name: pdf
          kind: pdf
          view: documents
          layout: documents
          destination: build/pdf
    YAML
    extracted = workspace
    extracted.build_options = NextGraph::BuildOptions.new(compile: false)
    step = extracted.step_dir("pdf")
    first = File.join(step, "build", "pdf", "demo.pdf")
    second = File.join(step, "build", "pdf", "notes.pdf")
    FileUtils.mkdir_p(File.dirname(first))
    File.binwrite(first, "%PDF-1.7\n")
    File.binwrite(second, "%PDF-1.7\n")

    result = action(configuration: configuration, ws: extracted).call
    expect(result.root).to eq(File.join(step, "build", "pdf"))
    children = result.children.each_with_object({}) do |child, map|
      map[child.attributes["relative_path"]] = child.path
    end
    expect(children).to eq(
      "demo.pdf" => first, "notes.pdf" => second
    )
  end
end
