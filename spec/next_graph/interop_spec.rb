# frozen_string_literal: true

require "spec_helper"

RSpec.describe "interop projections" do
  let(:collection) { Metanorma::Document::Collection }

  def node(id:, kind:, title:, canonical:, locale: "en", metadata: {},
           aliases: [])
    collection::InformationNode.new(
      id: id, kind: kind, title: title,
      identity: collection::Identity.new(
        canonical: canonical, aliases: aliases, content_hash: "hash-#{id}"
      ),
      variant: collection::Variant.new(
        edition: "4.10.0", locale: locale, language: locale, script: "Latn",
        stage: "in-force"
      ),
      metadata: metadata,
    )
  end

  let(:nodes) do
    [
      node(id: "concept-sounding-en", kind: "concept", title: "Sounding",
           canonical: "urn:collection:s4#concept:sounding", locale: "en",
           aliases: ["depth measurement"],
           metadata: {
             "definition" => "The vertical distance from chart datum to the seabed.",
           }),
      node(id: "concept-sounding-fr", kind: "concept", title: "Sondage",
           canonical: "urn:collection:s4#concept:sounding", locale: "fr",
           aliases: ["mesure de profondeur"],
           metadata: {
             "definition" => "Distance verticale entre le niveau de reference et le fond.",
           }),
      node(id: "unit-metre", kind: "unit", title: "metre",
           canonical: "urn:collection:s4#unit:metre", locale: "en",
           metadata: { "symbol" => "m" }),
      node(id: "req-chart-datum", kind: "requirement", title: "Chart datum",
           canonical: "urn:collection:s4#requirement:chart-datum", locale: "en",
           metadata: {
             "statement" => "Depths are reduced to chart datum.",
             "priority" => "must",
             "identifiers" => { "glossarist" => "c-123" },
           }),
      node(id: "quantity-max-depth", kind: "quantity", title: "Maximum depth",
           canonical: "urn:collection:s4#quantity:max-depth", locale: "en",
           metadata: { "value" => 2, "unit" => "km" }),
    ]
  end

  let(:graph) do
    collection::Graph.new(nodes: nodes, relations: [], metadata: {})
  end

  let(:projection) do
    definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
      schema_version: "1"
      name: s4-vocab
      select:
        predicates:
          - {field: kind, operator: in, values: [concept, unit, requirement, quantity]}
    YAML
    NextGraph::Projection::Evaluator.new(
      definition: definition, graph: graph
    ).evaluate
  end

  let(:mapping_path) do
    File.join(__dir__, "fixtures", "interop", "s4_interop.yml")
  end
  let(:mapping) { NextGraph::Interop::Definition.load(mapping_path) }
  let(:result) { NextGraph::Interop.map(projection, definition: mapping) }

  def resource_for(result, iri)
    result.output_model.resources.find { |resource| resource.iri == iri }
  end

  def triples_for(resource, predicate)
    resource.triples.select { |triple| triple.predicate == predicate }
  end

  before { NextGraph::Interop.register! }
  after { NextGraph::ArtifactKinds.reset! }

  it "round-trips the declarative mapping definition through YAML and JSON" do
    from_yaml = NextGraph::Interop::Definition.from_yaml(mapping.to_yaml)
    from_json = NextGraph::Interop::Definition.from_json(mapping.to_json)
    expect(from_yaml.report).to eq(mapping.report)
    expect(from_json.report).to eq(mapping.report)
    expect(mapping.kind_mappings.map(&:source))
      .to eq(%w[concept unit requirement quantity])
    expect(mapping.kind_mappings.first.target).to eq("skos:Concept")
    expect(mapping.units.map(&:symbol)).to eq(%w[m m km km])
    expect(mapping.locale.tags.map(&:source)).to include("en", "fr")
    expect(mapping.address.template).to eq("{base}/{kind}/{stem}")
    expect(mapping.identifiers.map(&:scheme)).to eq(%w[urn doi])
  end

  it "matches the reference JSON-LD fixture" do
    expected = File.read(
      File.join(__dir__, "fixtures", "interop", "s4_interop.jsonld")
    )
    expect(result.valid?).to be(true)
    expect(NextGraph::Interop.emit(result, format: "json-ld")).to eq(expected)
    expect(result.report["output_model"]["resources"].size).to eq(4)
  end

  it "matches the reference Turtle fixture" do
    expected = File.read(
      File.join(__dir__, "fixtures", "interop", "s4_interop.ttl")
    )
    expect(NextGraph::Interop.emit(result, format: "turtle")).to eq(expected)
  end

  it "matches the reference N-Triples fixture" do
    expected = File.read(
      File.join(__dir__, "fixtures", "interop", "s4_interop.nt")
    )
    expect(NextGraph::Interop.emit(result, format: "ntriples")).to eq(expected)
  end

  it "maps concepts to SKOS, merging locale variants on shared identity" do
    resource = resource_for(
      result, "https://example.org/s4/vocab/concept/sounding"
    )
    expect(resource).not_to be_nil
    expect(resource.types)
      .to eq(["http://www.w3.org/2004/02/skos/core#Concept"])
    expect(resource.source_ids)
      .to contain_exactly("concept-sounding-en", "concept-sounding-fr")

    labels = triples_for(
      resource, "http://www.w3.org/2004/02/skos/core#prefLabel"
    )
    expect(labels.map { |triple| [triple.object.value, triple.object.language] })
      .to contain_exactly(["Sondage", "fr"], ["Sounding", "en"])

    aliases = triples_for(
      resource, "http://www.w3.org/2004/02/skos/core#altLabel"
    )
    expect(aliases.map { |triple| [triple.object.value, triple.object.language] })
      .to contain_exactly(
        ["depth measurement", "en"], ["mesure de profondeur", "fr"]
      )

    identifiers = triples_for(resource, "http://purl.org/dc/terms/identifier")
    expect(identifiers.size).to eq(1)
    expect(identifiers.first.object.value)
      .to eq("https://doi.org/10.1000/sounding")
    expect(identifiers.first.object.datatype)
      .to eq("http://www.w3.org/2001/XMLSchema#anyURI")
  end

  it "maps units to QUDT/OM and translates the subject through the unit IRI" do
    resource = resource_for(result, "http://qudt.org/vocab/unit/M")
    expect(resource).not_to be_nil
    expect(resource.types).to eq(
      %w[
        http://qudt.org/schema/qudt/Unit
        http://www.ontology-of-units-of-measure.org/resource/om-2/Unit
      ]
    )
    symbol = triples_for(resource, "http://qudt.org/schema/qudt/symbol")
    expect(symbol.map { |triple| triple.object.value }).to eq(["m"])
  end

  it "converts quantity values through the unit factor and emits unit links" do
    resource = resource_for(
      result, "https://example.org/s4/vocab/quantity/max-depth"
    )
    value = triples_for(resource, "http://qudt.org/schema/qudt/value").first
    expect(value.object.value).to eq("2000")
    expect(value.object.datatype)
      .to eq("http://www.w3.org/2001/XMLSchema#decimal")

    qudt_unit = triples_for(resource, "http://qudt.org/schema/qudt/unit").first
    expect(qudt_unit.object.iri).to eq("http://qudt.org/vocab/unit/KiloM")
    om_unit = triples_for(
      resource,
      "http://www.ontology-of-units-of-measure.org/resource/om-2/hasUnit"
    ).first
    expect(om_unit.object.iri)
      .to eq("http://www.ontology-of-units-of-measure.org/resource/om-2/kilometre")
  end

  it "maps requirements to CITO/SPECIF with URN identifiers and Glossarist federation" do
    resource = resource_for(
      result, "https://example.org/s4/vocab/requirement/chart-datum"
    )
    expect(resource.types).to contain_exactly(
      "http://purl.obolibrary.org/obo/CITO_Requirement",
      "https://specif.de/v1.2/Requirement",
    )
    identifier = triples_for(resource, "http://purl.org/dc/terms/identifier").first
    expect(identifier.object.value)
      .to eq("urn:metanorma:s4:requirement:chart-datum")
    federation = triples_for(
      resource, "http://www.w3.org/2004/02/skos/core#exactMatch"
    ).first
    expect(federation.object.iri)
      .to eq("https://glossarist.example/concept/c-123")
    priority = triples_for(resource, "https://example.org/s4/vocab/priority").first
    expect(priority.object.value).to eq("must")
  end

  it "maps ODRL permission claims with IRI-valued properties" do
    nodes = [
      node(id: "perm-1", kind: "permission", title: "Reproduce sounding",
           canonical: "urn:collection:s4#permission:1",
           metadata: {
             "target" => "https://example.org/s4/vocab/concept/sounding",
             "action" => "reproduce",
           }),
    ]
    graph = collection::Graph.new(nodes: nodes, relations: [], metadata: {})
    definition = NextGraph::Interop::Definition.from_yaml(<<~YAML)
      schema_version: "1"
      name: odrl-permissions
      kind_mappings:
        - source: permission
          target: odrl:Permission
          label_predicate: rdfs:label
          properties:
            - {source: target, predicate: odrl:target, as_iri: true}
            - {source: action, predicate: odrl:action}
      address:
        base: "https://example.org/s4/vocab"
        template: "{base}/{kind}/{stem}"
      stems:
        - {kind: permission, strip: "urn:collection:s4#permission:"}
    YAML
    projection_definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
      schema_version: "1"
      name: permissions
      select: {kind: permission}
    YAML
    projection_result = NextGraph::Projection::Evaluator.new(
      definition: projection_definition, graph: graph
    ).evaluate
    evaluated = NextGraph::Interop.map(projection_result, definition: definition)
    expect(evaluated.valid?).to be(true)
    resource = resource_for(evaluated, "https://example.org/s4/vocab/permission/1")
    expect(resource.types).to eq(["http://www.w3.org/ns/odrl/2/Permission"])
    target = triples_for(resource, "http://www.w3.org/ns/odrl/2/target").first
    expect(target.object.iri).to eq("https://example.org/s4/vocab/concept/sounding")
    action = triples_for(resource, "http://www.w3.org/ns/odrl/2/action").first
    expect(action.object.value).to eq("reproduce")
  end

  it "maps namespaced kind references through the mapping's source vocabulary" do
    model = NextGraph::GraphModel.new(
      id: "glossarist-concept-1", kind: "glossarist:concept@3",
      attributes: NextGraph::GraphRecord.from(
        "title" => "Sounding",
        "canonical" => "urn:collection:s4#concept:sounding",
        "variant" => { "locale" => "en" },
      ),
    )
    projection_definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
      schema_version: "1"
      name: glossarist-concepts
      select: {kind: "glossarist:concept@3"}
    YAML
    projection_result = NextGraph::Projection::Evaluator.new(
      definition: projection_definition, nodes: [model]
    ).evaluate
    expect(projection_result.valid?).to be(true)

    definition = NextGraph::Interop::Definition.from_yaml(<<~YAML)
      schema_version: "1"
      name: glossarist-skos
      source_vocabulary: glossarist
      target_vocabulary: skos
      kind_mappings:
        - source: concept
          source_vocabulary: glossarist
          target: skos:Concept
          label_predicate: skos:prefLabel
      address:
        base: "https://example.org/vocab"
        template: "{base}/{kind}/{stem}"
    YAML
    evaluated = NextGraph::Interop.map(projection_result, definition: definition)
    expect(evaluated.valid?).to be(true)
    resource = resource_for(evaluated, "https://example.org/vocab/glossarist:concept@3/concept-sounding")
    expect(resource).not_to be_nil
    expect(resource.types).to eq(["http://www.w3.org/2004/02/skos/core#Concept"])
    label = triples_for(resource, "http://www.w3.org/2004/02/skos/core#prefLabel").first
    expect(label.object.value).to eq("Sounding")
  end

  it "is pure and deterministic (same inputs → identical OutputModel)" do
    first = NextGraph::Interop.map(projection, definition: mapping)
    second = NextGraph::Interop.map(projection, definition: mapping)
    expect(first.output_model.checksum).to eq(second.output_model.checksum)
    expect(first.output_model.report).to eq(second.output_model.report)
    expect(first.lineage).to eq(second.lineage)
    expect(first.lineage["mapping"]["sha256"]).to match(/\A[0-9a-f]{64}\z/)
  end

  it "translates aliases to IRIs when alias_mode is iri" do
    definition = NextGraph::Interop::Definition.from_yaml(<<~YAML)
      schema_version: "1"
      name: alias-iri
      kind_mappings:
        - source: concept
          target: skos:Concept
          alias_predicate: skos:exactMatch
      address:
        base: "https://example.org/vocab"
        template: "{base}/{kind}/{stem}"
        alias_mode: iri
        alias_template: "https://example.org/alias/{alias}"
      stems:
        - {kind: concept, strip: "urn:collection:s4#concept:"}
    YAML
    nodes = [
      node(id: "c1", kind: "concept", title: "Sounding",
           canonical: "urn:collection:s4#concept:sounding",
           aliases: ["legacy-sounding"]),
    ]
    graph = collection::Graph.new(nodes: nodes, relations: [], metadata: {})
    projection_definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
      schema_version: "1"
      name: aliases
      select: {kind: concept}
    YAML
    projection_result = NextGraph::Projection::Evaluator.new(
      definition: projection_definition, graph: graph
    ).evaluate
    evaluated = NextGraph::Interop.evaluate(
      projection: projection_result, definition: definition
    )
    expect(evaluated.valid?).to be(true)
    resource = resource_for(evaluated, "https://example.org/vocab/concept/sounding")
    triple = triples_for(
      resource, "http://www.w3.org/2004/02/skos/core#exactMatch"
    ).first
    expect(triple.object.iri).to eq("https://example.org/alias/legacy-sounding")
  end

  describe "diagnostics" do
    def evaluate_definition(yaml, entries: projection.output_model.entries)
      definition = NextGraph::Interop::Definition.from_yaml(yaml)
      NextGraph::Interop.evaluate(definition: definition, entries: entries)
    end

    def codes(result)
      result.diagnostics.map(&:code)
    end

    it "reports unknown node kinds" do
      nodes = [
        node(id: "widget-1", kind: "widget", title: "Widget",
             canonical: "urn:collection:s4#widget:1"),
      ]
      graph = collection::Graph.new(nodes: nodes, relations: [], metadata: {})
      definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: widgets
        select: {kind: widget}
      YAML
      projection_result = NextGraph::Projection::Evaluator.new(
        definition: definition, graph: graph
      ).evaluate
      evaluated = NextGraph::Interop.map(projection_result, definition: mapping)
      expect(evaluated.valid?).to be(false)
      expect(codes(evaluated)).to include("mxg:interop/unknown-kind")
    end

    it "reports unknown units on quantity conversion" do
      nodes = [
        node(id: "q1", kind: "quantity", title: "Depth",
             canonical: "urn:collection:s4#quantity:q1",
             metadata: { "value" => 3, "unit" => "furlong" }),
      ]
      graph = collection::Graph.new(nodes: nodes, relations: [], metadata: {})
      definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: quantities
        select: {kind: quantity}
      YAML
      projection_result = NextGraph::Projection::Evaluator.new(
        definition: definition, graph: graph
      ).evaluate
      evaluated = NextGraph::Interop.map(projection_result, definition: mapping)
      expect(codes(evaluated)).to include("mxg:interop/unknown-unit")
      resource = resource_for(evaluated, "https://example.org/s4/vocab/quantity/q1")
      expect(triples_for(resource, "http://qudt.org/schema/qudt/value")).to eq([])
    end

    it "reports undefined vocabulary prefixes and invalid templates" do
      evaluated = evaluate_definition(<<~YAML)
        schema_version: "1"
        name: bad-refs
        kind_mappings:
          - source: concept
            target: bogus:Thing
            properties:
              - {source: definition, predicate: skos:definition}
        address:
          template: "{bogus}/{stem}"
      YAML
      expect(codes(evaluated)).to include(
        "mxg:interop/unknown-prefix",
        "mxg:interop/invalid-template",
      )
    end

    it "reports conflicting unit conversions" do
      evaluated = evaluate_definition(<<~YAML)
        schema_version: "1"
        name: bad-units
        kind_mappings:
          - {source: quantity, target: qudt:Quantity}
        units:
          - {source: km, target: qudt-unit:KiloM, factor: 1000}
          - {source: km, target: qudt-unit:Metre, factor: 1}
      YAML
      expect(codes(evaluated)).to include("mxg:interop/conflicting-unit")
    end

    it "reports invalid identifier templates" do
      evaluated = evaluate_definition(<<~YAML)
        schema_version: "1"
        name: bad-ids
        kind_mappings:
          - {source: concept, target: skos:Concept}
        identifiers:
          - {kind: concept, scheme: doi, template: "urn:bad:{stem}"}
      YAML
      expect(codes(evaluated)).to include(
        "mxg:interop/invalid-identifier-template"
      )
    end

    it "reports invalid minted addresses" do
      evaluated = evaluate_definition(<<~YAML)
        schema_version: "1"
        name: bad-address
        kind_mappings:
          - {source: concept, target: skos:Concept}
        address:
          scheme: urn
          template: "https://example.org/vocab/{kind}/{stem}"
      YAML
      expect(codes(evaluated)).to include("mxg:interop/invalid-address")
    end

    it "reports missing required properties" do
      nodes = [
        node(id: "r1", kind: "requirement", title: "Missing statement",
             canonical: "urn:collection:s4#requirement:r1"),
      ]
      graph = collection::Graph.new(nodes: nodes, relations: [], metadata: {})
      definition = NextGraph::Interop::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: required-property
        kind_mappings:
          - source: requirement
            target: specif:Requirement
            properties:
              - {source: statement, predicate: dcterms:description, required: true}
        address:
          base: "https://example.org/vocab"
          template: "{base}/{kind}/{stem}"
      YAML
      projection_definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: requirements
        select: {kind: requirement}
      YAML
      projection_result = NextGraph::Projection::Evaluator.new(
        definition: projection_definition, graph: graph
      ).evaluate
      evaluated = NextGraph::Interop.map(projection_result, definition: definition)
      expect(codes(evaluated)).to include("mxg:interop/missing-property")
    end

    it "warns on unmapped locales and still produces output" do
      nodes = [
        node(id: "c-de", kind: "concept", title: "Grund",
             canonical: "urn:collection:s4#concept:sounding", locale: "de"),
      ]
      graph = collection::Graph.new(nodes: nodes, relations: [], metadata: {})
      definition = NextGraph::Interop::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: locale-warning
        kind_mappings:
          - {source: concept, target: skos:Concept, label_predicate: skos:prefLabel}
        address:
          base: "https://example.org/vocab"
          template: "{base}/{kind}/{stem}"
        locale:
          default: en
          tags:
            - {source: en, target: en}
            - {source: fr, target: fr}
        stems:
          - {kind: concept, strip: "urn:collection:s4#concept:"}
      YAML
      projection_definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: concepts
        select: {kind: concept}
      YAML
      projection_result = NextGraph::Projection::Evaluator.new(
        definition: projection_definition, graph: graph
      ).evaluate
      evaluated = NextGraph::Interop.map(projection_result, definition: definition)
      expect(evaluated.valid?).to be(true)
      expect(evaluated.passed?(strict: true)).to be(false)
      expect(codes(evaluated)).to include("mxg:interop/unmapped-locale")
      resource = resource_for(evaluated, "https://example.org/vocab/concept/sounding")
      expect(resource.triples.first.object.language).to eq("en")
    end
  end

  describe "projection integration and artifact kinds" do
    it "registers the interop output model, artifact kinds and transform" do
      kind = NextGraph::ArtifactKinds.lookup("interop-jsonld")
      expect(kind).not_to be_nil
      expect(kind.output_model).to eq("InteropModel")
      expect(kind.serializer_name).to eq("NextGraph::Interop::JsonLdSerializer")
      expect(NextGraph::OutputModels.lookup("InteropModel").serializers)
        .to include(
          "NextGraph::Interop::JsonLdSerializer",
          "NextGraph::Interop::TurtleSerializer",
          "NextGraph::Interop::NTriplesSerializer",
        )
      %w[JsonLdSerializer TurtleSerializer NTriplesSerializer].each do |name|
        serializer_name = "NextGraph::Interop::#{name}"
        expect(NextGraph::OutputModels::SerializerRegistry.lookup(serializer_name))
          .not_to be_nil
        NextGraph::OutputModels::SerializerRegistry.reset!
        expect(NextGraph::OutputModels::SerializerRegistry.lookup(serializer_name))
          .not_to be_nil
      end
      expect(NextGraph::Projection::Transforms.lookup("interop-map"))
        .to eq(NextGraph::Interop::Transform)
    end

    it "emits the same bytes through the registered artifact kind" do
      expected = File.read(
        File.join(__dir__, "fixtures", "interop", "s4_interop.jsonld")
      )
      emitted = NextGraph::ArtifactKinds.lookup("interop-jsonld")
                              .emit(result.output_model)
      expect(emitted).to eq(expected)
    end

    it "accepts interop artifact kinds in a projection emit stage" do
      definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: interop-emit
        select: {kind: concept}
        emit:
          - {kind: interop-jsonld, destination: interop, path_template: "{slug}.jsonld"}
      YAML
      projection_result = NextGraph::Projection::Evaluator.new(
        definition: definition, graph: graph
      ).evaluate
      expect(projection_result.valid?).to be(true)
      expect(projection_result.output_model.emissions.first.kind)
        .to eq("interop-jsonld")
    end

    it "reports an invalid interop-map mapping as a projection diagnostic" do
      definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: bad-derived-interop
        select: {kind: concept}
        derive:
          - name: interop-map
            parameters:
              mapping:
                schema_version: "1"
                name: bad
                kind_mappings:
                  - {source: concept, target: bogus:Thing}
      YAML
      projection_result = NextGraph::Projection::Evaluator.new(
        definition: definition, graph: graph
      ).evaluate
      expect(projection_result.valid?).to be(false)
      expect(projection_result.diagnostics.map(&:code))
        .to include("mxg:projection/invalid-transform-parameter")
    end

    it "emits a typed emission through the registered artifact kind" do
      emission = NextGraph::Interop.emit_artifact(
        projection: projection, definition: mapping, kind: "interop-jsonld"
      )
      expect(emission).to be_a(NextGraph::Interop::Emission)
      expect(emission.valid?).to be(true)
      expect(emission.kind).to eq("interop-jsonld")
      expect(emission.format).to eq("json-ld")
      expect(emission.bytes).to eq(
        File.read(File.join(__dir__, "fixtures", "interop", "s4_interop.jsonld"))
      )
      expect(emission.checksum).to eq(NextGraph::GraphCanonical.digest(emission.bytes))
      expect(emission.report["bytes"]).to eq(emission.bytes.bytesize)
      expect(emission.report["lineage"]["mapping"]["sha256"])
        .to match(/\A[0-9a-f]{64}\z/)
    end

    it "emits all interop formats and re-registers artifact kinds if reset" do
      NextGraph::ArtifactKinds.reset!
      emitter = NextGraph::Interop.emitter(
        projection: projection.output_model, definition: mapping
      )
      emissions = emitter.emit_all
      expect(emissions.map(&:kind))
        .to eq(%w[interop-jsonld interop-turtle interop-ntriples])
      expect(emissions.map(&:format)).to eq(%w[json-ld turtle ntriples])
      expect(emissions.find { |item| item.kind == "interop-turtle" }.bytes)
        .to eq(File.read(File.join(__dir__, "fixtures", "interop", "s4_interop.ttl")))
      expect(emissions.find { |item| item.kind == "interop-ntriples" }.bytes)
        .to eq(File.read(File.join(__dir__, "fixtures", "interop", "s4_interop.nt")))
    end

    it "accepts format aliases and rejects unknown interop artifact kinds" do
      emission = NextGraph::Interop.emit_artifact(
        projection: projection, definition: mapping, kind: "turtle"
      )
      expect(emission.kind).to eq("interop-turtle")
      expect { NextGraph::Interop.emit_artifact(
        projection: projection, definition: mapping, kind: "pdf"
      ) }.to raise_error(ArgumentError, /unknown interop artifact kind/)
    end

    it "is callable as the interop-map derive transform of a projection definition" do
      definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: derived-interop
        select: {kind: concept}
        derive:
          - name: interop-map
            parameters:
              mapping:
                schema_version: "1"
                name: mini
                kind_mappings:
                  - source: concept
                    target: skos:Concept
                    label_predicate: skos:prefLabel
                address:
                  base: "https://example.org/v"
                  template: "{base}/{kind}/{stem}"
                stems:
                  - {kind: concept, strip: "urn:collection:s4#concept:"}
      YAML
      projection_result = NextGraph::Projection::Evaluator.new(
        definition: definition, graph: graph
      ).evaluate
      expect(projection_result.valid?).to be(true)
      entries = projection_result.output_model.entries
      expect(entries.map(&:id))
        .to contain_exactly("concept-sounding-en", "concept-sounding-fr")
      entries.each do |entry|
        derived = entry.derived["interop"]
        expect(derived["iri"]).to eq("https://example.org/v/concept/sounding")
        expect(derived["types"])
          .to eq(["http://www.w3.org/2004/02/skos/core#Concept"])
        expect(derived["triples"].map { |triple| triple["predicate"] })
          .to include("http://www.w3.org/2004/02/skos/core#prefLabel")
      end
    end
  end
end
