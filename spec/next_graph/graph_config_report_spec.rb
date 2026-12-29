# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::GraphConfigReport do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  # a config with an include (component pipeline) and an expansion over one
  # member data source: the resolved config must carry the component
  # declaration origins on the expanded model/process
  def write_expanded_config(dir)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: expanded
      data_sources:
        - {id: doc/source, file: doc.adoc, kind: file:metanorma+adoc}
    YAML
    pipeline = write(dir, "components/pipeline.yml", <<~YAML)
      schema_version: "1"
      id: expanded-components
      components:
        - id: parse-item
          inputs:
            source:
              kind: file:metanorma+adoc
          outputs:
            document: parsed
          models:
            - {id: parsed, kind: ceradoc:document@1}
          processes:
            - id: parse
              processor: ceradoc
              method: parse
              input:
                source: $in.source
              output: parsed
    YAML
    processes = write(dir, "processes.yml", <<~YAML)
      include:
        - components/pipeline.yml
      schema_version: "1"
      id: expanded-processes
      models:
        - {id: document-html, kind: file:metanorma+html}
      processes:
        - id: compile
          processor: metanorma
          method: html
          input:
            document: "$expansion.items.document"
          output: document-html
      expansions:
        - id: items
          component: parse-item
          members:
            - doc
    YAML
    output = write(dir, "output.yml", <<~YAML)
      schema_version: "1"
      id: expanded-output
      outputs:
        - id: document-html
          processor: files
          method: write
          input:
            model: document-html
          args:
            destination: build
    YAML
    write(dir, "doc.adoc", "= Document\n")
    { input: input, pipeline: pipeline, processes: processes, output: output }
  end

  it "resolves includes and expansions and keeps declaration origins" do
    Dir.mktmpdir("mxg-report") do |dir|
      paths = write_expanded_config(dir)
      loader = NextGraph::GraphConfigLoader.new([paths[:input]])
      report = described_class.new(loader)

      document = JSON.parse(report.render_json)

      expect(document["documents"]).to include(
        paths[:input], paths[:processes], paths[:output], paths[:pipeline]
      )
      source = document["data_sources"].find { |item| item["id"] == "doc/source" }
      expect(source["origin"]).to eq("#{paths[:input]}:4")

      process = document["processes"].find { |item| item["id"] == "items/doc/parse" }
      expect(process["origin"]).to eq("#{paths[:pipeline]}:13")
      expect(process["inputs"]).to eq("source" => "doc/source")
      expect(process["output"]).to eq("items/doc/parsed")

      model = document["models"].find { |item| item["id"] == "items/doc/parsed" }
      expect(model["origin"]).to eq("#{paths[:pipeline]}:11")

      expect(document["expansions"].map { |item| item["id"] }).to eq(["items"])
      expect(document["expansions"].first["origin"]).to eq("#{paths[:processes]}:15")
    end
  end

  it "renders the resolved configuration with origins as text" do
    Dir.mktmpdir("mxg-report") do |dir|
      paths = write_expanded_config(dir)
      report = described_class.new(NextGraph::GraphConfigLoader.new([paths[:input]]))

      text = report.render_text

      expect(text).to include("config: #{paths[:input]}")
      expect(text).to include("  items/doc/parse (ceradoc.parse) -> items/doc/parsed " \
                              "@ #{paths[:pipeline]}:13")
      expect(text).to include("  doc/source (file:metanorma+adoc) file=doc.adoc " \
                              "@ #{paths[:input]}:4")
      expect(text).to include("  items component=parse-item members=doc " \
                              "@ #{paths[:processes]}:15")
    end
  end

  it "validates the expanded configuration against the graph" do
    Dir.mktmpdir("mxg-report") do |dir|
      paths = write_expanded_config(dir)
      resolver = NextGraph::GraphResolver.new([paths[:input]])
      validator = NextGraph::GraphValidator.new(resolver)

      expect(validator.valid?).to be(true)
      expect(validator.diagnostics).to eq([])
    end
  end
end
