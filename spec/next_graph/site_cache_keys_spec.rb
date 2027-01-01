# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

# A content-sensitive site step for the executor cache spec: its cache key
# folds the content digests of the leaf targets' output files into the
# process key (the hook metanorma.collection-site uses), and its output
# records the leaf content it read.
class SiteCacheSpecAction < NextGraph::GraphProcessAction
  method_name "site"

  def self.cache_input_digest(workspace, process)
    NextGraph::CollectionAction.leaf_output_digest(workspace, process)
  end

  def call
    target = NextGraph::CollectionAction.leaf_output_targets(process).first
    dir = workspace.target_dir(target)
    files = valid_files(dir)
    content = files.map { |file| File.read(file) }.join("\n")
    NextGraph::GraphModel.new(
      id: result_id, kind: result_kind,
      content: "#{NextGraph::GraphSourceDigest.digest(dir)}:#{content}",
      provenance: provenance,
    )
  end

  private

  def valid_files(dir)
    return [] unless File.directory?(dir)

    NextGraph::GraphCanonical.directory_files(dir)
                             .map { |relative| File.join(dir, relative) }
  end
end

class SiteCacheSpecProcessor < NextGraph::Processor
  processor_name "site-cache-spec"
  actions SiteCacheSpecAction
end

# Content-sensitive site target cache keys (metanorma/mxg#131): a site
# target's cache key and its freshness key include the content digests of
# the leaf targets' output files, so replacing a leaf's outputs (or its
# cache entry) under an unchanged upstream key invalidates the rendered
# site, while an unchanged warm cache still hits.
RSpec.describe "content-sensitive site cache keys" do
  let(:dir) { Dir.mktmpdir("mxg-site-cache") }

  after { FileUtils.remove_entry(dir) }

  def write(relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def quiet
    original = $stdout
    $stdout = StringIO.new
    yield
  ensure
    $stdout = original
  end

  def workspace
    NextGraph::GraphWorkspace.new(sample: dir, source_root: dir, out_root: dir)
  end

  def site_process(processor:, method_name:, input:, args: nil)
    method = NextGraph::ProcessorMethod.new(
      processor: processor, name: method_name,
      output: NextGraph::ProcessorOutput.new(
        name: "site", kinds: ["metanorma:site-spa@1"]
      ),
    )
    NextGraph::GraphProcess.new(
      id: "render-site", processor: processor, method: method,
      input: NextGraph::GraphRecord.from(input),
      args: args || NextGraph::GraphRecord.new,
      output: "site",
    )
  end

  def run_site(dag, resolver, ws)
    cache = NextGraph::GraphCache.new(ws.cache_dir)
    executor = NextGraph::GraphExecutor.new(resolver, ws, cache: cache)
    quiet { executor.run(dag) }
    executor
  end

  it "digests only the leaf targets' output files for metanorma.collection-site" do
    write("build/targets/leaf-41/document.presentation.xml", "<doc>41</doc>")
    write("build/targets/leaf-42/document.presentation.xml", "<doc>42</doc>")
    write("build/targets/schema-set-44/plain_schemas/a.exp",
          "SCHEMA a; END_SCHEMA;\n")
    write("build/targets/config/views.yaml", "views: []\n")
    write("build/targets/graph/graph.json", "{}\n")
    processor = NextGraph::MetanormaProcessor.new(name: "metanorma")
    process = site_process(
      processor: processor, method_name: "collection-site",
      input: {
        "html" => ["leaf-41", "leaf-42"],
        "schema_sets" => "schema-set-44",
        "configuration" => "config",
        "graph" => "graph",
      },
    )
    ws = workspace

    digest = NextGraph::MetanormaCollectionSite.cache_input_digest(ws, process)
    expect(digest.keys).to eq(%w[leaf-41 leaf-42 schema-set-44])
    expect(digest["leaf-41"])
      .to eq(NextGraph::GraphSourceDigest.digest(ws.target_dir("leaf-41")))
    expect(digest["schema-set-44"])
      .to eq(NextGraph::GraphSourceDigest.digest(ws.target_dir("schema-set-44")))
    expect(NextGraph::MetanormaCollectionSite.cache_input_digest(ws, process))
      .to eq(digest)

    File.write(File.join(ws.target_dir("leaf-41"), "document.presentation.xml"),
               "<doc>41 changed</doc>")
    updated = NextGraph::MetanormaCollectionSite.cache_input_digest(ws, process)
    expect(updated["leaf-41"]).not_to eq(digest["leaf-41"])
    expect(updated["leaf-42"]).to eq(digest["leaf-42"])
    expect(updated["schema-set-44"]).to eq(digest["schema-set-44"])

    FileUtils.rm_rf(ws.target_dir("leaf-42"))
    missing = NextGraph::MetanormaCollectionSite.cache_input_digest(ws, process)
    expect(missing["leaf-42"]).to eq("missing")
    expect(NextGraph::MetanormaCollectionSite.cache_input_digest(nil, process))
      .to be_nil
    expect(NextGraph::MetanormaCollectionSite.cache_input_digest(ws, nil))
      .to be_nil
  end

  it "folds the leaf output digests into the collection-site process key" do
    write("input.yml", <<~YAML)
      schema_version: "1"
      id: site-cache
      data_sources:
        - {id: leaf-41, file: leaf-41.yaml, kind: file:yaml}
        - {id: schema-set-44, file: schema-set-44.yaml, kind: file:yaml}
        - {id: configuration, file: views.yaml, kind: file:yaml}
        - {id: graph, file: graph.yaml, kind: file:yaml}
    YAML
    write("leaf-41.yaml", "leaf: 41\n")
    write("schema-set-44.yaml", "set: 44\n")
    write("views.yaml", "views: []\n")
    write("graph.yaml", "graph: {}\n")
    resolver = NextGraph::GraphResolver.new([File.join(dir, "input.yml")])
    processor = NextGraph::MetanormaProcessor.new(name: "metanorma")
    process = site_process(
      processor: processor, method_name: "collection-site",
      input: {
        "graph" => "graph",
        "configuration" => "configuration",
        "html" => "leaf-41",
        "schema_sets" => "schema-set-44",
      },
      args: NextGraph::GraphRecord.from("output" => "site_spa"),
    )
    site_target = NextGraph::GraphTarget.new("site", "metanorma:site-spa@1")
    site_target.add_producer(process)
    nodes = %w[leaf-41 schema-set-44 configuration graph].map do |id|
      NextGraph::GraphDagNode.new(resolver.target(id), nil, [])
    end
    nodes << NextGraph::GraphDagNode.new(site_target, process,
                                         process.required_targets)
    dag = NextGraph::GraphDag.new(nodes)
    ws = workspace
    write("build/targets/leaf-41/document.presentation.xml", "<doc>v1</doc>")
    write("build/targets/schema-set-44/plain_schemas/a.exp",
          "SCHEMA a; END_SCHEMA;\n")

    first = NextGraph::GraphExecutor.new(resolver, ws).keys(dag)
    warm = NextGraph::GraphExecutor.new(resolver, ws).keys(dag)
    expect(warm).to eq(first)

    File.write(File.join(ws.target_dir("leaf-41"), "document.presentation.xml"),
               "<doc>v2</doc>")
    changed = NextGraph::GraphExecutor.new(resolver, ws).keys(dag)
    expect(changed["site"]).not_to eq(first["site"])
    expect(changed["leaf-41"]).to eq(first["leaf-41"])
    expect(changed["schema-set-44"]).to eq(first["schema-set-44"])
  end

  it "keys the site freshness gate on the leaf output files too" do
    processor = NextGraph::MetanormaProcessor.new(name: "metanorma")
    process = site_process(
      processor: processor, method_name: "collection-site",
      input: { "html" => "leaf-41", "schema_sets" => "schema-set-44" },
    )
    ws = workspace
    leaf_file = write("build/targets/leaf-41/document.presentation.xml",
                      "<doc>v1</doc>")
    write("build/targets/schema-set-44/plain_schemas/a.exp",
          "SCHEMA a; END_SCHEMA;\n")
    write("build/targets/configuration/views.yaml", "views: []\n")
    source = write("documents/part/document.adoc", "= Part\n")
    out = File.join(dir, "_site")
    FileUtils.mkdir_p(out)
    File.write(File.join(out, "index.html"), "<html/>")

    freshness = lambda do
      NextGraph::SiteBuild.new(
        root: dir, output_directory: out, exclude: [ws.work],
        inputs: NextGraph::CollectionAction.leaf_output_files(ws, process),
      )
    end
    leaf_files = NextGraph::CollectionAction.leaf_output_files(ws, process)
    expect(leaf_files).to include(leaf_file)
    expect(leaf_files).not_to include(
      File.join(ws.target_dir("configuration"), "views.yaml")
    )
    expect(freshness.call.current?).to be(false)
    freshness.call.record
    expect(freshness.call.current?).to be(true)

    # replacing the leaf output invalidates the recorded site even though
    # the source tree did not change
    File.write(leaf_file, "<doc>v2</doc>")
    expect(freshness.call.current?).to be(false)
    freshness.call.record
    expect(freshness.call.current?).to be(true)

    # a source tree change invalidates it as before
    File.write(source, "= Part changed\n")
    expect(freshness.call.current?).to be(false)
  end

  it "invalidates a cached site when its leaf output files change and warm-hits when unchanged" do
    write("input.yml", <<~YAML)
      schema_version: "1"
      id: site-cache-spec
      data_sources:
        - {id: leaf-a, file: leaf.yaml, kind: file:yaml}
    YAML
    write("leaf.yaml", "leaf: a\n")
    resolver = NextGraph::GraphResolver.new([File.join(dir, "input.yml")])
    ws = workspace
    processor = SiteCacheSpecProcessor.new(name: "site-cache-spec")
    process = site_process(
      processor: processor, method_name: "site",
      input: { "html" => "leaf-a" },
    )
    leaf_target = resolver.target("leaf-a")
    site_target = NextGraph::GraphTarget.new("site", "metanorma:site-spa@1")
    site_target.add_producer(process)
    dag = NextGraph::GraphDag.new([
      NextGraph::GraphDagNode.new(leaf_target, nil, []),
      NextGraph::GraphDagNode.new(site_target, process, ["leaf-a"]),
    ])
    leaf_file = write("build/targets/leaf-a/document.presentation.xml",
                      "<doc>v1</doc>")

    cold = run_site(dag, resolver, ws)
    site_step = cold.steps.find { |step| step.target == "site" }
    expect(site_step.status).to eq("built")
    expect(cold.store["site"].content).to include("<doc>v1</doc>")
    key = cold.node_keys["site"]

    warm = run_site(dag, resolver, ws)
    expect(warm.steps.find { |step| step.target == "site" }.status)
      .to eq("cached")
    expect(warm.cache_built).to eq(0)
    expect(warm.node_keys["site"]).to eq(key)
    expect(warm.store["site"].content).to eq(cold.store["site"].content)

    # replace the leaf output under the same upstream key (the part-41
    # rerender scenario): the site key changes and the site re-renders
    File.write(leaf_file, "<doc>v2</doc>")
    replaced = run_site(dag, resolver, ws)
    site_step = replaced.steps.find { |step| step.target == "site" }
    expect(site_step.status).to eq("built")
    expect(replaced.node_keys["leaf-a"]).to eq(cold.node_keys["leaf-a"])
    expect(replaced.node_keys["site"]).not_to eq(key)
    expect(replaced.store["site"].content).to include("<doc>v2</doc>")
    replaced_key = replaced.node_keys["site"]

    warm_again = run_site(dag, resolver, ws)
    expect(warm_again.steps.find { |step| step.target == "site" }.status)
      .to eq("cached")
    expect(warm_again.node_keys["site"]).to eq(replaced_key)
  end
end
