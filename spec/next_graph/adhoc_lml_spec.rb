# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe "adhoc LML typed extensibility and governance" do
  let(:fixture_dir) { File.join(__dir__, "fixtures", "adhoc_lml") }
  let(:declaration_path) { File.join(fixture_dir, "ocean_requirement.yml") }
  let(:lml_path) { File.join(fixture_dir, "ocean_requirement.lml") }
  let(:declaration) { NextGraph::AdhocLml::Declaration.load(declaration_path) }
  let(:families) { Class.new(NextGraph::NodeFamilies) }
  let(:registry) do
    NextGraph::AdhocLml::Registry.new(node_families: families)
  end

  let(:valid_data) do
    {
      "id" => "R-1",
      "title" => "Keep clear",
      "statement" => "Channels shall be kept clear.",
      "priority" => "must",
      "tags" => %w[channel safety],
    }
  end

  before { NextGraph::AdhocLml.register! }
  after do
    NextGraph::ArtifactKinds.reset!
    NextGraph::AdhocLml.reset_registry!(
      node_families: Class.new(NextGraph::NodeFamilies)
    )
  end

  def declaration_from(yaml)
    NextGraph::AdhocLml::Declaration.from_yaml(yaml)
  end

  def codes(diagnostics)
    diagnostics.map(&:code)
  end

  it "parses and round-trips the content-defined declaration through lutaml-model" do
    expect(declaration.kind).to eq("ocean:requirement@1")
    expect(declaration.governance.authority).to eq("ocean")
    expect(declaration.governance.license).to eq("CC-BY-4.0")
    expect(declaration.fields.map(&:name))
      .to eq(%w[id title statement priority tags])
    expect(declaration.fields.find { |field| field.name == "tags" }.collection?)
      .to be(true)
    expect(declaration.fields.find { |field| field.name == "statement" }.required?)
      .to be(true)
    expect(declaration.field_named("priority").allowed_values)
      .to eq(%w[must should may])

    from_yaml = NextGraph::AdhocLml::Declaration.from_yaml(declaration.to_yaml)
    from_json = NextGraph::AdhocLml::Declaration.from_json(declaration.to_json)
    expect(from_yaml.report).to eq(declaration.report)
    expect(from_json.report).to eq(declaration.report)

    graph_kind = declaration.graph_kind
    expect(graph_kind.kind).to eq("ocean:requirement@1")
    expect(graph_kind.namespace).to eq("ocean")
    expect(graph_kind.name).to eq("requirement")
    expect(graph_kind.version).to eq("1")
    expect(graph_kind.category).to eq("adhoc")
  end

  it "registers a content-defined node family into NodeFamilies without an engine change" do
    result = registry.register(declaration, namespaces: { "ocean" => "./ocean" })
    expect(result.registered?).to be(true)
    expect(result.diagnostics).to eq([])
    expect(result.kind).to eq("ocean:requirement@1")
    expect(result.family).to be_a(NextGraph::NodeFamily)
    expect(result.family.name).to eq("adhoc:ocean")
    expect(result.family.namespaces).to eq(["ocean"])
    expect(result.family.category).to eq("adhoc")

    family = families.for_kind("ocean:requirement@1")
    expect(family).not_to be_nil
    expect(family.namespaces).to include("ocean")
    expect(families.names).to include("adhoc:ocean")
    expect(registry.family_for("ocean:requirement@1")).to eq(result.family)
    expect(registry.known_kinds).to eq(["ocean:requirement@1"])
    expect(registry.graph_kinds.map(&:kind)).to eq(["ocean:requirement@1"])

    catalogue = NextGraph::GraphKinds.load(
      File.join(NextGraph::ROOT, "models.yml")
    )
    expect(catalogue.key?("ocean:requirement@1")).to be(false)
    registry.apply_to_catalogue(catalogue)
    expect(catalogue.key?("ocean:requirement@1")).to be(true)
    expect(catalogue["ocean:requirement@1"].category).to eq("adhoc")
  end

  describe "governance validation" do
    it "rejects reserved engine namespaces" do
      bad = declaration_from(<<~YAML)
        schema_version: "1"
        kind: metanorma:thing@1
        governance: {authority: metanorma}
        fields:
          - {name: id, type: string}
      YAML
      result = registry.register(bad)
      expect(result.registered?).to be(false)
      expect(codes(result.diagnostics)).to include("mxg:adhoc/reserved-namespace")
    end

    it "requires the namespace to be bound when namespace bindings are declared" do
      result = registry.register(declaration, namespaces: { "acme" => "./acme" })
      expect(result.registered?).to be(false)
      expect(codes(result.diagnostics)).to include("mxg:adhoc/unbound-namespace")
    end

    it "requires a minting authority" do
      bad = declaration_from(<<~YAML)
        schema_version: "1"
        kind: ocean:no-authority@1
        fields:
          - {name: id, type: string}
      YAML
      result = registry.register(bad)
      expect(result.registered?).to be(false)
      expect(codes(result.diagnostics)).to include("mxg:adhoc/missing-authority")
    end

    it "reports invalid kind references, mismatched parts, duplicate fields and unsupported types" do
      invalid = declaration_from(<<~YAML)
        schema_version: "1"
        kind: not-a-kind-ref
        governance: {authority: ocean}
        fields:
          - {name: id, type: string}
      YAML
      expect(codes(registry.register(invalid).diagnostics))
        .to include("mxg:adhoc/invalid-kind")

      mismatch = declaration_from(<<~YAML)
        schema_version: "1"
        kind: ocean:requirement@1
        namespace: other
        governance: {authority: ocean}
        fields:
          - {name: id, type: string}
      YAML
      expect(codes(registry.register(mismatch).diagnostics))
        .to include("mxg:adhoc/kind-mismatch")

      duplicate = declaration_from(<<~YAML)
        schema_version: "1"
        kind: ocean:dup@1
        governance: {authority: ocean}
        fields:
          - {name: id, type: string}
          - {name: id, type: string}
          - {name: body, type: blob}
      YAML
      diagnostic_codes = codes(registry.register(duplicate).diagnostics)
      expect(diagnostic_codes).to include(
        "mxg:adhoc/duplicate-field", "mxg:adhoc/unsupported-type"
      )
    end

    it "enforces version conflicts, regression and compatibility" do
      v1 = declaration_from(<<~YAML)
        schema_version: "1"
        kind: ocean:policy@1
        governance: {authority: ocean}
        fields:
          - {name: id, type: string, required: true}
          - {name: statement, type: string, required: true}
      YAML
      expect(registry.register(v1).registered?).to be(true)

      conflict = declaration_from(<<~YAML)
        schema_version: "1"
        kind: ocean:policy@1
        governance: {authority: ocean}
        fields:
          - {name: id, type: string, required: true}
      YAML
      conflict_result = registry.register(conflict)
      expect(conflict_result.registered?).to be(false)
      expect(codes(conflict_result.diagnostics))
        .to include("mxg:adhoc/version-conflict")

      incompatible = declaration_from(<<~YAML)
        schema_version: "1"
        kind: ocean:policy@1.1
        governance: {authority: ocean}
        fields:
          - {name: id, type: string, required: true}
      YAML
      incompatible_result = registry.register(incompatible)
      expect(incompatible_result.registered?).to be(false)
      expect(codes(incompatible_result.diagnostics))
        .to include("mxg:adhoc/incompatible-version")

      compatible = declaration_from(<<~YAML)
        schema_version: "1"
        kind: ocean:policy@1.1
        governance: {authority: ocean}
        fields:
          - {name: id, type: string, required: true}
          - {name: statement, type: string, required: true}
          - {name: tags, type: string, collection: true}
      YAML
      expect(registry.register(compatible).registered?).to be(true)

      regression = declaration_from(<<~YAML)
        schema_version: "1"
        kind: ocean:policy@0.9
        governance: {authority: ocean}
        fields:
          - {name: id, type: string, required: true}
      YAML
      expect(codes(registry.register(regression).diagnostics))
        .to include("mxg:adhoc/version-regression")

      major = declaration_from(<<~YAML)
        schema_version: "1"
        kind: ocean:policy@2
        governance: {authority: ocean}
        fields:
          - {name: id, type: string, required: true}
      YAML
      expect(registry.register(major).registered?).to be(true)
    end
  end

  describe "compiled class serialization" do
    let(:compiled) { registry.register(declaration).klass }

    it "compiles a real Lutaml::Model::Serializable class from the declaration" do
      expect(compiled).to be < Lutaml::Model::Serializable
      expect(compiled.attributes.keys).to include(
        :id, :title, :statement, :priority, :tags
      )
    end

    it "round-trips instances through JSON, YAML, XML and key-value" do
      instance = compiled.from_hash(valid_data)

      from_json = compiled.from_json(instance.to_json)
      expect(from_json.id).to eq("R-1")
      expect(from_json.tags).to eq(%w[channel safety])
      expect(from_json.priority).to eq("must")

      from_yaml = compiled.from_yaml(instance.to_yaml)
      expect(from_yaml.statement).to eq("Channels shall be kept clear.")

      from_xml = compiled.from_xml(instance.to_xml)
      expect(from_xml.id).to eq("R-1")
      expect(from_xml.tags).to eq(%w[channel safety])
      expect(instance.to_xml).to include(
        '<requirement xmlns="https://example.org/ns/ocean/requirement">'
      )

      expect(compiled.from_hash(instance.to_hash).statement)
        .to eq("Channels shall be kept clear.")
    end

    it "validates required fields, types, collections, allowed values and unknown fields" do
      registry.register(declaration)
      missing = registry.hydrate(declaration, { "id" => "R-1" })
      expect(missing.valid?).to be(false)
      expect(codes(missing.diagnostics)).to include("mxg:adhoc/missing-field")

      bad_type = registry.hydrate(
        declaration,
        valid_data.merge("statement" => 42, "tags" => "not-a-list")
      )
      expect(bad_type.valid?).to be(false)
      expect(codes(bad_type.diagnostics))
        .to include("mxg:adhoc/invalid-value")

      bad_enum = registry.hydrate(
        declaration, valid_data.merge("priority" => "shall")
      )
      expect(bad_enum.valid?).to be(false)
      expect(codes(bad_enum.diagnostics))
        .to include("mxg:adhoc/invalid-value")

      unknown = registry.hydrate(
        declaration, valid_data.merge("bogus" => "x")
      )
      expect(unknown.valid?).to be(false)
      expect(codes(unknown.diagnostics))
        .to include("mxg:adhoc/unknown-field")

      valid = registry.hydrate(declaration, valid_data)
      expect(valid.valid?).to be(true)
      expect(valid.instance).to be_a(compiled)
      expect(valid.instance.tags).to eq(%w[channel safety])
    end
  end

  describe "serialization hooks" do
    let(:registration) { registry.register(declaration) }
    let(:instance) { registration.klass.from_hash(valid_data) }
    let(:document) do
      NextGraph::AdhocLml::Document.new(
        declaration: declaration, instances: [instance]
      )
    end

    it "registers the adhoc output model serializers and artifact kinds" do
      expect(NextGraph::OutputModels.lookup("AdhocLmlModel").serializers)
        .to include(
          "NextGraph::AdhocLml::JsonSerializer",
          "NextGraph::AdhocLml::YamlSerializer",
          "NextGraph::AdhocLml::XmlSerializer",
        )
      %w[adhoc-json adhoc-yaml adhoc-xml].each do |kind|
        expect(NextGraph::ArtifactKinds.lookup(kind)).not_to be_nil
        expect(NextGraph::ArtifactKinds.lookup(kind).output_model)
          .to eq("AdhocLmlModel")
      end
    end

    it "serializes an adhoc document to every output format through the serializers" do
      json = NextGraph::ArtifactKinds.lookup("adhoc-json").emit(document)
      yaml = NextGraph::ArtifactKinds.lookup("adhoc-yaml").emit(document)
      xml = NextGraph::ArtifactKinds.lookup("adhoc-xml").emit(document)
      expect(JSON.parse(json)).to include(
        "id" => "R-1", "statement" => "Channels shall be kept clear."
      )
      expect(yaml).to include("statement: Channels shall be kept clear.")
      expect(xml).to include("<statement>Channels shall be kept clear.</statement>")
      expect(NextGraph::AdhocLml::Serializer.render(document, format: "key_value"))
        .to eq([instance.to_hash])
    end
  end

  describe "graph integration and views" do
    let(:registration) { registry.register(declaration) }

    let(:acme_declaration) do
      declaration_from(<<~YAML)
        schema_version: "1"
        kind: acme:requirement@1
        title: Acme requirement
        governance: {authority: acme}
        fields:
          - {name: id, type: string, required: true}
          - {name: title, type: string}
          - {name: statement, type: string, required: true}
          - {name: priority, type: string, values: [must, should, may]}
          - {name: tags, type: string, collection: true}
      YAML
    end

    it "builds a graph node whose kind resolves through the node contract" do
      registration
      node_result = registry.node("ocean:requirement@1", valid_data)
      expect(node_result.valid?).to be(true)
      node = node_result.node
      expect(node).to be_a(NextGraph::GraphModel)
      expect(node.id).to eq("R-1")
      expect(node.kind).to eq("ocean:requirement@1")
      expect(node.content).to be_a(registration.klass)

      contract = NextGraph::NodeContract.build(node, families: families)
      expect(contract.kind).to eq("ocean:requirement@1")
      expect(contract.family).to eq(registration.family)
      expect(contract.title).to eq("Keep clear")
      expect(contract.address).to eq("node:ocean:requirement@1/R-1")
    end

    it "appears in a projection view as a user-defined node kind" do
      registry.register(acme_declaration)
      node_result = registry.node("acme:requirement@1", valid_data)
      expect(node_result.valid?).to be(true)

      definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: adhoc-view
        select:
          kind: "acme:requirement@1"
      YAML
      projection = NextGraph::Projection::Evaluator.new(
        definition: definition, nodes: [node_result.node]
      ).evaluate
      expect(projection.valid?).to be(true)
      entry = projection.output_model.entries.first
      expect(entry.id).to eq("R-1")
      expect(entry.kind).to eq("acme:requirement@1")
      expect(entry.title).to eq("Keep clear")
      expect(entry.attributes["statement"])
        .to eq("Channels shall be kept clear.")
    end

    it "accepts adhoc artifact kinds in a projection emit stage" do
      registry.register(acme_declaration)
      node_result = registry.node("acme:requirement@1", valid_data)
      definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: adhoc-emit
        select:
          kind: "acme:requirement@1"
        emit:
          - {kind: adhoc-json, destination: adhoc, path_template: "{slug}.json"}
      YAML
      projection = NextGraph::Projection::Evaluator.new(
        definition: definition, nodes: [node_result.node]
      ).evaluate
      expect(projection.valid?).to be(true)
      expect(projection.output_model.emissions.first.kind).to eq("adhoc-json")
    end

    it "derives an adhoc node from content-defined LML model source" do
      lml = File.read(lml_path)
      from_lml = NextGraph::AdhocLml::Declaration.from_lml(
        lml,
        type: "Requirement",
        kind: "ocean:lml-requirement@1",
        governance: { "authority" => "ocean", "maintainer" => "ocean-registry" },
      )
      expect(from_lml.kind).to eq("ocean:lml-requirement@1")
      expect(from_lml.fields.map(&:name))
        .to eq(%w[id title statement priority tags])
      expect(from_lml.field_named("id").required?).to be(true)
      expect(from_lml.field_named("tags").collection?).to be(true)

      result = registry.register(from_lml)
      expect(result.registered?).to be(true)
      instance = result.klass.from_hash(valid_data)
      expect(result.klass.from_json(instance.to_json).statement)
        .to eq("Channels shall be kept clear.")
      expect(result.klass.from_xml(instance.to_xml).tags)
        .to eq(%w[channel safety])
    end

    it "rejects ambiguous LML sources without a class selector" do
      lml = <<~LML
        models Ocean {
          class One { attribute id { type String cardinality 1 } }
          class Two { attribute id { type String cardinality 1 } }
        }
      LML
      expect do
        NextGraph::AdhocLml::Declaration.from_lml(
          lml, kind: "ocean:ambiguous@1",
               governance: { "authority" => "ocean" }
        )
      end.to raise_error(ArgumentError, /multiple classes/)
    end

    it "is accepted by GraphValidator once registered as an adhoc kind" do
      Dir.mktmpdir("mxg-adhoc-validate") do |dir|
        input = File.join(dir, "input.yml")
        File.write(input, <<~YAML)
          schema_version: "1"
          id: adhoc-demo
          data_sources:
            - {id: req-1, file: req.yaml, kind: "ocean:requirement@1"}
        YAML
        File.write(File.join(dir, "req.yaml"), "id: req-1\n")

        NextGraph::AdhocLml.reset_registry!(node_families: families)
        resolver = NextGraph::GraphResolver.new([input])
        before = NextGraph::GraphValidator.new(resolver)
        expect(before.valid?).to be(false)
        expect(before.diagnostics.map(&:code))
          .to include("mxg:validation/unknown-kind")

        registry.register(declaration)
        NextGraph::AdhocLml.reset_registry!(node_families: families)
        NextGraph::AdhocLml.register(declaration)
        after = NextGraph::GraphValidator.new(resolver)
        expect(after.valid?).to be(true)
        expect(after.diagnostics.map(&:code))
          .not_to include("mxg:validation/unknown-kind")
      end
    end

    it "accepts registered kinds through an explicit kind_registry catalogue" do
      Dir.mktmpdir("mxg-adhoc-catalogue") do |dir|
        input = File.join(dir, "input.yml")
        File.write(input, <<~YAML)
          schema_version: "1"
          id: adhoc-demo
          data_sources:
            - {id: req-1, file: req.yaml, kind: "ocean:requirement@1"}
        YAML
        File.write(File.join(dir, "req.yaml"), "id: req-1\n")

        NextGraph::AdhocLml.reset_registry!(node_families: families)
        registry.register(declaration)
        catalogue = NextGraph::GraphKinds.load(
          File.join(NextGraph::ROOT, "models.yml")
        )
        registry.apply_to_catalogue(catalogue)
        resolver = NextGraph::GraphResolver.new([input])
        validator = NextGraph::GraphValidator.new(
          resolver, kind_registry: catalogue
        )
        expect(validator.valid?).to be(true)
        expect(validator.diagnostics.map(&:code))
          .not_to include("mxg:validation/unknown-kind")
      end
    end

    it "registers declarations from content files through the module registry" do
      NextGraph::AdhocLml.reset_registry!(node_families: families)
      result = NextGraph::AdhocLml.register_file(
        declaration_path, namespaces: { "ocean" => "./ocean" }
      )
      expect(result.registered?).to be(true)
      expect(NextGraph::AdhocLml.registry.known_kinds)
        .to include("ocean:requirement@1")
      hydrated = NextGraph::AdhocLml.registry.hydrate(
        "ocean:requirement@1", valid_data
      )
      expect(hydrated.valid?).to be(true)
      expect(families.for_kind("ocean:requirement@1")).not_to be_nil
    end
  end
end
