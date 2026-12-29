# frozen_string_literal: true

require "spec_helper"
require "psych"
require "json_schemer"
require "json"
require "fileutils"
require "tmpdir"

RSpec.describe "configuration schemas and schema diagnostics" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def scaffold(dir)
    NextGraph::ConfigScaffold.new(dir: dir, id: "demo").write
    File.join(dir, "input.yml")
  end

  it "generates the committed JSON Schemas from the model definition" do
    dir = File.join(NextGraph::ROOT, "schemas")
    NextGraph::GraphSchemaGenerator::NAMES.each do |name|
      path = File.join(dir, "#{name}.schema.json")
      expect(File.file?(path)).to be(true), "missing #{path}"
      expect(File.read(path)).to eq(NextGraph::GraphSchemaGenerator.render(name))
    end
    expect(NextGraph::GraphSchemaGenerator.write(dir, check: true)).to eq([])
  end

  it "keeps the schema section keys aligned with the Config classes" do
    def config_keys(klass)
      klass.attributes.keys.map do |key|
        case key
        when :config_attributes then "attributes"
        when :processor_method then "method"
        when :includes then "include"
        else key.to_s
        end
      end.sort
    end

    expect(NextGraph::GraphConfigSchema::ROOT_KEYS.sort).to eq(
      config_keys(NextGraph::Config::File)
    )
    expect(NextGraph::GraphConfigSchema::SECTION_KEYS["data_sources"].sort)
      .to eq(config_keys(NextGraph::Config::DataSource))
    expect(NextGraph::GraphConfigSchema::SECTION_KEYS["models"].sort)
      .to eq(config_keys(NextGraph::Config::Model))
    expect(NextGraph::GraphConfigSchema::SECTION_KEYS["processes"].sort)
      .to eq(config_keys(NextGraph::Config::Process))
    expect(NextGraph::GraphConfigSchema::SECTION_KEYS["outputs"].sort)
      .to eq(config_keys(NextGraph::Config::Output))
    expect(NextGraph::GraphConfigSchema::SECTION_KEYS["components"].sort)
      .to eq(config_keys(NextGraph::Config::Component))
    expect(NextGraph::GraphConfigSchema::SECTION_KEYS["expansions"].sort)
      .to eq(config_keys(NextGraph::Config::Expansion))
  end

  it "validates the scaffold config identically in json_schemer and the loader" do
    Dir.mktmpdir("mxg-schema") do |dir|
      input = scaffold(dir)
      schemas = NextGraph::GraphSchemaGenerator.schemas.transform_values do |schema|
        JSONSchemer.schema(schema)
      end

      %w[input processes output].each do |name|
        path = File.join(dir, "#{name}.yml")
        data = Psych.safe_load(File.read(path))
        schema_name = { "input" => "data-source", "processes" => "processes",
                        "output" => "output" }.fetch(name)
        expect(schemas[schema_name].valid?(data)).to be(true), "#{path} failed schema"
      end

      validator = NextGraph::GraphValidator.new(NextGraph::GraphResolver.new([input]))
      expect(validator.valid?).to be(true)
      expect(validator.diagnostics).to eq([])
    end
  end

  it "reports unknown keys, bad types, missing keys and schema versions with positions" do
    Dir.mktmpdir("mxg-schema") do |dir|
      path = write(dir, "input.yml", <<~YAML)
        schema_version: "9"
        id: demo
        bogus: 1
        strict: "yes"
        data_sources:
          - {id: doc, file: doc.adoc, kind: file:metanorma+adoc}
      YAML
      diagnostics = NextGraph::GraphConfigSchema.new(path, File.read(path)).diagnostics
      by_code = diagnostics.group_by(&:code)

      expect(by_code["mxg:config/unknown-key"].map(&:position)).to eq(["#{path}:3"])
      expect(by_code["mxg:config/unsupported-schema-version"].map(&:position))
        .to eq(["#{path}:1"])
      expect(by_code["mxg:config/invalid-type"].map(&:message))
        .to include("\"strict\" must be a boolean, got \"yes\"")

      missing = write(dir, "missing.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {file: doc.adoc}
      YAML
      missing_diagnostics = NextGraph::GraphConfigSchema.new(missing, File.read(missing)).diagnostics
      expect(missing_diagnostics.map(&:code)).to include("mxg:config/missing-key")

      both = write(dir, "both.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {id: doc, file: doc.adoc, root: docs, kind: file:metanorma+adoc}
      YAML
      both_diagnostics = NextGraph::GraphConfigSchema.new(both, File.read(both)).diagnostics
      expect(both_diagnostics.map(&:code)).to include("mxg:config/invalid-location")
    end
  end

  it "rejects a config that violates the generated schema in the loader too" do
    Dir.mktmpdir("mxg-schema") do |dir|
      input = write(dir, "input.yml", <<~YAML)
        schema_version: "1"
        id: demo
        bogus: 1
        data_sources:
          - {id: doc, file: doc.adoc, kind: file:metanorma+adoc}
      YAML
      schema = JSONSchemer.schema(NextGraph::GraphSchemaGenerator.schemas["data-source"])
      data = Psych.safe_load(File.read(input))
      expect(schema.valid?(data)).to be(false)

      resolver = NextGraph::GraphResolver.new([input])
      validator = NextGraph::GraphValidator.new(resolver)
      expect(validator.valid?).to be(false)
      diagnostic = validator.diagnostics.find { |item| item.code == "mxg:config/unknown-key" }
      expect(diagnostic.position).to eq("#{input}:3")
    end
  end
end
