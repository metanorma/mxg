# frozen_string_literal: true

require "json"
require "spec_helper"
require "tmpdir"

RSpec.describe NextGraph::DatastructData2text do
  around do |example|
    Dir.mktmpdir("mxg-datastruct-action") do |dir|
      @dir = dir
      example.run
    end
  end

  def call_action(data_path, args = {})
    input = File.join(@dir, "input.yml")
    File.write(input, <<~YAML)
      schema_version: "1"
      id: datastruct-action
      data_sources: []
    YAML
    loader = NextGraph::GraphConfigLoader.new([input])
    processor = loader.processors["datastruct"]
    method = processor.method("data2text")
    process = NextGraph::GraphProcess.new(
      id: "step", processor: processor, method: method,
      input: NextGraph::GraphRecord.from("data" => "data"),
      args: method.resolve_args(NextGraph::GraphRecord.from(args)),
      output: "out",
    )
    workspace = NextGraph::GraphWorkspace.new(
      sample: @dir, source_root: @dir, out_root: @dir,
    )
    source = NextGraph::GraphModel.new(
      id: "source", kind: "file:yaml", path: data_path,
    )
    ports = NextGraph::GraphPortValues.new("data" => source)
    method.action.new(process, ports, workspace).call
  end

  it "renders YAML data through the datastruct plugin Liquid renderer" do
    data = File.join(@dir, "data.yaml")
    File.write(data, "name: spaghetti\nitems:\n  a: alpha\n  b: beta\n")
    template = File.join(@dir, "template.liquid")
    File.write(template, "{{ name }}:{{ items.a }};")

    model = call_action(data, "template" => template, "format" => "md")

    expect(model.kind).to eq("file:md")
    expect(model.content).to eq("spaghetti:alpha;")
    expect(File.basename(model.path)).to eq("data.md")
    expect(File.read(model.path)).to eq(model.content)
  end

  it "renders JSON data as a source literal without a template" do
    data = File.join(@dir, "data.json")
    File.write(data, '{"name":"spaghetti"}')

    model = call_action(data)

    expect(model.kind).to eq("file:metanorma+adoc")
    expect(JSON.parse(model.content)).to eq("name" => "spaghetti")
    expect(File.basename(model.path)).to eq("data.adoc")
  end

  it "raises GraphActionError when the template file is missing" do
    data = File.join(@dir, "data.yaml")
    File.write(data, "name: spaghetti\n")

    expect do
      call_action(data, "template" => File.join(@dir, "missing.liquid"))
    end.to raise_error(NextGraph::GraphActionError, /template not found/)
  end
end
