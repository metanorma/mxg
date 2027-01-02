# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::MetanormaCollectionSite do
  let(:dir) { Dir.mktmpdir("collection-site") }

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
      processor: processor, name: "collection-site",
      output: NextGraph::ProcessorOutput.new(
        name: "site", kinds: ["metanorma:site-spa@1"]
      ),
    )
    NextGraph::GraphProcess.new(
      id: "site", processor: processor, method: method,
      args: NextGraph::GraphRecord.new(args.to_a), output: "site"
    )
  end

  def workspace
    NextGraph::GraphWorkspace.new(sample: dir, source_root: dir, out_root: dir)
  end

  def action(configuration:, children: [], args: { "output" => "site_spa" })
    inputs = NextGraph::GraphPortValues.new([
      ["configuration",
       NextGraph::GraphModel.new(id: "config", path: configuration)],
      ["html",
       NextGraph::GraphModel.new(id: "html", kind: "metanorma:html-set@1",
                                 children: children)],
    ])
    described_class.new(process(args), inputs, workspace)
  end

  let(:configuration) do
    write("site.yaml", <<~YAML)
      schema_version: "1"
      collection: demo
      edition: current
      outputs:
        - name: site_spa
          kind: site-spa
          destination: _site
    YAML
  end

  it "reports an empty leaf set as a step error" do
    expect { action(configuration: configuration).call }.to raise_error(
      NextGraph::GraphActionError,
      /metanorma\.collection-site: no leaf document among the html sets/
    )
  end
end
