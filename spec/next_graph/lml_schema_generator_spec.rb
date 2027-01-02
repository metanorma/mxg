# frozen_string_literal: true

require "spec_helper"
require "json"
require "json_schemer"
require "psych"
require "fileutils"
require "tmpdir"
require "open3"
require "rbconfig"
require "lutaml/lml"

RSpec.describe "LML SSOT generator (#33)" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def generated_dir
    File.join(NextGraph::ROOT, "generated")
  end

  def parsed_lml_models
    NextGraph::LmlSchemaGenerator.lml_texts.to_h do |path, text|
      document = Lutaml::Lml.parse_document(text)
      [document.classes.first.name, document.classes.first]
    end
  end

  def generated_schemas
    NextGraph::LmlSchemaGenerator.schemas.transform_values { |schema| JSONSchemer.schema(schema) }
  end

  def legacy_schemas
    NextGraph::GraphSchemaGenerator.schemas.transform_values { |schema| JSONSchemer.schema(schema) }
  end

  it "regenerates the committed artifacts cleanly" do
    files = NextGraph::LmlSchemaGenerator.files
    expect(files.keys).to include(
      "schema/manifest.json",
      "bindings/ruby/next_graph_generated.rb",
      "schema/json/data-source.schema.json",
      "schema/json/processes.schema.json",
      "schema/json/output.schema.json",
      "schema/json/config.schema.json",
      "schema/lml/config/data_source.lml",
      "schema/lml/projection/definition.lml",
    )
    files.each do |relative, content|
      path = File.join(generated_dir, relative)
      expect(File.file?(path)).to be(true), "missing generated/#{relative}"
      expect(File.read(path)).to eq(content), "generated/#{relative} drifted"
    end
    expect(NextGraph::LmlSchemaGenerator.write(generated_dir, check: true)).to eq([])
  end

  it "exposes a --check CLI that is clean on the committed artifacts" do
    script = File.join(NextGraph::ROOT, "script/generate_lml_schema.rb")
    stdout, stderr, status = Open3.capture3(RbConfig.ruby, script, "--check", chdir: NextGraph::ROOT)
    expect(status.success?).to be(true), stderr
    expect(stdout).to include("generated: up to date")
  end

  it "exports one LML model definition per model" do
    texts = NextGraph::LmlSchemaGenerator.lml_texts
    expected_paths = NextGraph::LmlSchema::MODEL_ANNOTATIONS.keys
                                                      .map { |name| NextGraph::LmlSchema.lml_path(name) }
    expect(texts.keys).to match_array(expected_paths)

    parsed = parsed_lml_models
    expect(parsed.keys).to match_array(NextGraph::LmlSchema::MODEL_ANNOTATIONS.keys)
    texts.each do |path, text|
      document = Lutaml::Lml.parse_document(text)
      expect(document.classes.size).to eq(1), "#{path} must define one model"
      expect { Lutaml::Lml.compile(text) }.not_to raise_error
    end

    datasource = parsed.fetch("Config::DataSource")
    id = datasource.attributes.find { |attribute| attribute.name == "id" }
    expect(id.cardinality.min.to_i).to eq(1)
    kind = datasource.attributes.find { |attribute| attribute.name == "kind" }
    expect(kind.pattern).to start_with("^[a-z][a-z0-9-]*:")
    attributes_rule = datasource.serialization_mappings.first.rules
                               .find { |rule| rule.field == "config_attributes" }
    expect(attributes_rule.wire).to eq("attributes")

    process = parsed.fetch("Config::Process")
    method_rule = process.serialization_mappings.first.rules
                         .find { |rule| rule.field == "processor_method" }
    expect(method_rule.wire).to eq("method")
    expect(process.attributes.reject { |attribute| attribute.cardinality.nil? }.map(&:name))
      .to match_array(%w[id processor processor_method output])

    definition = parsed.fetch("Projection::Definition")
    rules = definition.serialization_mappings.first.rules.to_h { |rule| [rule.field, rule.wire] }
    expect(rules["derives"]).to eq("derive")
    expect(rules["emits"]).to eq("emit")
    expect(definition.attributes.find { |attribute| attribute.name == "name" }
      .cardinality.min.to_i).to eq(1)
  end

  it "generates JSON Schema that validates the scaffold identically to the loader" do
    Dir.mktmpdir("mxg-lml-schema") do |dir|
      NextGraph::ConfigScaffold.new(dir: dir, id: "demo").write
      schemas = generated_schemas
      legacy = legacy_schemas
      {
        "input.yml" => "data-source",
        "processes.yml" => "processes",
        "output.yml" => "output",
      }.each do |file, document|
        data = Psych.safe_load(File.read(File.join(dir, file)))
        expect(schemas.fetch(document).valid?(data)).to be(true), "#{file} failed generated schema"
        expect(legacy.fetch(document).valid?(data)).to be(true), "#{file} failed legacy schema"
      end

      validator = NextGraph::GraphValidator.new(NextGraph::GraphResolver.new([File.join(dir, "input.yml")]))
      expect(validator.valid?).to be(true)
      expect(validator.diagnostics).to eq([])
    end
  end

  it "accepts the composed config and projection fixture, including typed projection models" do
    Dir.mktmpdir("mxg-lml-schema") do |dir|
      path = write(dir, "build.yml", <<~YAML)
        schema_version: "1"
        id: composed
        strict: true
        data_sources:
          - {id: data, file: data.yaml, kind: file:yaml}
        models:
          - {id: out, kind: file:metanorma+adoc}
        processes:
          - id: render
            processor: datastruct
            method: data2text
            input: {data: data}
            output: out
        outputs:
          - id: out
            processor: files
            method: write
            input: {model: out}
            args: {destination: out}
        views:
          - name: site-pages
            description: view
            query: {kind: section}
        parameters:
          - {name: edition, type: string, default: "1"}
        transforms:
          - {name: fold-amendments}
        projections:
          - name: demo-pages
            select: {kind: section}
            compose: {order: spine}
            derive:
              - {name: fold-amendments, parameters: {}}
            label: {profile: web}
            present:
              - {kind: site-spa, profile: web}
            emit:
              - {kind: site-spa, destination: _site, path_template: "{slug}.html"}
            fidelity:
              preserves: [ids, anchors]
              allows: [route-splitting]
        site:
          base_url: https://example.test/demo
          redirects:
            - {from: /old.html, to: /index.html, status: 301}
        variants:
          edition: "1"
          locale: en
      YAML
      data = Psych.safe_load(File.read(path))
      expect(generated_schemas.fetch("config").valid?(data)).to be(true)
      expect(NextGraph::GraphConfigSchema.new(path, File.read(path)).diagnostics).to eq([])

      fixture = File.join(NextGraph::ROOT, "spec/next_graph/fixtures/ts_bindings/pilot-projection.yml")
      projection = Psych.safe_load(File.read(fixture))
      expect(generated_schemas.fetch("config").valid?({
               "schema_version" => "1", "id" => "pilot", "projections" => [projection]
             })).to be(true)
    end
  end

  it "rejects invalid configurations in both the generated schema and the loader schema" do
    Dir.mktmpdir("mxg-lml-schema") do |dir|
      schemas = generated_schemas
      legacy = legacy_schemas

      unknown = write(dir, "unknown.yml", <<~YAML)
        schema_version: "1"
        id: demo
        bogus: 1
        data_sources:
          - {id: doc, file: doc.adoc, kind: file:metanorma+adoc}
      YAML
      unknown_data = Psych.safe_load(File.read(unknown))
      expect(schemas.fetch("config").valid?(unknown_data)).to be(false)
      expect(legacy.fetch("config").valid?(unknown_data)).to be(false)
      expect(NextGraph::GraphConfigSchema.new(unknown, File.read(unknown)).diagnostics.map(&:code))
        .to include("mxg:config/unknown-key")

      missing_id = write(dir, "missing-id.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {file: doc.adoc}
      YAML
      missing_data = Psych.safe_load(File.read(missing_id))
      expect(schemas.fetch("data-source").valid?(missing_data)).to be(false)
      expect(legacy.fetch("data-source").valid?(missing_data)).to be(false)
      expect(NextGraph::GraphConfigSchema.new(missing_id, File.read(missing_id)).diagnostics.map(&:code))
        .to include("mxg:config/missing-key")

      no_sources = write(dir, "no-sources.yml", <<~YAML)
        schema_version: "1"
        id: demo
      YAML
      expect(schemas.fetch("data-source").valid?(Psych.safe_load(File.read(no_sources)))).to be(false)

      bad_type = write(dir, "bad-type.yml", <<~YAML)
        schema_version: "1"
        id: demo
        strict: "yes"
        data_sources:
          - {id: doc, file: doc.adoc}
      YAML
      bad_type_data = Psych.safe_load(File.read(bad_type))
      expect(schemas.fetch("config").valid?(bad_type_data)).to be(false)
      expect(legacy.fetch("config").valid?(bad_type_data)).to be(false)
      expect(NextGraph::GraphConfigSchema.new(bad_type, File.read(bad_type)).diagnostics.map(&:code))
        .to include("mxg:config/invalid-type")

      both_locations = write(dir, "both-locations.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {id: doc, file: doc.adoc, root: docs}
      YAML
      both_data = Psych.safe_load(File.read(both_locations))
      expect(schemas.fetch("data-source").valid?(both_data)).to be(false)
      expect(legacy.fetch("data-source").valid?(both_data)).to be(false)
      expect(NextGraph::GraphConfigSchema.new(both_locations, File.read(both_locations)).diagnostics.map(&:code))
        .to include("mxg:config/invalid-location")

      bad_version = write(dir, "bad-version.yml", <<~YAML)
        schema_version: "2"
        id: demo
        data_sources:
          - {id: doc, file: doc.adoc}
      YAML
      bad_version_data = Psych.safe_load(File.read(bad_version))
      expect(schemas.fetch("data-source").valid?(bad_version_data)).to be(false)
      expect(NextGraph::GraphConfigSchema.new(bad_version, File.read(bad_version)).diagnostics.map(&:code))
        .to include("mxg:config/unsupported-schema-version")
    end
  end

  it "reports incompatible and missing schema_versions with position and origin" do
    path = "/tmp/mxg-schema/input.yml"
    yaml = <<~YAML
      id: demo
      schema_version: "2"
      data_sources:
        - {id: doc, file: doc.adoc}
    YAML
    diagnostics = NextGraph::LmlSchemaVersionPolicy.diagnostics(
      "data-source", Psych.safe_load(yaml), path: path, text: yaml
    )
    expect(diagnostics.size).to eq(1)
    diagnostic = diagnostics.first
    expect(diagnostic.code).to eq("mxg:schema/unsupported-version")
    expect(diagnostic.error?).to be(true)
    expect(diagnostic.position).to eq("#{path}:2")
    expect(diagnostic.origin.section).to eq("data-source")
    expect(diagnostic.origin.id).to eq("demo")
    expect(diagnostic.params["supported"]).to eq(["1"])
    expect(diagnostic.params["compatibility"]).to eq("exact")
    expect(diagnostic.params["migration"]).to eq("none")
    expect(diagnostic.remediation).to include("schema_version")

    supported_yaml = "schema_version: \"1\"\nid: demo\n"
    expect(NextGraph::LmlSchemaVersionPolicy.diagnostics(
             "data-source", Psych.safe_load(supported_yaml), path: path, text: supported_yaml
           )).to eq([])

    missing = NextGraph::LmlSchemaVersionPolicy.diagnostics(
      "config", { "id" => "demo" }, path: path, text: "id: demo\n"
    )
    expect(missing.map(&:code)).to eq(["mxg:schema/missing-version"])
    expect(missing.first.position).to eq("#{path}:1")

    expect { NextGraph::LmlSchemaVersionPolicy.policy_for("bogus") }.to raise_error(ArgumentError)
  end

  it "records schema_version, compatibility policy and checksums in the manifest" do
    manifest = NextGraph::LmlSchemaGenerator.manifest
    expect(manifest["schema_version"]).to eq(NextGraph::SCHEMA_VERSION)
    expect(manifest["policy"]["compatibility"]).to eq("exact")
    expect(manifest["policy"]["migration"]).to eq("none")
    expect(manifest["documents"].keys).to match_array(NextGraph::LmlSchema::DOCUMENTS.keys)
    files = NextGraph::LmlSchemaGenerator.files
    manifest["documents"].each do |document, entry|
      expect(entry["schema_version"]).to eq(NextGraph::SCHEMA_VERSION)
      expect(entry["supported_versions"]).to eq([NextGraph::SCHEMA_VERSION])
      expect(entry["compatibility"]).to eq("exact")
      expect(entry["migration"]).to eq("none")
      expect(entry["checksum"]).to eq("sha256:#{Digest::SHA256.hexdigest(files.fetch(entry["schema"]))}")
    end
    expect(manifest["models"].keys).to match_array(NextGraph::LmlSchema::MODEL_ANNOTATIONS.keys)
    manifest["models"].each do |_model, entry|
      expect(entry["schema_version"]).to eq(NextGraph::SCHEMA_VERSION)
      expect(entry["compatibility"]).to eq("exact")
      expect(entry["checksum"]).to eq("sha256:#{Digest::SHA256.hexdigest(files.fetch(entry["lml"]))}")
    end

    schemas = NextGraph::LmlSchemaGenerator.schemas
    NextGraph::LmlSchema::DOCUMENTS.each_key do |document|
      expect(schemas.fetch(document)["properties"]["schema_version"])
        .to eq("const" => NextGraph::SCHEMA_VERSION)
    end
  end

  it "generates loadable Ruby bindings from the LML with faithful types and wire mappings" do
    path = File.join(generated_dir, "bindings/ruby/next_graph_generated.rb")
    source = File.read(path)
    expect { RubyVM::InstructionSequence.compile(source) }.not_to raise_error
    load path unless defined?(NextGraph::Generated::Config::File)

    expect(NextGraph::Generated::Config::DataSource.attributes[:config_attributes].type)
      .to eq(NextGraph::Config::DataSource.attributes[:config_attributes].type)
    expect(NextGraph::Generated::Config::Process.attributes[:processor_method].type)
      .to eq(NextGraph::Config::Process.attributes[:processor_method].type)
    expect(NextGraph::Generated::Projection::Compose.new.order).to eq("source")
    expect(NextGraph::Generated::Projection::Compose.new.context).to be(true)
    expect(NextGraph::Generated::Projection::Compose.new.include_kinds).to eq([])
    expect(NextGraph::Generated::Projection::Definition.new.schema_version).to eq("1")
    expect(NextGraph::Generated::Projection::Definition.new.parameters).to eq([])

    datasource = NextGraph::Generated::Config::DataSource.from_hash(
      "id" => "doc", "file" => "x.adoc", "attributes" => { "role" => "code" },
      "aliases" => ["ISO 32000-2"]
    )
    expect(datasource.config_attributes).to eq("role" => "code")
    expect(datasource.to_hash["attributes"]).to eq("role" => "code")
    expect(datasource.aliases).to eq(["ISO 32000-2"])

    process = NextGraph::Generated::Config::Process.from_hash(
      "id" => "p", "processor" => "metanorma", "method" => "compile",
      "input" => { "source" => "doc" }, "output" => "out"
    )
    expect(process.processor_method).to eq("compile")
    expect(process.input).to eq("source" => "doc")
    expect(process.to_hash["method"]).to eq("compile")

    projection = NextGraph::Generated::Projection::Definition.from_hash(
      "name" => "pages",
      "derive" => [{ "name" => "fold-amendments" }],
      "emit" => [{ "kind" => "site-spa" }]
    )
    expect(projection.derives.map(&:name)).to eq(["fold-amendments"])
    expect(projection.emits.map(&:kind)).to eq(["site-spa"])

    model = NextGraph::Generated::Config::Model.from_hash(
      "id" => "part", "kind" => "metanorma:collection@1",
      "children" => [{ "id" => "child", "kind" => "file:yaml" }]
    )
    expect(model.children.map(&:id)).to eq(["child"])

    Dir.mktmpdir("mxg-lml-bindings") do |dir|
      NextGraph::ConfigScaffold.new(dir: dir, id: "demo").write
      input = File.join(dir, "input.yml")
      text = File.read(input)
      generated = NextGraph::Generated::Config::File.from_yaml(text)
      original = NextGraph::Config::File.from_yaml(text)
      expect(generated.id).to eq(original.id)
      expect(generated.data_sources.map(&:id)).to eq(original.data_sources.map(&:id))
      expect(generated.data_sources.map(&:file)).to eq(original.data_sources.map(&:file))
    end
  end


  it "integrates generated schema and version-policy diagnostics into the config loader" do
    Dir.mktmpdir("mxg-lml-loader") do |dir|
      path = write(dir, "input.yml", <<~YAML)
        schema_version: "2"
        id: demo
        data_sources:
          - {id: doc, file: doc.adoc}
      YAML
      diagnostics = NextGraph::GraphConfigSchema.new(path, File.read(path)).diagnostics
      policy = diagnostics.find { |diagnostic| diagnostic.code == "mxg:schema/unsupported-version" }
      expect(policy).not_to be_nil
      expect(policy.position).to eq("#{path}:1")
      expect(policy.origin.section).to eq("data-source")
      expect(policy.origin.id).to eq("demo")
      expect(policy.params["compatibility"]).to eq("exact")
      expect(policy.params["migration"]).to eq("none")
      expect(diagnostics.map(&:code)).to include("mxg:config/unsupported-schema-version")

      resolver = NextGraph::GraphResolver.new([path])
      expect(resolver.config_diagnostics.map(&:code)).to include("mxg:schema/unsupported-version")
      expect(NextGraph::GraphValidator.new(resolver).valid?).to be(false)

      missing_path = write(dir, "missing-version.yml", <<~YAML)
        id: demo
        data_sources:
          - {id: doc, file: doc.adoc}
      YAML
      missing = NextGraph::GraphConfigSchema.new(missing_path, File.read(missing_path)).diagnostics
      expect(missing.map(&:code)).to include(
        "mxg:schema/missing-version", "mxg:config/missing-schema-version"
      )
      expect(missing.find { |diagnostic| diagnostic.code == "mxg:schema/missing-version" }.position)
        .to eq("#{missing_path}:1")

      empty_sources = write(dir, "empty-sources.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources: []
      YAML
      empty = NextGraph::GraphConfigSchema.new(empty_sources, File.read(empty_sources)).diagnostics
      min_items = empty.find { |diagnostic| diagnostic.code == "mxg:schema/min-items" }
      expect(min_items).not_to be_nil
      expect(min_items.position).to eq("#{empty_sources}:3")
      expect(min_items.origin.section).to eq("data-source")
      expect(min_items.origin.id).to eq("demo")
      expect(min_items.params["data_pointer"]).to eq("/data_sources")
      expect(NextGraph::GraphResolver.new([empty_sources]).config_diagnostics.map(&:code))
        .to include("mxg:schema/min-items")

      missing_id = write(dir, "missing-id.yml", <<~YAML)
        schema_version: "1"
        data_sources:
          - {id: doc, file: doc.adoc}
      YAML
      root_missing = NextGraph::GraphConfigSchema.new(missing_id, File.read(missing_id)).diagnostics
      expect(root_missing.find { |diagnostic| diagnostic.code == "mxg:schema/missing-key" }.message)
        .to include("id")

      unknown = write(dir, "unknown.yml", <<~YAML)
        schema_version: "1"
        id: demo
        bogus: 1
        data_sources:
          - {id: doc, file: doc.adoc}
      YAML
      unknown_diagnostics = NextGraph::GraphConfigSchema.new(unknown, File.read(unknown)).diagnostics
      expect(unknown_diagnostics.select { |diagnostic| diagnostic.code == "mxg:schema/unknown-key" })
        .to be_empty

      qualified = write(dir, "qualified.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {id: doc/source, file: doc.adoc, kind: file:metanorma+adoc}
      YAML
      expect(NextGraph::GraphConfigSchema.new(qualified, File.read(qualified)).diagnostics).to eq([])
      expect(generated_schemas.fetch("data-source").valid?(Psych.safe_load(File.read(qualified))))
        .to be(true)
    end
  end

  it "declares the exact-match compatibility and migration policy per document and model" do
    policies = NextGraph::LmlSchemaVersionPolicy.policies
    expect(policies.keys).to match_array(NextGraph::LmlSchema::DOCUMENTS.keys)
    policies.each_value do |policy|
      expect(policy).to include(
        "schema_version" => NextGraph::SCHEMA_VERSION,
        "supported_versions" => [NextGraph::SCHEMA_VERSION],
        "compatibility" => "exact",
        "migration" => "none",
      )
    end

    manifest = NextGraph::LmlSchemaGenerator.manifest
    expect(manifest["policy"]).to include("compatibility" => "exact", "migration" => "none")
    manifest["documents"].each_value do |entry|
      expect(entry).to include(
        "compatibility" => "exact", "migration" => "none",
        "supported_versions" => [NextGraph::SCHEMA_VERSION]
      )
    end
    manifest["models"].each_value do |entry|
      expect(entry).to include(
        "compatibility" => "exact", "migration" => "none",
        "schema_version" => NextGraph::SCHEMA_VERSION
      )
    end

    path = "/tmp/mxg-schema/input.yml"
    %w[0 2 9].each do |version|
      yaml = "schema_version: \"#{version}\"\nid: demo\n"
      diagnostics = NextGraph::LmlSchemaGenerator.version_diagnostics(
        "data-source", { "schema_version" => version, "id" => "demo" },
        path: path, text: yaml
      )
      expect(diagnostics.map(&:code)).to eq(["mxg:schema/unsupported-version"])
      expect(diagnostics.first.params["migration"]).to eq("none")
    end
  end

  it "fails the clean-regeneration check on changed or stale generated artifacts" do
    Dir.mktmpdir("mxg-lml-check") do |dir|
      expect(NextGraph::LmlSchemaGenerator.write(dir)).not_to be_empty
      expect(NextGraph::LmlSchemaGenerator.write(dir, check: true)).to eq([])

      manifest_path = File.join(dir, "schema/manifest.json")
      File.write(manifest_path, "{}\n")
      expect(NextGraph::LmlSchemaGenerator.write(dir, check: true)).to eq(["schema/manifest.json"])
      expect(File.read(manifest_path)).to eq("{}\n")
      expect(NextGraph::LmlSchemaGenerator.write(dir)).to eq(["schema/manifest.json"])

      stale = File.join(dir, "schema/json/stale.schema.json")
      File.write(stale, "{}\n")
      expect(NextGraph::LmlSchemaGenerator.write(dir, check: true))
        .to eq(["schema/json/stale.schema.json"])
      expect(File.file?(stale)).to be(true)
    end

    workflow = File.read(File.join(NextGraph::ROOT, ".github/workflows/rspec.yml"))
    expect(workflow).to include("script/generate_lml_schema.rb --check")
  end

  it "compares against the legacy schemas without touching them" do
    report = NextGraph::LmlSchemaGenerator.compare_with_legacy
    expect(report.keys).to match_array(%w[data-source processes output config])
    report.each_value { |differences| expect(differences).to be_an(Array) }
    NextGraph::GraphSchemaGenerator::NAMES.each do |name|
      expect(File.file?(File.join(NextGraph::ROOT, "schemas", "#{name}.schema.json"))).to be(true)
    end
  end
end
