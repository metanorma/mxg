# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

RSpec.describe NextGraph::GraphLineage do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def config(dir)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: lineage-demo
      data_sources:
        - {id: cfg, file: views.yaml, kind: file:yaml}
    YAML
    write(dir, "views.yaml", <<~YAML)
      schema_version: "1"
      collection: demo
      edition: "1"
      views:
        - name: site-pages
          query: {kind: document}
      layouts:
        - {name: routes, strategy: one-entry-per-route}
      outputs:
        - {name: site_spa, kind: site-spa, view: site-pages, layout: routes, destination: _site}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: lineage-demo-processes
      models:
        - {id: site, kind: metanorma:site-spa@1}
      processes:
        - id: render-site
          processor: metanorma
          method: collection-site
          args: {output: site_spa}
          input: {configuration: cfg}
          output: site
    YAML
    write(dir, "output.yml", <<~YAML)
      schema_version: "1"
      id: lineage-demo-output
      outputs:
        - id: site-out
          processor: files
          method: write
          input: {model: site}
          args: {destination: _site}
    YAML
    input
  end

  it "resolves the projection configuration and emission upstream of an artifact" do
    Dir.mktmpdir("mxg-lineage") do |dir|
      input = config(dir)
      resolver = NextGraph::GraphResolver.new([input])
      workspace = NextGraph::GraphWorkspace.new(sample: dir, source_root: dir,
                                                out_root: dir)
      store = NextGraph::GraphStore.new
      store << NextGraph::GraphModel.new(
        id: "cfg", kind: "file:yaml", path: File.join(dir, "views.yaml"),
      )
      emission = NextGraph::GraphRecord.from(
        "output" => "site_spa", "view" => "site-pages", "layout" => "routes",
        "routes" => [], "entries" => [],
      )
      site = NextGraph::GraphModel.new(
        id: "site", kind: "metanorma:site-spa@1", emission: emission,
      )
      store << site
      artifact = NextGraph::GraphArtifact.new(
        id: "site-out", kind: "metanorma:site-spa@1", destination: "_site",
        root: dir, files: [], output: resolver.output("site-out"),
        model: NextGraph::GraphModel.new(id: "site-out", kind: "metanorma:site-spa@1"),
      )
      record = described_class.new(
        resolver: resolver, workspace: workspace, store: store,
        artifacts: [artifact],
      ).record_for(artifact)

      definition = record["projection"]["definition"]
      expect(definition["configuration"]["path"]).to eq(File.join(dir, "views.yaml"))
      expect(definition["configuration"]["sha256"]).to match(/\A[0-9a-f]{64}\z/)
      expect(definition["output"]).to eq("site_spa")
      expect(definition["view"]).to eq("site-pages")
      expect(definition["layout"]).to eq("routes")
      expect(record["node_set"]["source"]).to eq("model-tree")
      expect(record["inputs"].map { |item| item["target"] }).to eq(["site"])
    end
  end
end
