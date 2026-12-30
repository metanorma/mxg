# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe NextGraph::GraphSelection do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def write_config(dir)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: demo
      data_sources:
        - {id: data-a, file: a.yaml, kind: file:yaml}
        - {id: data-b, file: b.yaml, kind: file:yaml}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: demo-processes
      models:
        - {id: out-a, kind: file:metanorma+adoc}
        - {id: out-b, kind: file:metanorma+adoc}
        - {id: unused, kind: file:metanorma+adoc}
      processes:
        - id: render-a
          processor: datastruct
          method: data2text
          input:
            data: data-a
          output: out-a
        - id: render-b
          processor: datastruct
          method: data2text
          input:
            data: data-b
          output: out-b
        - id: render-unused
          processor: datastruct
          method: data2text
          input:
            data: data-b
          output: unused
    YAML
    write(dir, "output.yml", <<~YAML)
      schema_version: "1"
      id: demo-output
      outputs:
        - id: out-a
          processor: files
          method: write
          input:
            model: out-a
          args:
            destination: out-a
        - id: out-b
          processor: files
          method: write
          input:
            model: out-b
          args:
            destination: out-b
    YAML
    write(dir, "a.yaml", "title: A\nvalue: 1\n")
    write(dir, "b.yaml", "title: B\nvalue: 2\n")
    input
  end

  def selection_for(input, targets)
    resolver = NextGraph::GraphResolver.new([input])
    dag = resolver.dag(targets)
    NextGraph::GraphSelection.build(
      resolver: resolver, dag: dag, targets: targets,
    )
  end

  def selection_report(selection, input)
    NextGraph::GraphBuildReport.new(
      config_paths: [input], selection: selection,
      diagnostic_report: NextGraph::GraphDiagnosticReport.new(config_paths: [input]),
    ).report["selection"]
  end

  it "reports selected and omitted nodes with their reasons for a filtered build" do
    Dir.mktmpdir("mxg-selection") do |dir|
      input = write_config(dir)
      selection = selection_for(input, ["out-a"])
      report = selection_report(selection, input)
      expect(report["requested"]).to eq(["out-a"])
      selected = report["selected"].each_with_object({}) do |entry, map|
        map[entry["target"]] = entry
      end
      expect(selected["out-a"]).to include(
        "reason" => "requested", "source" => false
      )
      expect(selected["data-a"]).to include(
        "reason" => "dependency", "source" => true
      )
      expect(selected.keys).not_to include("out-b", "data-b", "unused")

      omitted = report["omitted"].each_with_object({}) do |entry, map|
        map[entry["target"]] = entry
      end
      expect(omitted["out-b"]).to include("reason" => "not-requested")
      expect(omitted["data-b"]).to include("reason" => "not-requested")
      expect(omitted["unused"]).to include("reason" => "not-requested")

      expect(report["outputs_selected"]).to eq([
        {
          "id" => "out-a", "kind" => "file:adoc",
          "destination" => "out-a", "reason" => "requested",
        },
      ])
      expect(report["outputs_omitted"]).to eq([
        {
          "id" => "out-b", "kind" => "file:adoc",
          "destination" => "out-b", "reason" => "not-requested",
        },
      ])
    end
  end

  it "marks default-build selections and unreferenced targets with reasons" do
    Dir.mktmpdir("mxg-selection-default") do |dir|
      input = write_config(dir)
      selection = selection_for(input, nil)
      report = selection_report(selection, input)
      expect(report["requested"]).to eq([])
      selected = report["selected"].each_with_object({}) do |entry, map|
        map[entry["target"]] = entry
      end
      expect(selected["out-a"]["reason"]).to eq("required-by-output")
      expect(selected["out-b"]["reason"]).to eq("required-by-output")
      expect(selected["data-a"]["reason"]).to eq("dependency")

      omitted = report["omitted"].each_with_object({}) do |entry, map|
        map[entry["target"]] = entry
      end
      expect(omitted.keys).to eq(["unused"])
      expect(omitted["unused"]["reason"]).to eq("unreferenced")

      expect(report["outputs_selected"].map { |item| item["reason"] })
        .to eq(["default", "default"])
      expect(report["outputs_omitted"]).to eq([])
    end
  end

  it "serializes through lutaml-model with explicit empty lists when reported" do
    selection = NextGraph::GraphSelection.new(
      schema_version: "1", requested: [], selected: [], omitted: [],
      outputs_selected: [], outputs_omitted: [],
    )
    expect(selection.to_hash).to be_a(Hash)
    expect(selection.to_hash["schema_version"]).to eq("1")
    report = NextGraph::GraphBuildReport.new(
      config_paths: [], selection: selection,
      diagnostic_report: NextGraph::GraphDiagnosticReport.new(config_paths: []),
    ).report
    expect(report["selection"]["omitted"]).to eq([])
  end
end
