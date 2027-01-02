# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe NextGraph::CLI do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def scaffold(dir, id: "test")
    NextGraph::ConfigScaffold.new(dir: dir, id: id).write
    File.join(dir, "input.yml")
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

  describe "the default invocation" do
    it "routes a config path to the hidden run task" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = scaffold(dir)

        output, error = run_cli(input, "--check")

        expect(error).to be_nil
        expect(output).to include("validate: ok (2 steps, 3 targets)")
        expect(output).to include("plan: document-parsed -> document-html")
      end
    end

    it "routes leading options to the default run task" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = scaffold(dir)

        output, error = run_cli("--check", input)

        expect(error).to be_nil
        expect(output).to include("plan: document-parsed -> document-html")
      end
    end
  end

  describe "mxg validate" do
    it "reports ok for a valid config" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = scaffold(dir)

        output, error = run_cli("validate", input)

        expect(error).to be_nil
        expect(output).to include("validate: ok (2 steps, 3 targets)")
      end
    end

    it "reports positioned diagnostics and raises on an invalid config" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = scaffold(dir)
        processes_path = File.join(dir, "processes.yml")
        File.write(
          processes_path,
          File.read(processes_path).sub("source: document", "source: missing-target")
        )

        output, error = run_cli("validate", input)

        expect(error).to be_a(NextGraph::GraphValidationError)
        expect(output).to include("error: #{processes_path}:10: step parse-document: " \
                                  "port source refs unknown target \"missing-target\"")
      end
    end

    it "rejects an unreadable config with a positioned config error" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = write(dir, "input.yml", "schema_version: \"1\"\ndata_sources: [\n")

        output, error = run_cli("validate", input)

        expect(error).to be_a(NextGraph::GraphConfigError)
        expect(error.origin.path).to eq(input)
        expect(error.message).to include(input)
        expect(output).to eq("")
      end
    end
  end

  describe "mxg plan" do
    it "prints the resolved plan without executing it" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = scaffold(dir)

        output, error = run_cli("plan", input)

        expect(error).to be_nil
        expect(output).to include("plan: document-parsed -> document-html")
        expect(output).to include("document (file:metanorma+adoc) source")
        expect(output).to include("document-parsed (ceradoc:document@1) <- parse-document")
      end
    end

    it "prints a machine-readable JSON plan with --json" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = scaffold(dir)

        output, error = run_cli("plan", input, "--json")

        expect(error).to be_nil
        document = JSON.parse(output)
        expect(document["valid"]).to be(true)
        expect(document["plan"]).to eq(%w[document document-parsed document-html])
        expect(document["nodes"].map { |node| node["id"] })
          .to eq(%w[document document-parsed document-html])
        source = document["nodes"].first
        expect(source["source"]).to be(true)
        expect(source["kind"]).to eq("file:metanorma+adoc")
        expect(source["origin"]).to eq("#{input}:6")
        expect(document["processes"].map { |process| process["id"] })
          .to eq(%w[parse-document compile-document])
        expect(document["artifacts"].map { |artifact| artifact["id"] })
          .to eq(["document-html"])
        expect(document["diagnostics"]).to eq([])
      end
    end

    it "prints the declared projections with their bindings in plan --json" do
      Dir.mktmpdir("mxg-cli") do |dir|
        fixture = File.expand_path("fixtures/projection-pilot", __dir__)
        FileUtils.cp_r(Dir.glob(File.join(fixture, "*")), dir)
        input = File.join(dir, "build.yml")

        output, error = run_cli("plan", input, "--json",
                                "--target", "collection-graph")

        expect(error).to be_nil
        document = JSON.parse(output)
        expect(document["plan"]).to eq(%w[demo-doc parsed-document rendering
                                          collection-graph])
        expect(document["projections"].map { |item| item["name"] })
          .to eq(["pilot-pages"])
        projection = document["projections"].first
        expect(projection["source"]).to eq("config")
        expect(projection["bindings"]).to include("edition" => "1")
        expect(projection["definition"]["emit"].map { |emit| emit["kind"] })
          .to eq(%w[site-spa site-static pdf])
        expect(projection["definition"]["fidelity"]["preserves"])
          .to include("anchors", "links", "semantics")

        text, text_error = run_cli("plan", input, "--target", "collection-graph")
        expect(text_error).to be_nil
        expect(text).to include("projections:")
        expect(text).to include("pilot-pages (config): emits site-spa, site-static, pdf")
      end
    end

    it "emits a machine-readable failure document and raises on errors" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = scaffold(dir)
        processes_path = File.join(dir, "processes.yml")
        File.write(
          processes_path,
          File.read(processes_path).sub("source: document", "source: missing-target")
        )

        output, error = run_cli("plan", input, "--json")

        expect(error).to be_a(NextGraph::GraphValidationError)
        document = JSON.parse(output)
        expect(document["valid"]).to be(false)
        diagnostic = document["diagnostics"].first
        expect(diagnostic["severity"]).to eq("error")
        expect(diagnostic["position"]).to eq("#{processes_path}:10")
        expect(diagnostic["message"]).to include("unknown target \"missing-target\"")
      end
    end
  end

  describe "mxg build" do
    it "builds through the existing build path (--check prints the plan and stops)" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = scaffold(dir)

        output, error = run_cli("build", input, "--check")

        expect(error).to be_nil
        expect(output).to include("validate: ok (2 steps, 3 targets)")
        expect(output).to include("plan: document-parsed -> document-html")
      end
    end
  end

  describe "mxg config show" do
    it "shows the resolved configuration with origins" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = scaffold(dir)

        output, error = run_cli("config", "show", "--resolved", input)
        expect(error).to be_nil
        expect(output).to include("documents:")
        expect(output).to include(File.join(dir, "processes.yml"))
        expect(output).to include("data_sources (1):")
        expect(output).to include("document (file:metanorma+adoc) file=document.adoc @ #{input}:6")
        expect(output).to include("parse-document (ceradoc.parse) -> document-parsed")

        json_output, json_error = run_cli("config", "show", "--resolved", "--json", input)
        expect(json_error).to be_nil
        document = JSON.parse(json_output)
        expect(document["config"]).to eq([input])
        expect(document["documents"]).to include(
          input, File.join(dir, "processes.yml"), File.join(dir, "output.yml")
        )
        expect(document["data_sources"]).to eq(
          [{
            "id" => "document",
            "kind" => "file:metanorma+adoc",
            "file" => "document.adoc",
            "root" => nil,
            "origin" => "#{input}:6",
          }]
        )
      end
    end
  end

  describe "mxg init" do
    it "scaffolds a minimal valid config and refuses to overwrite it" do
      Dir.mktmpdir("mxg-cli") do |dir|
        target = File.join(dir, "sample")

        output, error = run_cli("init", target, "--id", "demo")

        expect(error).to be_nil
        expect(output).to include("create #{File.join(target, 'input.yml')}")
        expect(File.read(File.join(target, "input.yml"))).to include("id: demo")

        resolver = NextGraph::GraphResolver.new([File.join(target, "input.yml")])
        validator = NextGraph::GraphValidator.new(resolver)
        expect(validator.valid?).to be(true)
        expect(validator.diagnostics).to eq([])

        retry_output, retry_error = run_cli("init", target)
        expect(retry_error).to be_a(NextGraph::GraphConfigError)
        expect(retry_output).to eq("")

        force_output, force_error = run_cli("init", target, "--force")
        expect(force_error).to be_nil
        expect(force_output).to include("create #{File.join(target, 'output.yml')}")
      end
    end
  end

  describe "the build command --target options" do
    def two_target_config(dir)
      write(dir, "input.yml", <<~YAML)
        schema_version: "1"
        id: targets-demo
        data_sources:
          - {id: data-a, file: a.yaml, kind: file:yaml}
          - {id: data-b, file: b.yaml, kind: file:yaml}
      YAML
      write(dir, "processes.yml", <<~YAML)
        schema_version: "1"
        id: targets-demo-processes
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
        id: targets-demo-output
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
      write(dir, "a.yaml", "title: A\n")
      write(dir, "b.yaml", "title: B\n")
      File.join(dir, "input.yml")
    end

    it "accumulates repeated --target flags" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = two_target_config(dir)

        output, error = run_cli("build", input, "--target", "out-a",
                                "--target", "out-b", "--check")

        expect(error).to be_nil
        expect(output).to include("plan: out-a -> out-b")
      end
    end

    it "splits a comma-separated --target value" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = two_target_config(dir)

        output, error = run_cli("build", input, "--target", "out-a,out-b",
                                "--check")

        expect(error).to be_nil
        expect(output).to include("plan: out-a -> out-b")
      end
    end

    it "keeps a single --target narrow" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = two_target_config(dir)

        output, error = run_cli("build", input, "--target", "out-a", "--check")

        expect(error).to be_nil
        expect(output).to include("plan: out-a\n")
      end
    end

    it "parses --staged-reinflate-shard on the build command" do
      Dir.mktmpdir("mxg-cli") do |dir|
        input = two_target_config(dir)

        output, error = run_cli("build", input, "--staged",
                                "--staged-reinflate-shard", "0/2", "--check")

        expect(error).to be_nil
        expect(output).to include("validate: ok")

        _out, invalid = run_cli("build", input, "--staged",
                                "--staged-reinflate-shard", "2/2", "--check")
        expect(invalid).to be_a(NextGraph::GraphConfigError)
        expect(invalid.message).to include("INDEX/TOTAL")
      end
    end

    it "exposes no --frontend option on the build command" do
      options = NextGraph::CLI.commands["build"].options
      expect(options.key?("frontend") || options.key?(:frontend)).to be(false)
    end
  end

  describe "GraphDiagnostic and GraphError origins" do
    it "formats an error with its position and keeps the detail" do
      origin = NextGraph::GraphOrigin.new(path: "/x/processes.yml", line: 12)
      error = NextGraph::GraphConfigError.new("bad step", origin: origin)

      expect(error.message).to eq("/x/processes.yml:12: bad step")
      expect(error.detail).to eq("bad step")
      expect(error.origin.position).to eq("/x/processes.yml:12")

      diagnostic = NextGraph::GraphDiagnostic.from_error(error)
      expect(diagnostic.severity).to eq("error")
      expect(diagnostic.message).to eq("bad step")
      expect(diagnostic.position).to eq("/x/processes.yml:12")
      expect(diagnostic.to_s).to eq("error: /x/processes.yml:12: bad step")
    end
  end
end
