# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe "mxg preview" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  # run a CLI command in-process, capturing stdout; returns [output, error]
  def run_cli(*args)
    original = $stdout
    $stdout = StringIO.new
    error = nil
    begin
      NextGraph::CLI.start(args)
    rescue StandardError => e
      error = e
    end
    [$stdout.string, error]
  ensure
    $stdout = original
  end

  def write_config(dir)
    write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: demo
      data_sources:
        - {id: data-a, file: a.yaml, kind: file:yaml}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: demo-processes
      models:
        - {id: out-a, kind: file:metanorma+adoc}
      processes:
        - id: render-a
          processor: datastruct
          method: data2text
          input:
            data: data-a
          output: out-a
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
    YAML
    write(dir, "a.yaml", "title: A\nvalue: 1\n")
    File.join(dir, "input.yml")
  end

  it "builds, reuses the cache on the next run and rebuilds changed inputs" do
    Dir.mktmpdir("mxg-preview-cli") do |dir|
      input = write_config(dir)

      output, error = run_cli("preview", input)
      expect(error).to be_nil
      expect(output).to include("preview: revision 1: rebuilt, status ok")
      expect(output).to include("preview: overlay #{File.join(dir, 'build', 'preview', 'overlay.json')}")
      expect(output).to include("preview: artifact out-a (file:metanorma+adoc) -> out-a")
      expect(File.read(File.join(dir, "out-a", "a.adoc"))).to include("value")
      state = JSON.parse(File.read(File.join(dir, "build", "preview", "state.json")))
      expect(state).to include(
        "revision" => 1, "status" => "ok", "artifacts" => ["out-a"]
      )
      overlay = JSON.parse(File.read(File.join(dir, "build", "preview", "overlay.json")))
      expect(overlay["summary"]).to eq("errors" => 0, "warnings" => 0)
      expect(overlay["artifacts"].first).to include(
        "id" => "out-a", "destination" => "out-a"
      )

      output, error = run_cli("preview", input)
      expect(error).to be_nil
      expect(output).to include("preview: revision 1: rebuilt, status ok")
      expect(output).to include("target out-a (datastruct.data2text): file:metanorma+adoc [cached]")

      File.write(File.join(dir, "a.yaml"), "title: A\nvalue: 2\n")
      output, error = run_cli("preview", input)
      expect(error).to be_nil
      expect(output).to include("preview: revision 1: rebuilt, status ok")
      expect(File.read(File.join(dir, "out-a", "a.adoc"))).to include("2")
    end
  end

  it "prints the machine-readable preview result with --json" do
    Dir.mktmpdir("mxg-preview-cli-json") do |dir|
      input = write_config(dir)

      output, error = run_cli("preview", input, "--json")

      expect(error).to be_nil
      document = JSON.parse(output)
      expect(document).to include(
        "rebuilt" => true, "revision" => 1, "status" => "ok", "error" => nil
      )
      expect(document["overlay"]["state"]["revision"]).to eq(1)
      expect(document["overlay"]["artifacts"].first["id"]).to eq("out-a")
    end
  end

  it "fails with the diagnostic when the build fails and writes the failure overlay" do
    Dir.mktmpdir("mxg-preview-cli-fail") do |dir|
      input = write_config(dir)
      processes = File.join(dir, "processes.yml")
      File.write(processes, File.read(processes).sub("data: data-a", "data: missing-target"))

      output, error = run_cli("preview", input)

      expect(error).to be_a(NextGraph::GraphValidationError)
      expect(output).to include("preview: revision 1: rebuilt, status failed")
      expect(output).to include("unknown target")
      overlay = JSON.parse(File.read(File.join(dir, "build", "preview", "overlay.json")))
      expect(overlay["state"]["status"]).to eq("failed")
      expect(overlay["summary"]["errors"]).to be >= 1
    end
  end

  it "fails a preview under a strict budget policy" do
    Dir.mktmpdir("mxg-preview-cli-budget") do |dir|
      input = write_config(dir)
      budget = write(dir, "budget.yml", <<~YAML)
        schema_version: "1"
        cold_build_ms: 0
        strict: true
      YAML

      output, error = run_cli("preview", input, "--budget", budget)

      expect(error).to be_a(NextGraph::GraphExecutionError)
      expect(error.diagnostics.map(&:code)).to include("mxg:budget/cold-build-exceeded")
      expect(output).to include("preview: revision 1: rebuilt, status failed")
      expect(output).to include("error: cold build duration")
      overlay = JSON.parse(File.read(File.join(dir, "build", "preview", "overlay.json")))
      expect(overlay["budget"]["result"]["status"]).to eq("exceeded")
      expect(overlay["state"]["status"]).to eq("failed")
    end
  end

  it "watches with bounded options and reports the settled build" do
    Dir.mktmpdir("mxg-preview-cli-watch") do |dir|
      input = write_config(dir)

      output, error = run_cli(
        "preview", input, "--watch", "--interval", "0",
        "--settle-polls", "0", "--max-builds", "1"
      )

      expect(error).to be_nil
      expect(output).to include("preview: revision 1: rebuilt, status ok")
      expect(File.read(File.join(dir, "build", "preview", "revision"))).to eq("1\n")
    end
  end
end
