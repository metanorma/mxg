# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe "NextGraph preview options and budgets" do
  def write(dir, relative, content)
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

  it "loads typed preview options from YAML" do
    Dir.mktmpdir("mxg-preview-options") do |dir|
      path = write(dir, "preview.yml", <<~YAML)
        out_root: out
        targets: [out-a]
        cache: false
        watch: true
        interval: 0.5
        settle_polls: 2
        max_builds: 3
        budget: budget.yml
      YAML
      options = NextGraph::GraphPreviewOptions.from_yaml(File.read(path))
      expect(options.out_root).to eq("out")
      expect(options.targets).to eq(["out-a"])
      expect(options.cache).to be(false)
      expect(options.watch).to be(true)
      expect(options.interval).to eq(0.5)
      expect(options.settle_polls).to eq(2)
      expect(options.max_builds).to eq(3)
      expect(options.budget).to eq("budget.yml")
      hash = options.to_hash
      expect(hash).to include("out_root" => "out", "targets" => ["out-a"])
      expect(hash["cache"]).to be(false)
    end
  end

  it "runs a preview from typed options with an out_root, target filter and budget" do
    Dir.mktmpdir("mxg-preview-opts-build") do |dir|
      input = write_config(dir)
      budget = write(dir, "budget.yml", <<~YAML)
        schema_version: "1"
        cold_build_ms: 0
        targets:
          - target: out-a
            max_ms: 0
      YAML
      options = NextGraph::GraphPreviewOptions.new(
        out_root: File.join(dir, "custom-out"), targets: ["out-a"],
        budget: budget,
      )
      preview = NextGraph::GraphPreview.new([input], options: options)
      expect(preview.out_root).to eq(File.join(dir, "custom-out"))
      expect(preview.targets).to eq(["out-a"])

      result = quiet { preview.build }
      expect(result.rebuilt?).to be(true)
      expect(result.status).to eq("ok")
      expect(result.artifacts.map(&:id)).to eq(["out-a"])
      expect(File.file?(File.join(dir, "custom-out", "out-a", "a.adoc"))).to be(true)
      expect(result.budget_evaluation).not_to be_nil
      expect(result.budget_evaluation.result.status).to eq("exceeded")
      expect(result.diagnostics.map(&:code))
        .to include("mxg:budget/cold-build-exceeded", "mxg:budget/target-exceeded")
      overlay = JSON.parse(File.read(preview.overlay_path))
      expect(overlay["budget"]["result"]["status"]).to eq("exceeded")
      expect(overlay["summary"]["warnings"]).to be >= 2
      expect(result.report["budget"]["result"]["status"]).to eq("exceeded")
    end
  end

  it "fails a preview under a strict budget" do
    Dir.mktmpdir("mxg-preview-strict-budget") do |dir|
      input = write_config(dir)
      budget = write(dir, "budget.yml", <<~YAML)
        schema_version: "1"
        cold_build_ms: 0
        strict: true
      YAML
      preview = NextGraph::GraphPreview.new([input], budget: budget)
      result = quiet { preview.build }
      expect(result.failed?).to be(true)
      expect(result.status).to eq("failed")
      expect(result.diagnostics.map(&:severity)).to include("error")
      expect(result.diagnostics.map(&:code)).to include("mxg:budget/cold-build-exceeded")
      overlay = JSON.parse(File.read(preview.overlay_path))
      expect(overlay["state"]["status"]).to eq("failed")
      expect(overlay["summary"]["errors"]).to be >= 1
    end
  end

  it "uses the watch bounds from typed options" do
    Dir.mktmpdir("mxg-preview-opts-watch") do |dir|
      input = write_config(dir)
      options = NextGraph::GraphPreviewOptions.new(
        interval: 0, settle_polls: 0, max_builds: 1,
      )
      preview = NextGraph::GraphPreview.new([input], options: options)
      result = quiet { preview.watch }
      expect(preview.revision).to eq(1)
      expect(result.rebuilt?).to be(true)
    end
  end
end
