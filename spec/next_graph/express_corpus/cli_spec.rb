# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"
require "yaml"

RSpec.describe "EXPRESS corpus CLI" do
  let(:fixtures) { File.expand_path("../fixtures/express_corpus", __dir__) }
  let(:ap_manifest) { File.join(fixtures, "ap_publication", "schemas.yaml") }
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }

  def run_cli(*args, stdin: nil)
    saved_out = $stdout
    saved_err = $stderr
    saved_in = $stdin
    $stdout = StringIO.new
    $stderr = StringIO.new
    $stdin = StringIO.new(stdin) if stdin
    error = nil
    begin
      NextGraph::CLI.start(args)
    rescue SystemExit => e
      error = e
    rescue StandardError => e
      error = e
    end
    [$stdout.string, $stderr.string, error]
  ensure
    $stdout = saved_out
    $stderr = saved_err
    $stdin = saved_in
  end

  def export_files(dir)
    Dir.glob(File.join(dir, "**/*"))
      .select { |path| File.file?(path) }
      .map { |path| path.delete_prefix("#{dir}/") }
      .sort
  end

  describe "mxg export" do
    it "writes one OWL ontology per schema under its category directory" do
      Dir.mktmpdir("mxg-export-owl") do |dir|
        out, _err, error = run_cli(
          "export", "--format", "owl", "-o", dir, "--urn", urn_base,
          ap_manifest
        )

        expect(error).to be_nil
        expect(out).to include("export: wrote 4 file(s)")
        expect(export_files(dir)).to eq(
          %w[
            applications/ap_gizmo_arm.ttl
            applications/ap_gizmo_mim.ttl
            modules/gizmo_arm.ttl
            resources/widget_schema.ttl
          ],
        )
        content = File.read(File.join(dir, "modules/gizmo_arm.ttl"))
        expect(content).to include("#{urn_base}:tech:gizmo_arm.gizmo")
        expect(content).to include("owl:Class")
        expect(content).not_to include("_:")
      end
    end

    it "writes the corpus ontology and its imported schema ontologies with --corpus" do
      Dir.mktmpdir("mxg-export-owl-corpus") do |dir|
        _out, _err, error = run_cli(
          "export", "--format", "owl", "-o", dir, "--urn", urn_base,
          "--corpus", ap_manifest
        )

        expect(error).to be_nil
        expect(export_files(dir).length).to eq(5)
        corpus = File.read(File.join(dir, "corpus.ttl"))
        expect(corpus).to include("owl:imports")
        expect(corpus).to include("#{urn_base}:tech:widget_schema.widget")
      end
    end

    it "writes one JSON Schema document per schema under its category directory" do
      Dir.mktmpdir("mxg-export-jsonschema") do |dir|
        _out, _err, error = run_cli(
          "export", "--format", "jsonschema", "-o", dir, "--urn", urn_base,
          ap_manifest
        )

        expect(error).to be_nil
        expect(export_files(dir)).to eq(
          %w[
            applications/ap_gizmo_arm.jsonschema.json
            applications/ap_gizmo_mim.jsonschema.json
            modules/gizmo_arm.jsonschema.json
            resources/widget_schema.jsonschema.json
          ],
        )
        exported = File.read(
          File.join(dir, "modules/gizmo_arm.jsonschema.json"),
        )
        golden = File.read(
          File.join(fixtures, "jsonschema", "ap_publication",
                    "gizmo_arm.jsonschema.json"),
        )
        expect(exported).to eq(golden)
      end
    end

    it "writes one combined corpus document with --corpus" do
      Dir.mktmpdir("mxg-export-jsonschema-corpus") do |dir|
        _out, _err, error = run_cli(
          "export", "--format", "jsonschema", "-o", dir, "--corpus",
          "--urn", urn_base, ap_manifest
        )

        expect(error).to be_nil
        expect(export_files(dir)).to eq(["corpus.jsonschema.json"])
        exported = File.read(File.join(dir, "corpus.jsonschema.json"))
        golden = File.read(
          File.join(fixtures, "jsonschema", "ap_publication",
                    "corpus.jsonschema.json"),
        )
        expect(exported).to eq(golden)
      end
    end

    it "defaults the URN base for jsonschema when --urn is omitted" do
      Dir.mktmpdir("mxg-export-default-urn") do |dir|
        _out, _err, error = run_cli(
          "export", "--format", "jsonschema", "-o", dir, ap_manifest
        )

        expect(error).to be_nil
        document = JSON.parse(
          File.read(File.join(dir,
                              "resources/widget_schema.jsonschema.json")),
        )
        expect(document["$id"]).to eq("urn:suma:tech:widget_schema")
      end
    end

    it "follows the profile directory for the IFC corpus" do
      Dir.mktmpdir("mxg-export-ifc") do |dir|
        ifc_manifest = File.join(fixtures, "ifc", "schemas.yaml")
        _out, _err, error = run_cli(
          "export", "--format", "jsonschema", "-o", dir,
          "--profile", "ifc", "--urn", "urn:example:ifc", ifc_manifest
        )

        expect(error).to be_nil
        expect(export_files(dir)).to eq(["ifc4.jsonschema.json"])
        expect(File.read(File.join(dir, "ifc4.jsonschema.json")))
          .to eq(File.read(File.join(fixtures, "jsonschema", "ifc",
                                     "ifc4.jsonschema.json")))
      end
    end

    it "requires --urn for owl" do
      Dir.mktmpdir("mxg-export-owl-urn") do |dir|
        _out, _err, error = run_cli(
          "export", "--format", "owl", "-o", dir, ap_manifest
        )

        expect(error).to be_a(NextGraph::GraphConfigError)
        expect(error.message).to include("--urn")
      end
    end

    it "rejects non-manifest input and unknown formats" do
      Dir.mktmpdir("mxg-export-errors") do |dir|
        exp = File.join(
          fixtures, "ap_publication", "schemas", "modules", "gizmo", "arm.exp"
        )
        _out, _err, error = run_cli(
          "export", "--format", "jsonschema", "-o", dir, exp
        )
        expect(error).to be_a(NextGraph::GraphConfigError)
        expect(error.message).to include("requires one schema manifest")

        _out, _err, error = run_cli(
          "export", "--format", "turtle", "-o", dir, ap_manifest
        )
        expect(error).to be_a(NextGraph::GraphConfigError)
        expect(error.message).to include("unsupported format")
      end
    end
  end

  describe "mxg corpus" do
    it "renders entity detail in terminal format" do
      out, _err, error = run_cli(
        "corpus", "entity", "gizmo_arm.calibrated_gizmo",
        "--manifest", ap_manifest
      )

      expect(error).to be_nil
      expect(out).to include("entity gizmo_arm.calibrated_gizmo")
      expect(out).to include("source: schemas/modules/gizmo/arm.exp")
      expect(out).to include("supertypes (direct): gizmo")
      expect(out).to include("  calibration_factor : REAL")
      expect(out).to include("  sane_factor : calibration_factor > 0.0")
    end

    it "renders usages in terminal format" do
      out, _err, error = run_cli(
        "corpus", "usages", "gizmo_state", "--manifest", ap_manifest
      )

      expect(error).to be_nil
      expect(out).to include("usages of gizmo_state (2)")
      expect(out).to include("ap_gizmo_arm")
      expect(out).to include("    attribute state")
    end

    it "emits deterministic JSON consumable by tooling" do
      args = ["corpus", "search", "gizmo", "--manifest", ap_manifest,
              "--format", "json"]
      first, _err, first_error = run_cli(*args)
      second, _err, second_error = run_cli(*args)

      expect(first_error).to be_nil
      expect(second_error).to be_nil
      expect(first).to eq(second)
      payload = JSON.parse(first)
      expect(payload["kind"]).to eq("search")
      expect(payload.keys).to eq(payload.keys.sort)
      expect(payload["matches"].first.keys)
        .to eq(payload["matches"].first.keys.sort)
      expect(payload["total"]).to eq(5)
      expect(payload["matches"].map { |m| m["element"] })
        .to include("gizmo", "gizmo_state")
    end

    it "emits YAML with the same data" do
      out, _err, error = run_cli(
        "corpus", "schema", "ap_gizmo_arm", "--manifest", ap_manifest,
        "--format", "yaml"
      )

      expect(error).to be_nil
      payload = YAML.safe_load(out)
      expect(payload["kind"]).to eq("schema")
      expect(payload["dependency_closure"])
        .to eq(["gizmo_arm", "widget_schema"])
    end

    it "accepts a URN for entity when --urn is supplied" do
      out, _err, error = run_cli(
        "corpus", "entity", "#{urn_base}:tech:gizmo_arm.gizmo",
        "--manifest", ap_manifest, "--urn", urn_base
      )

      expect(error).to be_nil
      expect(out).to include("urn: #{urn_base}:tech:gizmo_arm.gizmo")
    end

    it "exits 1 with a diagnostic on unknown schema or element" do
      out, err, error = run_cli(
        "corpus", "entity", "gizmo_arm.nope", "--manifest", ap_manifest
      )
      expect(out).to be_empty
      expect(err).to include("entity not found: gizmo_arm.nope")
      expect(error).to be_a(SystemExit)
      expect(error.status).to eq(1)

      out, err, error = run_cli(
        "corpus", "usages", "missing_thing", "--manifest", ap_manifest
      )
      expect(out).to be_empty
      expect(err).to include("no declaration named missing_thing")
      expect(error.status).to eq(1)

      out, err, error = run_cli(
        "corpus", "path", "widget_schema", "ap_gizmo_arm",
        "--manifest", ap_manifest
      )
      expect(out).to be_empty
      expect(err).to include("no interface path from widget_schema")
      expect(error.status).to eq(1)
    end

    it "exits 2 on usage errors" do
      _out, err, error = run_cli(
        "corpus", "schema", "gizmo_arm", "--manifest", ap_manifest,
        "--format", "xml"
      )
      expect(err).to include("corpus: unknown format: xml")
      expect(error).to be_a(SystemExit)
      expect(error.status).to eq(2)

      _out, err, error = run_cli("corpus", "schema", "gizmo_arm")
      expect(err).to include("--manifest SCHEMAS_YAML is required")
      expect(error.status).to eq(2)

      _out, err, error = run_cli(
        "corpus", "search", "x", "--manifest", ap_manifest,
        "--kind", "bogus"
      )
      expect(err).to include("corpus: unknown kind: bogus")
      expect(error.status).to eq(2)

      _out, err, error = run_cli(
        "corpus", "search", "[", "--manifest", ap_manifest, "--regex"
      )
      expect(err).to include("corpus: invalid regular expression")
      expect(error.status).to eq(2)
    end

    it "serves the shortest directed path" do
      out, _err, error = run_cli(
        "corpus", "path", "ap_gizmo_mim", "widget_schema",
        "--manifest", ap_manifest
      )

      expect(error).to be_nil
      expect(out).to include("ap_gizmo_mim -> ap_gizmo_arm -> widget_schema")
    end
  end

  describe "mxg mcp" do
    it "serves an MCP stdio session" do
      requests = [
        { "jsonrpc" => "2.0", "id" => 1, "method" => "initialize",
          "params" => { "protocolVersion" => "2025-06-18" } },
        { "jsonrpc" => "2.0", "method" => "notifications/initialized" },
        { "jsonrpc" => "2.0", "id" => 2, "method" => "ping" },
        { "jsonrpc" => "2.0", "id" => 3, "method" => "tools/list" },
        { "jsonrpc" => "2.0", "id" => 4, "method" => "tools/call",
          "params" => { "name" => "get_entity",
                        "arguments" => { "schema" => "gizmo_arm",
                                         "entity" => "gizmo" } } },
      ]
      input = "#{requests.map { |r| JSON.generate(r) }.join("\n")}\n"
      out, err, error = run_cli(
        "mcp", "--manifest", ap_manifest, "--urn", urn_base, stdin: input
      )
      responses = out.lines.map { |line| JSON.parse(line) }

      expect(error).to be_nil
      expect(err).to eq("")
      expect(responses.map { |r| r["id"] }).to eq([1, 2, 3, 4])
      expect(responses[0].dig("result", "serverInfo", "name")).to eq("mxg")
      expect(responses[2].dig("result", "tools").length).to eq(7)
      payload = JSON.parse(responses[3].dig("result", "content", 0, "text"))
      expect(payload).to include(
        "kind" => "entity", "schema" => "gizmo_arm", "id" => "gizmo",
      )
    end

    it "requires --manifest" do
      _out, _err, error = run_cli("mcp")

      expect(error).to be_a(NextGraph::GraphConfigError)
      expect(error.message).to include("--manifest SCHEMAS_YAML is required")
    end
  end
end
