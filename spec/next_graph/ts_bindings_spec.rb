# frozen_string_literal: true

require "spec_helper"
require "json_schemer"
require "json"
require "open3"
require "psych"
require "fileutils"
require "tmpdir"

RSpec.describe "TypeScript bindings and the portable projection contract (#48)" do
  let(:bindings_dir) { NextGraph::TsBindings::DEFAULT_OUT_DIR }
  let(:fixture_dir) { File.join(__dir__, "fixtures", "ts_bindings") }

  def fixture(name)
    File.join(fixture_dir, name)
  end

  def pilot_graph
    @pilot_graph ||= Metanorma::Document::Collection::Graph.from_hash(
      JSON.parse(File.read(fixture("pilot-graph.json")))
    )
  end

  def pilot_definition
    NextGraph::Projection::Definition.from_yaml(
      File.read(fixture("pilot-projection.yml"))
    )
  end

  def write_bundle(dir, definition:, parameters: {}, profiles: {})
    FileUtils.mkdir_p(dir)
    bundle = NextGraph::ProjectionContract.bundle(
      definition: definition, graph: pilot_graph,
      parameters: parameters, profiles: profiles,
    )
    path = File.join(dir, "bundle.json")
    File.write(path, JSON.pretty_generate(JSON.parse(bundle.to_json)))
    path
  end

  def parity_for(bundle_path, dir: bindings_dir)
    NextGraph::TsBindings::Parity.new(
      bundle_path: bundle_path, bindings_dir: dir
    )
  end

  def ts_validate(module_path, document_path)
    script = <<~JS
      import { readFileSync } from "node:fs";
      import { pathToFileURL } from "node:url";
      const mod = await import(pathToFileURL(process.argv[1]).href);
      const doc = JSON.parse(readFileSync(process.argv[2], "utf8"));
      process.stdout.write(JSON.stringify(mod.validateDocument(doc)));
    JS
    stdout, stderr, status = Open3.capture3(
      "node", "--input-type=module", "-e", script, module_path, document_path
    )
    raise "node validator failed: #{stderr}" unless status.success?

    JSON.parse(stdout)
  end

  def node_eval(module_name, expression)
    module_path = File.join(bindings_dir, "#{module_name}.ts")
    script = <<~JS
      import { pathToFileURL } from "node:url";
      const mod = await import(pathToFileURL(process.argv[1]).href);
      process.stdout.write(JSON.stringify(#{expression}));
    JS
    stdout, stderr, status = Open3.capture3(
      "node", "--input-type=module", "-e", script, module_path
    )
    raise "node eval failed: #{stderr}" unless status.success?

    JSON.parse(stdout)
  end

  describe "the generator" do
    it "emits deterministic bindings from the LML SSOT schemas matching the committed output" do
      files = NextGraph::TsBindings.files
      expect(NextGraph::TsBindings.schema_dir)
        .to eq(NextGraph::TsBindings::LML_SCHEMA_DIR)
        expect(files.keys).to include(
        "data-source.ts", "processes.ts", "output.ts", "config.ts",
        "runtime.ts", "index.ts", "contract_cli.ts"
      )
      expect(NextGraph::TsBindings.files).to eq(files)
      expect(NextGraph::TsBindings.write(bindings_dir, check: true)).to eq([])

      expect(files["data-source.ts"]).to include(
        "export interface DataSourceDocument",
        "export interface DataSource",
        "export function validateDocument",
        "validateAdditionalKeys(",
        "validateRequired(",
      )
      expect(files["runtime.ts"]).to include(
        "mxg:schema/unknown-key", "mxg:schema/missing-key"
      )
      expect(files["data-source.ts"]).to include('schema_version: "1";')
      expect(files["config.ts"]).to include("export interface ConfigDocument")
      expect(files["runtime.ts"]).to include(
        "export function canonicalSha256",
        "export function evaluateProjection",
        "export const NODE_FAMILIES",
        "export const ARTIFACT_KINDS",
      )
      expect(files["runtime.ts"]).to include('"name":"site-spa"')
      expect(files["runtime.ts"]).to include('"name":"document"')
    end

    it "writes, checks and detects drift in a directory" do
      Dir.mktmpdir("mxg-ts-bindings") do |dir|
        written = NextGraph::TsBindings.write(dir)
        expect(written.sort).to eq(NextGraph::TsBindings.files.keys.sort)
        expect(NextGraph::TsBindings.write(dir, check: true)).to eq([])

        path = File.join(dir, "data-source.ts")
        File.write(path, "#{File.read(path)}// drift\n")
        expect(NextGraph::TsBindings.write(dir, check: true)).to eq(["data-source.ts"])

        NextGraph::TsBindings.write(dir)
        expect(NextGraph::TsBindings.write(dir, check: true)).to eq([])
        expect(File.read(path)).to eq(NextGraph::TsBindings.files["data-source.ts"])
      end
    end

    it "generates types and working validators for an arbitrary schema fixture" do
      schema = {
        "type" => "object",
        "required" => ["name"],
        "additionalProperties" => false,
        "properties" => {
          "name" => { "type" => "string", "minLength" => 1 },
          "kind" => { "enum" => %w[a b] },
          "items" => {
            "type" => "array",
            "items" => { "$ref" => "#/$defs/item" },
          },
        },
        "$defs" => {
          "item" => {
            "type" => "object",
            "required" => ["id"],
            "additionalProperties" => false,
            "properties" => { "id" => { "type" => "integer" } },
          },
        },
      }
      files = NextGraph::TsBindings.files(schemas: { "widget" => schema })
      widget = files["widget.ts"]
      expect(widget).to include("export interface WidgetDocument")
      expect(widget).to include("export interface Item")
      expect(widget).to include("validateItem(")
      expect(widget).to include("mxg:schema/enum")

      Dir.mktmpdir("mxg-ts-widget") do |dir|
        NextGraph::TsBindings.write(dir, schemas: { "widget" => schema })
        valid = File.join(dir, "valid.json")
        File.write(valid, JSON.generate(
          "name" => "W", "kind" => "a", "items" => [{ "id" => 1 }]
        ))
        expect(ts_validate(File.join(dir, "widget.ts"), valid)).to eq([])

        invalid = File.join(dir, "invalid.json")
        File.write(invalid, JSON.generate(
          "name" => "", "kind" => "c", "bogus" => true,
          "items" => [{ "id" => "x" }]
        ))
        diagnostics = ts_validate(File.join(dir, "widget.ts"), invalid)
        expect(diagnostics.map { |item| item["code"] }).to include(
          "mxg:schema/min-length", "mxg:schema/enum",
          "mxg:schema/unknown-key", "mxg:schema/invalid-type"
        )
      end
    end
  end

  describe "validators against the schema documents" do
    let(:schemas) do
      NextGraph::TsBindings.schemas.transform_values do |schema|
        JSONSchemer.schema(schema)
      end
    end

    it "agrees with json_schemer on valid fixture documents" do
      {
        "data-source" => "data-source.valid.json",
        "processes" => "processes.valid.json",
        "output" => "output.valid.json",
      }.each do |schema_name, fixture_name|
        data = JSON.parse(File.read(fixture(fixture_name)))
        expect(schemas[schema_name].valid?(data)).to be(true)
        diagnostics = ts_validate(
          File.join(bindings_dir, "#{schema_name}.ts"),
          fixture(fixture_name)
        )
        expect(diagnostics).to eq([]), "#{fixture_name}: #{diagnostics.inspect}"
      end
    end

    it "agrees with json_schemer on invalid documents and reports typed codes" do
      path = fixture("data-source.invalid.json")
      data = JSON.parse(File.read(path))
      expect(schemas["data-source"].valid?(data)).to be(false)
      diagnostics = ts_validate(File.join(bindings_dir, "data-source.ts"), path)
      codes = diagnostics.map { |item| item["code"] }
      expect(codes).to include(
        "mxg:schema/unknown-key", "mxg:schema/const",
        "mxg:schema/invalid-type", "mxg:schema/one-of"
      )
      expect(codes).not_to be_empty
    end

    it "validates the scaffold config identically to json_schemer" do
      Dir.mktmpdir("mxg-ts-scaffold") do |dir|
        NextGraph::ConfigScaffold.new(dir: dir, id: "demo").write
        {
          "data-source" => "input.yml",
          "processes" => "processes.yml",
          "output" => "output.yml",
        }.each do |schema_name, file_name|
          yaml_path = File.join(dir, file_name)
          data = Psych.safe_load(File.read(yaml_path))
          expect(schemas[schema_name].valid?(data)).to be(true)
          json_path = File.join(dir, "#{file_name}.json")
          File.write(json_path, JSON.generate(data))
          diagnostics = ts_validate(
            File.join(bindings_dir, "#{schema_name}.ts"), json_path
          )
          expect(diagnostics).to eq([]), "#{file_name}: #{diagnostics.inspect}"
        end
      end
    end
  end

  describe "the runtime-neutral projection contract" do
    let(:profiles) do
      {
        "web" => { "version" => "1", "kind" => "site" },
        "pdf-profile" => { "version" => "1", "kind" => "pdf" },
      }
    end

    it "produces the same pilot OutputModel and checksum on Ruby and TypeScript" do
      Dir.mktmpdir("mxg-contract") do |dir|
        bundle_path = write_bundle(dir, definition: pilot_definition,
                                        profiles: profiles)
        result = parity_for(bundle_path).verify!

        expect(result.match?).to be(true)
        expect(result.ruby_checksum).to match(/\A[0-9a-f]{64}\z/)
        expect(result.typescript_checksum).to eq(result.ruby_checksum)
        expect(result.typescript_report).to eq(result.ruby_report)
        expect(result.typescript_report["diagnostics"]).to eq([])

        model = result.ruby_report["output_model"]
        expect(model["entries"].map { |entry| entry["id"] })
          .to eq(["section-100-en"])
        expect(model["stages"]).to eq(%w[select compose label present emit])
        site_routes = model["emissions"].first["routes"]
        expect(site_routes.first["path"])
          .to eq("s4-en-4.10.0/edition-4.10.0-en/part-a-en/section-100-en.html")
        expect(model["emissions"].map { |emission| emission["kind"] })
          .to eq(%w[site-spa site-static pdf])
        expect(result.report).to include("match" => true)
      end
    end

    it "parses the bundle into the typed Bundle model" do
      bundle = NextGraph::ProjectionContract.bundle(
        definition: pilot_definition, graph: pilot_graph,
        parameters: {}, profiles: profiles
      )
      loaded = NextGraph::ProjectionContract::Bundle.from_json(bundle.to_json)
      expect(loaded.definition.name).to eq("s4-pages")
      expect(loaded.profiles.keys).to include("web", "pdf-profile")
      contract = NextGraph::ProjectionContract.new(loaded)
      expect(contract.evaluate.output_model["entries"].size).to eq(1)
    end

    it "matches on variant parameter bindings, collapse and derives" do
      Dir.mktmpdir("mxg-contract") do |dir|
        cases = [
          [
            <<~YAML,
              schema_version: "1"
              name: s4-edition
              parameters:
                - {name: edition, type: string, default: "4.10.0"}
              select:
                kind: section
                ancestor_kinds: [edition]
            YAML
            { "edition" => "4.9.0" },
            { "profiles" => profiles },
          ],
          [
            <<~YAML,
              schema_version: "1"
              name: collapsed
              select:
                predicates:
                  - {field: kind, operator: in, values: [part, section]}
                edition: "4.10.0"
              compose:
                collapse_kinds: [part]
            YAML
            {},
            { "profiles" => profiles },
          ],
          [
            <<~YAML,
              schema_version: "1"
              name: amendments
              select:
                predicates:
                  - {field: kind, operator: in, values: [clause, update-record]}
              derive:
                - name: fold-amendments
                  parameters: {relation: amends}
                - name: index-by-kind
            YAML
            {},
            { "profiles" => profiles },
          ],
        ]
        cases.each_with_index do |(yaml, parameters, options), index|
          definition = NextGraph::Projection::Definition.from_yaml(yaml)
          bundle_path = write_bundle(
            dir, definition: definition, parameters: parameters,
                 profiles: options["profiles"]
          )
          result = parity_for(bundle_path).verify!
          expect(result.match?).to be(true), "case #{index}: #{result.mismatch_message}"
          expect(result.typescript_report).to eq(result.ruby_report)
        end
      end
    end

    it "matches the derived entries of the amendment fold and kind index" do
      Dir.mktmpdir("mxg-contract") do |dir|
        definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
          schema_version: "1"
          name: amendments
          select:
            predicates:
              - {field: kind, operator: in, values: [clause, update-record]}
          derive:
            - name: fold-amendments
              parameters: {relation: amends}
            - name: index-by-kind
        YAML
        bundle_path = write_bundle(dir, definition: definition, profiles: profiles)
        result = parity_for(bundle_path).verify!
        expect(result.match?).to be(true)
        entry = result.ruby_report["output_model"]["entries"].first
        expect(entry["id"]).to eq("clause-a-101-en")
        expect(entry["derived"]["amendment_state"].first["id"])
          .to eq("amendment-2027-en")
        expect(entry["derived"]["kind_index"]["section"])
          .to include("section-100-en", "section-100-fr")
      end
    end

    it "matches diagnostics and empty selections across runtimes" do
      Dir.mktmpdir("mxg-contract") do |dir|
        diagnostic = NextGraph::Projection::Definition.from_yaml(<<~YAML)
          schema_version: "1"
          name: diagnostics
          select:
            kind: section
            predicates:
              - {field: bogus.field, operator: ne, value: x}
              - {field: kind, operator: regex, value: ".*"}
          compose:
            order: magic
          derive:
            - name: nope
            - name: fold-amendments
              parameters: {bogus: 1}
          emit:
            - kind: nope
              destination: out
              path_template: "{bogus}.html"
              profile: missing
            - kind: site-spa
              destination: out
              path_template: "{slug}.html"
        YAML
        bundle_path = write_bundle(
          dir, definition: diagnostic, parameters: { "bogus_param" => "x" },
               profiles: { "web" => {} }
        )
        result = parity_for(bundle_path).verify!
        expect(result.match?).to be(true), result.mismatch_message
        codes = result.ruby_report["diagnostics"].map { |item| item["code"] }
        expect(codes).to include(
          "mxg:projection/unknown-parameter",
          "mxg:projection/unknown-field",
          "mxg:projection/invalid-predicate",
          "mxg:projection/invalid-compose",
          "mxg:projection/unknown-transform",
          "mxg:projection/unknown-transform-parameter",
          "mxg:projection/unknown-artifact-kind",
          "mxg:projection/invalid-path-template",
          "mxg:projection/unresolved-profile",
        )
        expect(result.typescript_report["diagnostics"])
          .to eq(result.ruby_report["diagnostics"])

        duplicate = NextGraph::Projection::Definition.from_yaml(<<~YAML)
          schema_version: "1"
          name: duplicate-routes
          select:
            kind: section
          emit:
            - kind: site-spa
              destination: _site
              path_template: "{kind}.html"
        YAML
        duplicate_path = write_bundle(
          File.join(dir, "duplicate"), definition: duplicate,
                                          profiles: profiles
        )
        duplicate_result = parity_for(duplicate_path).verify!
        expect(duplicate_result.match?).to be(true), duplicate_result.mismatch_message
        duplicate_codes = duplicate_result.ruby_report["diagnostics"]
                                       .map { |item| item["code"] }
        expect(duplicate_codes).to include("mxg:projection/duplicate-route")
        expect(duplicate_result.typescript_report["diagnostics"])
          .to eq(duplicate_result.ruby_report["diagnostics"])

        empty = NextGraph::Projection::Definition.from_yaml(<<~YAML)
          schema_version: "1"
          name: empty
          parameters:
            - {name: edition, type: string, default: "4.10.0"}
          select:
            kind: section
            ancestor_kinds: [edition]
        YAML
        empty_path = write_bundle(
          File.join(dir, "empty"), definition: empty,
                                  parameters: { "edition" => "9.9.9" },
                                  profiles: profiles
        )
        empty_result = parity_for(empty_path).verify!
        expect(empty_result.match?).to be(true)
        expect(empty_result.ruby_report["diagnostics"].map { |item| item["code"] })
          .to eq(["mxg:projection/empty-selection"])
        expect(empty_result.typescript_report["output_model"]["entries"]).to eq([])
      end
    end

    it "shares canonical JSON and SHA-256 with GraphCanonical" do
      sample = { "b" => 1, "a" => [2, "x", { "z" => true }] }
      ts_json = node_eval("runtime", "mod.canonicalJson(#{JSON.generate(sample)})")
      ts_sha = node_eval("runtime", "mod.canonicalSha256(#{JSON.generate(sample)})")
      expect(ts_json).to eq(NextGraph::GraphCanonical.json(sample))
      expect(ts_sha).to eq(NextGraph::GraphCanonical.digest(sample))

      family_names = node_eval("runtime", "mod.NODE_FAMILIES.map((f) => f.name)")
      expect(family_names).to eq(NextGraph::NodeFamilies.names)
      artifact_names = node_eval("runtime", "mod.ARTIFACT_KINDS.map((k) => k.name).sort()")
      expect(artifact_names).to eq(NextGraph::ArtifactKinds.names)
    end

    it "produces byte-identical serialized output files on Ruby and TypeScript" do
      Dir.mktmpdir("mxg-contract-bytes") do |dir|
        bundle_path = write_bundle(dir, definition: pilot_definition,
                                        profiles: profiles)
        ruby_result = NextGraph::ProjectionContract.load(bundle_path).evaluate
        serializer = NextGraph::ProjectionContract::Serializer.new(
          ruby_result.output_model
        )
        ruby_checksum = serializer.manifest["checksum"]
        expect(ruby_checksum).to match(/\A[0-9a-f]{64}\z/)
        expect(ruby_result.report["serialized"]).to eq(serializer.manifest)

        ruby_dir = File.join(dir, "ruby")
        ts_dir = File.join(dir, "ts")
        written = serializer.write(ruby_dir)
        expect(written).to include(
          "output-model.json",
          "routes.jsonl",
          "site-pages/s4-en-4.10.0/edition-4.10.0-en/part-a-en/section-100-en.html",
        )

        stdout, stderr, status = Open3.capture3(
          "node", File.join(bindings_dir, "contract_cli.ts"),
          bundle_path, ts_dir
        )
        raise "node contract cli failed: #{stderr}" unless status.success?

        ts_result = JSON.parse(stdout)
        expect(NextGraph::GraphCanonical.json(ts_result["serialized"]))
          .to eq(NextGraph::GraphCanonical.json(ruby_result.report["serialized"]))
        expect(ts_result["serialized"]["checksum"]).to eq(ruby_checksum)

        ruby_files = NextGraph::GraphCanonical.directory_files(ruby_dir)
        ts_files = NextGraph::GraphCanonical.directory_files(ts_dir)
        expect(ts_files).to eq(ruby_files)
        ruby_files.each do |relative|
          expect(File.binread(File.join(ts_dir, relative)))
            .to eq(File.binread(File.join(ruby_dir, relative))),
                "serialized file differs: #{relative}"
        end

        output_model_bytes = File.read(File.join(ruby_dir, "output-model.json"))
        expect(output_model_bytes)
          .to eq(NextGraph::GraphCanonical.json(ruby_result.output_model))

        route_lines = File.read(File.join(ruby_dir, "routes.jsonl"))
                           .lines.map { |line| JSON.parse(line) }
        expect(route_lines.size).to eq(3)
        expect(route_lines.map { |line| line["emission"] })
          .to eq(%w[site-spa site-static pdf])
        expect(route_lines.first).to include(
          "entry_id" => "section-100-en",
          "path" => "s4-en-4.10.0/edition-4.10.0-en/part-a-en/section-100-en.html",
          "title" => "Section 100 - General",
          "address" => "urn:collection:s4#section:100",
        )

        page = File.read(File.join(
          ruby_dir,
          "site-pages/s4-en-4.10.0/edition-4.10.0-en/part-a-en/section-100-en.html"
        ))
        expect(page).to include(
          "<!DOCTYPE html>",
          'data-entry-id="section-100-en"',
          'data-kind="section"',
          "<h1>Section 100 - General</h1>",
          '<li data-id="part-a-en" data-kind="part">Part A</li>',
        )
        serialized_files = ruby_result.report["serialized"]["files"]
        expect(serialized_files.map { |file| file["path"] }).to eq(written)
        serialized_files.each do |file|
          path = File.join(ruby_dir, file["path"])
          expect(File.size(path)).to eq(file["bytes"])
          expect(NextGraph::GraphCanonical.file_sha256(path)).to eq(file["sha256"])
        end
      end
    end

    it "serializes an empty selection deterministically across runtimes" do
      Dir.mktmpdir("mxg-contract-empty-bytes") do |dir|
        definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
          schema_version: "1"
          name: empty
          select:
            kind: section
            predicates:
              - {field: id, operator: eq, value: missing}
          emit:
            - {kind: site-spa, destination: _site, path_template: "{slug}.html"}
        YAML
        bundle_path = write_bundle(dir, definition: definition, profiles: profiles)
        result = parity_for(bundle_path).verify!
        expect(result.match?).to be(true)
        serialized = result.ruby_report["serialized"]
        expect(serialized["files"].map { |file| file["path"] })
          .to eq(["output-model.json", "routes.jsonl"])

        ruby = NextGraph::ProjectionContract.load(bundle_path).evaluate
        serializer = NextGraph::ProjectionContract::Serializer.new(ruby.output_model)
        ruby_dir = File.join(dir, "ruby")
        ts_dir = File.join(dir, "ts")
        serializer.write(ruby_dir)
        _stdout, stderr, status = Open3.capture3(
          "node", File.join(bindings_dir, "contract_cli.ts"),
          bundle_path, ts_dir
        )
        raise "node contract cli failed: #{stderr}" unless status.success?

        expect(File.read(File.join(ruby_dir, "routes.jsonl"))).to eq("")
        expect(NextGraph::GraphCanonical.directory_files(ts_dir))
          .to eq(["output-model.json", "routes.jsonl"])
        %w[output-model.json routes.jsonl].each do |relative|
          expect(File.binread(File.join(ts_dir, relative)))
            .to eq(File.binread(File.join(ruby_dir, relative)))
        end
      end
    end
  end
end
