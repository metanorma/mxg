# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

RSpec.describe "terminology pipeline configuration" do
  let(:fixtures) { File.expand_path("fixtures/terminology", __dir__) }

  around do |example|
    Dir.mktmpdir("mxg-terminology-pipeline") do |dir|
      @dir = dir
      example.run
    end
  end

  def write(relative, content)
    path = File.join(@dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def build_pipeline
    FileUtils.cp_r(File.join(fixtures, "site"), File.join(@dir, "site"))
    write("compile.log", "Error: Term reference to `x` missing: " \
                         "\"x\" is not defined in document\n")
    Open3.capture3("git", "-C", @dir, "init", "-q")
    write("input.yml", <<~YAML)
      schema_version: "1"
      id: terminology-pipeline
      data_sources:
        - {id: site-manifest, file: site/site.yml, kind: file:yaml}
        - {id: compile-log, file: compile.log, kind: file:text}
    YAML
    write("processes.yml", <<~YAML)
      schema_version: "1"
      id: terminology-pipeline-processes
      models:
        - {id: schema-manifest, kind: express:schema-manifest@1}
        - {id: concepts, kind: glossarist:concept-dataset@3}
        - {id: register, kind: glossarist:dataset-register@3}
        - {id: artifacts, kind: glossarist:urn-artifact-set@1}
        - {id: archive, kind: glossarist:gcr-archive@1}
        - {id: concepts-gate, kind: glossarist:terminology-gate@1}
        - {id: term-gate, kind: glossarist:terminology-gate@1}
      processes:
        - id: step-generate-schemas
          processor: terminology
          method: generate-schemas
          input:
            site_manifest: site-manifest
          args:
            exclude_paths: "*_lf.exp"
          output: schema-manifest
        - id: step-extract-terms
          processor: terminology
          method: extract-terms
          input:
            manifest: schema-manifest
          args:
            urn: "urn:example:pipeline:ed-1:en"
          output: concepts
        - id: step-generate-register
          processor: terminology
          method: generate-register
          input:
            manifest: schema-manifest
          args:
            urn: "urn:example:pipeline:ed-1:en:tech:*"
            id: pipeline-express
            ref: "Pipeline EXPRESS Concepts"
          output: register
        - id: step-resolve
          processor: terminology
          method: resolve
          input:
            manifest: schema-manifest
            concepts: concepts
            register: register
          output: artifacts
        - id: step-package-gcr
          processor: terminology
          method: package-gcr
          input:
            concepts: concepts
            register: register
          args:
            shortname: pipeline-express
            version: "1.0.0"
            title: "Pipeline EXPRESS Concepts"
            description: "Concepts from the pipeline fixture"
            created_at: "2026-01-01T00:00:00Z"
          output: archive
        - id: step-dataset-gate
          processor: terminology
          method: dataset-gate
          input:
            dataset: concepts
          output: concepts-gate
        - id: step-term-gate
          processor: terminology
          method: term-reference-gate
          input:
            log: compile-log
          output: term-gate
    YAML
    write("output.yml", <<~YAML)
      schema_version: "1"
      id: terminology-pipeline-output
      outputs:
        - id: concepts-artifact
          processor: files
          method: write
          input:
            model: concepts
          args:
            destination: concepts-out
        - id: register-artifact
          processor: files
          method: write
          input:
            model: register
          args:
            destination: register-out
        - id: archive-artifact
          processor: files
          method: write
          input:
            model: archive
          args:
            destination: archive-out
        - id: artifacts-artifact
          processor: files
          method: write
          input:
            model: artifacts
          args:
            destination: artifacts-out
    YAML
  end

  it "builds the dataset, register, artifacts, archive and gates" do
    build_pipeline
    build = NextGraph::Build.new(
      [File.join(@dir, "input.yml")], out_root: @dir,
      targets: %w[concepts-artifact register-artifact archive-artifact
                  artifacts-artifact],
    )
    build.run

    concepts = Dir[File.join(@dir, "concepts-out/*.yaml")]
      .map { |path| File.basename(path) }.sort
    expect(concepts).to eq(
      %w[legacy_schema.legacy_thing.yaml widget_schema.widget.yaml
         widget_schema.widget_name.yaml],
    )
    register = Glossarist::DatasetRegister.from_file(
      File.join(@dir, "register-out/register.yaml"),
    )
    expect(register.id).to eq("pipeline-express")
    expect(register.sections.map(&:id)).to eq(%w[resources modules])
    expect(File).to exist(File.join(@dir, "archive-out/pipeline-express.gcr"))
    expect(File).to exist(File.join(@dir, "artifacts-out/index.html"))
  end

  it "runs the dataset and term-reference gates as pipeline steps" do
    build_pipeline
    build = NextGraph::Build.new(
      [File.join(@dir, "input.yml")], out_root: @dir,
      targets: %w[concepts-gate term-gate],
    )
    build.run

    concepts_gate = NextGraph::Terminology::GateReport.from_json(
      File.read(File.join(@dir, "build/targets/concepts-gate/gate_report.json")),
    )
    term_gate = NextGraph::Terminology::GateReport.from_json(
      File.read(File.join(@dir, "build/targets/term-gate/gate_report.json")),
    )
    expect(concepts_gate.passed?).to be(true)
    expect(term_gate.passed?).to be(true)
    expect(term_gate.count).to eq(1)
  end
end
