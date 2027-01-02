# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"

RSpec.describe NextGraph::Projection::RevisionPin do
  def node(address:, edition: "4.10.0", content_hash: "hash-a")
    NextGraph::NodeContract.new(
      id: address,
      kind: "clause",
      family: "document",
      address: address,
      variants: { "edition" => edition },
      title: "Clause",
      content_hash: content_hash,
    )
  end

  def pin(address: "anchor:clause-1", edition: "4.10.0",
          content_hash: "hash-a")
    described_class.from_hash(
      "address" => address,
      "edition" => edition,
      "content_hash" => content_hash,
    )
  end

  it "round-trips through its lutaml-model mapping" do
    original = described_class.from_hash(
      "address" => "anchor:clause-1",
      "edition" => "4.10.0",
      "revision" => "r2",
      "as_of" => "2026-12-30",
      "content_hash" => "hash-a",
    )
    restored = described_class.from_hash(original.to_hash)
    expect(restored).to eq(original)
    expect(restored.edition).to eq("4.10.0")
    expect(restored.as_of).to eq("2026-12-30")
  end

  it "resolves a pin to the node of the named edition" do
    resolver = NextGraph::Projection::RevisionPinResolver.new(
      nodes: [node(address: "anchor:clause-1")],
    )
    result = resolver.resolve(pin)
    expect(result).to be_resolved
    expect(result.node.address).to eq("anchor:clause-1")
    expect(result.diagnostic).to be_nil
  end

  it "reports an edition mismatch as an error diagnostic" do
    resolver = NextGraph::Projection::RevisionPinResolver.new(
      nodes: [node(address: "anchor:clause-1", edition: "4.9.0")],
    )
    result = resolver.resolve(pin)
    expect(result.status).to eq(:"edition-mismatch")
    expect(result.diagnostic).to be_error
    expect(result.diagnostic.code).to eq("mxg:revision/pin-edition-mismatch")
  end

  it "reports a changed node as a stale warning" do
    resolver = NextGraph::Projection::RevisionPinResolver.new(
      nodes: [node(address: "anchor:clause-1", content_hash: "hash-b")],
    )
    result = resolver.resolve(pin)
    expect(result.status).to eq(:stale)
    expect(result.diagnostic).to be_warning
    expect(result.diagnostic.code).to eq("mxg:revision/pin-stale")
  end

  it "reports an unknown address as unresolved" do
    resolver = NextGraph::Projection::RevisionPinResolver.new(nodes: [])
    result = resolver.resolve(pin)
    expect(result.status).to eq(:unresolved)
    expect(result.diagnostic).to be_error
    expect(result.diagnostic.code).to eq("mxg:revision/pin-unresolved")
  end

  it "resolves a pin against an evaluated projection node" do
    collection = Metanorma::Document::Collection
    raw = collection::InformationNode.new(
      id: "clause-1",
      kind: "clause",
      title: "Clause",
      identity: collection::Identity.new(
        canonical: "urn:collection:doc#clause-1",
        content_hash: "hash-a",
      ),
      variant: collection::Variant.new(
        edition: "4.10.0", locale: "en", language: "en", script: "Latn",
        stage: "in-force",
      ),
      metadata: {},
    )
    node = NextGraph::Projection::Node.new(raw, graph: nil)
    resolver = NextGraph::Projection::RevisionPinResolver.new(nodes: [node])
    result = resolver.resolve(
      pin(address: "urn:collection:doc#clause-1", content_hash: "hash-a"),
    )
    expect(result).to be_resolved
    expect(result.node).to equal(node)
  end
end

RSpec.describe NextGraph::Projection::RevisionPinResolver do
  def formula_hash(**overrides)
    base = {
      "id" => "velocity",
      "address" => "anchor:formula-velocity",
      "source_node" => "anchor:clause-a-101",
      "target" => "v",
      "presentation" => { "notation" => "asciimath", "text" => "v = d / t" },
      "semantic" => {
        "kind" => "binary", "operator" => "/",
        "left" => { "kind" => "variable", "name" => "d" },
        "right" => { "kind" => "variable", "name" => "t" },
      },
      "type" => "quantity",
      "dimension" => "d:velocity",
      "unit" => "m/s",
      "symbols" => [
        { "symbol" => "d", "kind" => "domain", "type" => "quantity",
          "dimension" => "d:length", "unit" => "m",
          "concept" => "glossarist:length" },
      ],
      "contract" => {
        "schema_version" => "1",
        "tiers" => [
          { "tier" => "domain", "vocabulary" => "glossarist:iso-80000",
            "version" => "2026", "symbols" => [] },
        ],
      },
    }
    base.merge(overrides)
  end

  def formula(**overrides)
    NextGraph::Projection::Formula::FormulaNode.from_hash(formula_hash(**overrides))
  end

  def tier_hash(**overrides)
    base = {
      "tier" => "domain",
      "vocabulary" => "glossarist:iso-80000",
      "version" => "2026",
      "source" => "ISO 80000-2",
      "symbols" => [
        { "symbol" => "v", "kind" => "domain",
          "concept" => "glossarist:velocity", "type" => "quantity",
          "dimension" => "d:velocity", "unit" => "m/s" },
      ],
    }
    base.merge(overrides)
  end

  def tier(**overrides)
    NextGraph::Projection::Formula::VocabularyTier.from_hash(tier_hash(**overrides))
  end

  describe "formula pins" do
    let(:formula_node) { formula }

    it "builds and round-trips a typed formula pin identity" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_node, edition: "4.10.0",
      )
      expect(pin).to be_formula
      expect(pin.kind).to eq("formula")
      expect(pin.address).to eq("anchor:formula-velocity")
      expect(pin.formula.address).to eq("anchor:formula-velocity")
      expect(pin.formula.source_node).to eq("anchor:clause-a-101")
      expect(pin.formula.target).to eq("v")
      expect(pin.formula.vocabulary).to eq("glossarist:iso-80000")
      expect(pin.formula.vocabulary_version).to eq("2026")
      expect(pin.content_hash).not_to be_empty

      restored = NextGraph::Projection::RevisionPin.from_hash(pin.to_hash)
      expect(restored).to eq(pin)
      expect(restored.formula.to_hash).to eq(pin.formula.to_hash)
      expect(NextGraph::Projection::RevisionPin.from_json(pin.to_json))
        .to eq(pin)
    end

    it "carries optional formula pin fields and target/vocabulary overrides" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_node, edition: "4.10.0", revision: "r2",
        as_of: "2026-12-30", date_type: "published", amendment: "Amdt 1",
        relation: "amends", target: "u", source_node: "anchor:clause-b-202",
        vocabulary: "glossarist:iso-80000-1", version: "2027",
      )
      expect(pin.revision).to eq("r2")
      expect(pin.as_of).to eq("2026-12-30")
      expect(pin.date_type).to eq("published")
      expect(pin.amendment).to eq("Amdt 1")
      expect(pin.relation).to eq("amends")
      expect(pin.formula.target).to eq("u")
      expect(pin.formula.source_node).to eq("anchor:clause-b-202")
      expect(pin.formula.vocabulary).to eq("glossarist:iso-80000-1")
      expect(pin.formula.vocabulary_version).to eq("2027")
    end

    it "rejects non-formula subjects when building a formula pin" do
      expect { NextGraph::Projection::RevisionPin.for_formula("v = d / t") }
        .to raise_error(ArgumentError, /FormulaNode/)
    end

    it "resolves a formula pin against the real FormulaNode" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_node, edition: "4.10.0",
      )
      resolver = described_class.new(formulas: [formula_node])
      result = resolver.resolve(pin)
      expect(result).to be_resolved
      expect(result.node).to equal(formula_node)
      expect(result.diagnostic).to be_nil
    end

    it "resolves a formula pin against a node carrying the formula payload" do
      info = collection_information_node(
        id: "formula-velocity-en", kind: "formula",
        canonical: "urn:collection:s4#formula:velocity",
        metadata: { "formula" => formula_hash },
      )
      projection_node = NextGraph::Projection::Node.new(info, graph: nil)
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_node, edition: "4.10.0",
      )
      result = described_class.new(nodes: [projection_node]).resolve(pin)
      expect(result).to be_resolved
      expect(result.node).to equal(projection_node)
    end

    it "reports a changed formula content hash as a stale warning" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_node, edition: "4.10.0",
      )
      stale = NextGraph::Projection::RevisionPin.from_hash(
        pin.to_hash.merge("content_hash" => "old-hash"),
      )
      result = described_class.new(formulas: [formula_node]).resolve(stale)
      expect(result.status).to eq(:stale)
      expect(result.diagnostic).to be_warning
      expect(result.diagnostic.code).to eq("mxg:revision/pin-stale")
      expect(result.diagnostic.params["kind"]).to eq("formula")
    end

    it "reports a changed formula identity as an identity-mismatch error" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_node, edition: "4.10.0",
      )
      changed = formula("target" => "u")
      result = described_class.new(formulas: [changed]).resolve(pin)
      expect(result).to be_identity_mismatch
      expect(result.diagnostic).to be_error
      expect(result.diagnostic.code).to eq("mxg:revision/pin-identity-mismatch")
      expect(result.diagnostic.params["kind"]).to eq("formula")
      expect(result.diagnostic.params["field"].to_s).to eq("target")
      expect(result.diagnostic.params["expected"]).to eq("v")
      expect(result.diagnostic.params["actual"]).to eq("u")
    end

    it "reports an edition mismatch for a formula wrapper node of another edition" do
      info = collection_information_node(
        id: "formula-velocity-en", kind: "formula",
        canonical: "urn:collection:s4#formula:velocity",
        edition: "4.9.0",
        metadata: { "formula" => formula_hash },
      )
      projection_node = NextGraph::Projection::Node.new(info, graph: nil)
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_node, edition: "4.10.0",
      )
      result = described_class.new(nodes: [projection_node]).resolve(pin)
      expect(result.status).to eq(:"edition-mismatch")
      expect(result.diagnostic).to be_error
      expect(result.diagnostic.code).to eq("mxg:revision/pin-edition-mismatch")
      expect(result.diagnostic.params["kind"]).to eq("formula")
      expect(result.diagnostic.params["field"]).to eq("edition")
    end

    it "reports a vocabulary version mismatch against the formula contract" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_node, edition: "4.10.0", version: "2027",
      )
      result = described_class.new(formulas: [formula_node]).resolve(pin)
      expect(result.status).to eq(:"edition-mismatch")
      expect(result.diagnostic.code).to eq("mxg:revision/pin-edition-mismatch")
      expect(result.diagnostic.params["field"]).to eq("vocabulary_version")
    end

    it "reports an unknown formula address as unresolved" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_node, edition: "4.10.0",
      )
      result = described_class.new(formulas: []).resolve(pin)
      expect(result.status).to eq(:unresolved)
      expect(result.diagnostic.code).to eq("mxg:revision/pin-unresolved")
    end
  end

  describe "vocabulary pins" do
    let(:vocabulary_tier) { tier }

    it "builds and round-trips a typed vocabulary pin identity" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v", edition: "4.10.0",
      )
      expect(pin).to be_vocabulary
      expect(pin.kind).to eq("vocabulary")
      expect(pin.address).to eq("vocabulary:glossarist:iso-80000@2026")
      expect(pin.vocabulary.vocabulary).to eq("glossarist:iso-80000")
      expect(pin.vocabulary.version).to eq("2026")
      expect(pin.vocabulary.symbol).to eq("v")
      expect(pin.vocabulary.concept).to eq("glossarist:velocity")
      expect(pin.vocabulary.source).to eq("ISO 80000-2")
      expect(pin.content_hash).not_to be_empty

      restored = NextGraph::Projection::RevisionPin.from_hash(pin.to_hash)
      expect(restored).to eq(pin)
      expect(restored.vocabulary.to_hash).to eq(pin.vocabulary.to_hash)
    end

    it "derives the content hash from the tier when no symbol is named" do
      named = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v",
      )
      whole = NextGraph::Projection::RevisionPin.for_vocabulary(vocabulary_tier)
      expect(whole.vocabulary.symbol).to be_nil
      expect(whole.content_hash).not_to eq(named.content_hash)
      expect(whole.address).to eq("vocabulary:glossarist:iso-80000@2026")
    end

    it "rejects non-tier subjects when building a vocabulary pin" do
      expect { NextGraph::Projection::RevisionPin.for_vocabulary({}) }
        .to raise_error(ArgumentError, /VocabularyTier/)
    end

    it "resolves a vocabulary pin with its symbol against the real tier" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v", edition: "4.10.0",
      )
      result = described_class.new(vocabularies: [vocabulary_tier]).resolve(pin)
      expect(result).to be_resolved
      expect(result.node).to equal(vocabulary_tier)
    end

    it "resolves a vocabulary pin against a node carrying the vocabulary payload" do
      info = collection_information_node(
        id: "vocab-iso-80000-en", kind: "concept",
        canonical: "urn:collection:s4#vocab:iso-80000",
        metadata: { "vocabulary" => tier_hash },
      )
      projection_node = NextGraph::Projection::Node.new(info, graph: nil)
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v", edition: "4.10.0",
      )
      result = described_class.new(nodes: [projection_node]).resolve(pin)
      expect(result).to be_resolved
      expect(result.node).to equal(projection_node)
    end

    it "reports a changed vocabulary declaration content hash as stale" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v", edition: "4.10.0",
      )
      stale = NextGraph::Projection::RevisionPin.from_hash(
        pin.to_hash.merge("content_hash" => "old-hash"),
      )
      result = described_class.new(vocabularies: [vocabulary_tier]).resolve(stale)
      expect(result.status).to eq(:stale)
      expect(result.diagnostic).to be_warning
      expect(result.diagnostic.code).to eq("mxg:revision/pin-stale")
      expect(result.diagnostic.params["kind"]).to eq("vocabulary")
    end

    it "reports an unknown symbol as an identity mismatch" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "x",
      )
      result = described_class.new(vocabularies: [vocabulary_tier]).resolve(pin)
      expect(result).to be_identity_mismatch
      expect(result.diagnostic.code).to eq("mxg:revision/pin-identity-mismatch")
      expect(result.diagnostic.params["kind"]).to eq("vocabulary")
      expect(result.diagnostic.params["field"]).to eq("symbol")
      expect(result.diagnostic.params["expected"]).to eq("x")
    end

    it "reports a changed concept as an identity mismatch" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v",
      )
      changed = tier("symbols" => [
        { "symbol" => "v", "kind" => "domain",
          "concept" => "glossarist:speed", "type" => "quantity" },
      ])
      result = described_class.new(vocabularies: [changed]).resolve(pin)
      expect(result).to be_identity_mismatch
      expect(result.diagnostic.params["field"]).to eq("concept")
      expect(result.diagnostic.params["expected"]).to eq("glossarist:velocity")
      expect(result.diagnostic.params["actual"]).to eq("glossarist:speed")
    end

    it "reports a changed vocabulary source as an identity mismatch" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v",
      )
      changed = tier("source" => "ISO 80000-1")
      result = described_class.new(vocabularies: [changed]).resolve(pin)
      expect(result).to be_identity_mismatch
      expect(result.diagnostic.params["field"]).to eq("source")
    end

    it "reports a changed vocabulary version as an edition mismatch" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v",
      )
      changed = tier("version" => "2027")
      result = described_class.new(vocabularies: [changed]).resolve(pin)
      expect(result.status).to eq(:"edition-mismatch")
      expect(result.diagnostic.code).to eq("mxg:revision/pin-edition-mismatch")
      expect(result.diagnostic.params["field"]).to eq("version")
    end

    it "reports a different vocabulary name as an identity mismatch when the address resolves" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v",
        address: "urn:collection:s4#vocab:iso-80000",
      )
      changed_tier = tier("vocabulary" => "glossarist:iso-80000-1")
      info = collection_information_node(
        id: "vocab-iso-80000-en", kind: "concept",
        canonical: "urn:collection:s4#vocab:iso-80000",
        metadata: { "vocabulary" => changed_tier.to_hash },
      )
      projection_node = NextGraph::Projection::Node.new(info, graph: nil)
      result = described_class.new(nodes: [projection_node]).resolve(pin)
      expect(result).to be_identity_mismatch
      expect(result.diagnostic.params["field"]).to eq("vocabulary")
      expect(result.diagnostic.params["expected"]).to eq("glossarist:iso-80000")
      expect(result.diagnostic.params["actual"]).to eq("glossarist:iso-80000-1")
    end

    it "reports an unknown vocabulary name as unresolved when no address resolves" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v",
      )
      changed = tier("vocabulary" => "glossarist:iso-80000-1")
      result = described_class.new(vocabularies: [changed]).resolve(pin)
      expect(result.status).to eq(:unresolved)
      expect(result.diagnostic.code).to eq("mxg:revision/pin-unresolved")
    end

    it "reports an unknown vocabulary as unresolved" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_tier, symbol: "v",
      )
      result = described_class.new(vocabularies: []).resolve(pin)
      expect(result.status).to eq(:unresolved)
      expect(result.diagnostic.code).to eq("mxg:revision/pin-unresolved")
    end
  end

  describe "revix revision records" do
    it "maps a pin to and from a revix revision record" do
      pin = NextGraph::Projection::RevisionPin.from_hash(
        "address" => "anchor:clause-1", "edition" => "4.10.0",
        "revision" => "r2", "as_of" => "2026-12-30",
        "date_type" => "published", "amendment" => "Amdt 1",
        "relation" => "amends", "content_hash" => "hash-a",
      )
      revision = pin.revix_revision
      expect(revision.edition).to eq("4.10.0")
      expect(revision.revision).to eq("r2")
      expect(revision.date_type).to eq("published")
      expect(revision.as_of).to eq("2026-12-30")
      expect(revision.amendment).to eq("Amdt 1")
      expect(revision.relation).to eq("amends")
      expect(revision.dates.map(&:to_hash))
        .to eq([{ "type" => "published", "value" => "2026-12-30" }])
      expect(revision.amendments.map(&:to_hash))
        .to eq([{ "description" => "Amdt 1" }])

      restored = NextGraph::Projection::RevisionPin.from_revix(
        revision, address: "anchor:clause-1", content_hash: "hash-a",
      )
      expect(restored.to_hash).to eq(pin.to_hash)
    end

    it "round-trips a revision record through its lutaml-model mapping" do
      revision = NextGraph::Projection::RevixRevision.from_hash(
        "edition" => "4.10.0", "revision" => "r3",
        "date" => [
          { "type" => "published", "value" => "2027-01-01" },
          { "type" => "effective", "value" => "2027-02-01" },
        ],
        "amend" => [
          { "description" => "Amdt 1", "change" => "replace",
            "classification" => [{ "tag" => "editorial", "value" => "true" }] },
        ],
        "relation" => "amends",
      )
      restored = NextGraph::Projection::RevixRevision.from_hash(revision.to_hash)
      expect(restored.to_hash).to eq(revision.to_hash)
      expect(restored.date_type).to eq("published")
      expect(restored.as_of).to eq("2027-01-01")
      expect(restored.amendment).to eq("Amdt 1")
      expect(restored.amendments.first.classifications.first.tag).to eq("editorial")
    end

    it "updates a pin with a revix revision record preserving its typed identity" do
      formula_node = formula
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_node, edition: "4.10.0",
      )
      next_revision = NextGraph::Projection::RevixRevision.from_hash(
        "edition" => "5.0.0", "revision" => "r3",
        "date" => [{ "type" => "published", "value" => "2027-01-01" }],
        "amend" => [{ "description" => "Amdt 1" }],
        "relation" => "amends",
      )
      updated = pin.with_revix(next_revision)
      expect(updated.edition).to eq("5.0.0")
      expect(updated.revision).to eq("r3")
      expect(updated.as_of).to eq("2027-01-01")
      expect(updated.amendment).to eq("Amdt 1")
      expect(updated.relation).to eq("amends")
      expect(updated.formula.to_hash).to eq(pin.formula.to_hash)
      expect(updated.content_hash).to eq(pin.content_hash)
      expect(updated.kind).to eq("formula")

      expect { pin.with_revix("r3") }
        .to raise_error(ArgumentError, /RevixRevision/)
      expect { NextGraph::Projection::RevisionPin.from_revix(pin) }
        .to raise_error(ArgumentError, /RevixRevision/)
      expect { NextGraph::Projection::RevixRevision.from_pin(pin.to_hash) }
        .to raise_error(ArgumentError, /RevisionPin/)
    end
  end

  describe "pinned references" do
    it "binds a pin to an anchor and resolves through the shared resolver" do
      reference = NextGraph::Projection::PinnedReference.from_hash(
        "anchor" => "anchor:clause-1",
        "pin" => { "edition" => "4.10.0", "content_hash" => "hash-a" },
      )
      expect(reference.to_pin.address).to eq("anchor:clause-1")
      expect(reference.to_pin.edition).to eq("4.10.0")

      real_node = NextGraph::NodeContract.new(
        id: "clause-1", kind: "clause", family: "document",
        address: "anchor:clause-1", variants: { "edition" => "4.10.0" },
        title: "Clause", content_hash: "hash-a",
      )
      result = reference.resolve(nodes: [real_node])
      expect(result).to be_resolved
      expect(result.node).to equal(real_node)

      expect(reference.to_report).to include(
        "anchor" => "anchor:clause-1",
      )
      expect(NextGraph::Projection::PinnedReference.from_hash(
        reference.to_hash,
      ).to_report).to eq(reference.to_report)
    end

    it "keeps the pin's own address when it differs from the anchor" do
      reference = NextGraph::Projection::PinnedReference.new(
        anchor: "anchor:clause-1",
        pin: NextGraph::Projection::RevisionPin.new(
          address: "urn:collection:doc#clause-1", edition: "4.10.0",
        ),
      )
      expect(reference.to_pin.address).to eq("urn:collection:doc#clause-1")
    end
  end

  describe "evaluator pin resolution" do
    let(:formula_model) { formula }
    let(:vocabulary_model) { tier }

    def collection_graph
      nodes = [
        collection_information_node(
          id: "formula-velocity-en", kind: "formula",
          canonical: "urn:collection:s4#formula:velocity",
          metadata: { "formula" => formula_hash, "anchor" => "formula-velocity" },
        ),
        collection_information_node(
          id: "vocab-iso-80000-en", kind: "concept",
          canonical: "urn:collection:s4#vocab:iso-80000",
          metadata: { "vocabulary" => tier_hash, "anchor" => "vocab-iso-80000" },
        ),
      ]
      Metanorma::Document::Collection::Graph.new(
        nodes: nodes, relations: [],
        metadata: { "collection" => "s4" },
      )
    end

    def definition
      NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: pinned-statements
        select:
          predicates:
            - {field: kind, operator: in, values: [formula, concept]}
      YAML
    end

    def evaluate(pins)
      NextGraph::Projection::Evaluator.new(
        definition: definition, graph: collection_graph, pins: pins,
      ).evaluate
    end

    it "resolves formula and vocabulary pins, records lineage and entry derived data" do
      formula_pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_model, edition: "4.10.0",
      )
      vocabulary_pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_model, symbol: "v", edition: "4.10.0",
      )
      result = evaluate([formula_pin, vocabulary_pin])

      expect(result).to be_valid
      expect(result.diagnostics).to be_empty
      expect(result.output_model.stages).to include("pin")

      pins = result.lineage["pins"]
      expect(pins.map { |entry| entry["status"] }).to eq(%w[resolved resolved])
      expect(pins.first["node"]).to include(
        "id" => "formula-velocity-en", "kind" => "formula",
      )
      expect(pins.first["pin"]["kind"]).to eq("formula")
      expect(pins.last["node"]).to include(
        "id" => "vocab-iso-80000-en", "kind" => "concept",
      )
      expect(pins.last["pin"]["kind"]).to eq("vocabulary")

      formula_entry = result.output_model.entries
                          .find { |entry| entry.id == "formula-velocity-en" }
      expect(formula_entry.derived["revision_pin"]["status"]).to eq("resolved")
      expect(formula_entry.derived["revision_pin"]["pin"]["formula"]["target"])
        .to eq("v")
    end

    it "accepts hash-declared pins and PinnedReference pins" do
      formula_pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_model, edition: "4.10.0",
      )
      reference = NextGraph::Projection::PinnedReference.new(
        anchor: "urn:collection:s4#formula:velocity", pin: formula_pin,
      )
      result = evaluate([formula_pin.to_hash, reference])
      expect(result).to be_valid
      statuses = result.lineage["pins"].map { |entry| entry["status"] }
      expect(statuses).to eq(%w[resolved resolved])
    end

    it "reports stale typed pins as evaluation warnings and identity mismatches as errors" do
      formula_pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_model, edition: "4.10.0",
      )
      stale = NextGraph::Projection::RevisionPin.from_hash(
        formula_pin.to_hash.merge("content_hash" => "old-hash"),
      )
      stale_result = evaluate([stale])
      expect(stale_result).to be_valid
      stale_diagnostic = stale_result.diagnostics.find do |diagnostic|
        diagnostic.code == "mxg:revision/pin-stale"
      end
      expect(stale_diagnostic).not_to be_nil
      expect(stale_diagnostic.severity).to eq("warning")
      expect(stale_result.lineage["pins"].first["status"]).to eq("stale")

      changed = NextGraph::Projection::RevisionPin.from_hash(
        formula_pin.to_hash.merge(
          "formula" => formula_pin.formula.to_hash.merge("target" => "u"),
        ),
      )
      mismatch_result = evaluate([changed])
      expect(mismatch_result).not_to be_valid
      expect(mismatch_result.diagnostics.map(&:code))
        .to include("mxg:revision/pin-identity-mismatch")
    end

    it "reports an unpinned target as unresolved and rejects invalid pins" do
      missing = NextGraph::Projection::RevisionPin.from_hash(
        "address" => "urn:collection:s4#formula:missing",
        "edition" => "4.10.0",
      )
      unresolved = evaluate([missing])
      expect(unresolved).not_to be_valid
      expect(unresolved.diagnostics.map(&:code))
        .to include("mxg:revision/pin-unresolved")
      expect(unresolved.lineage["pins"].first["status"]).to eq("unresolved")

      invalid = evaluate(["not-a-pin"])
      expect(invalid).not_to be_valid
      expect(invalid.diagnostics.map(&:code))
        .to include("mxg:projection/invalid-pin")
      expect(invalid.lineage["pins"]).to be_nil
    end
  end

  describe "ChangeStream typed pin reports" do
    let(:formula_model) { formula }
    let(:vocabulary_model) { tier }

    def contract_nodes
      [
        NextGraph::NodeContract.new(
          id: "formula-velocity-en", kind: "formula", family: "math",
          address: "urn:collection:s4#formula:velocity",
          title: "Velocity formula", variants: { "edition" => "4.10.0" },
          content_hash: "node-hash",
          attributes: { "formula" => formula_hash,
                        "anchor" => "formula-velocity" },
        ),
        NextGraph::NodeContract.new(
          id: "vocab-iso-80000-en", kind: "concept", family: "concept",
          address: "urn:collection:s4#vocab:iso-80000",
          title: "ISO 80000 vocabulary", variants: { "edition" => "4.10.0" },
          content_hash: "vocab-node-hash",
          attributes: { "vocabulary" => tier_hash,
                        "anchor" => "vocab-iso-80000" },
        ),
      ]
    end

    def stream
      stream = NextGraph::ChangeStream.new(stream_id: "s4")
      stream.append(NextGraph::ChangeStream::Event.new(
        node_id: "formula-velocity-en",
        address: "urn:collection:s4#formula:velocity",
        kind: "formula", change_type: "modified", edition: "4.10.0",
      ))
      stream.append(NextGraph::ChangeStream::Event.new(
        node_id: "vocab-iso-80000-en",
        address: "urn:collection:s4#vocab:iso-80000",
        kind: "concept", change_type: "modified", edition: "4.10.0",
      ))
      stream
    end

    it "reports a current formula pin and its node events" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_model, edition: "4.10.0",
      )
      report = stream.pin_report(pin: pin, nodes: contract_nodes)
      expect(report).to be_current
      expect(report.node.id).to eq("formula-velocity-en")
      expect(report.events.map(&:node_id)).to eq(["formula-velocity-en"])
      expect(report.diagnostics).to be_empty
    end

    it "reports a stale formula pin when the content hash changed" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_model, edition: "4.10.0",
      )
      stale = NextGraph::Projection::RevisionPin.from_hash(
        pin.to_hash.merge("content_hash" => "old-hash"),
      )
      report = stream.pin_report(pin: stale, nodes: contract_nodes)
      expect(report).to be_stale
      diagnostic = report.diagnostics.first
      expect(diagnostic.code).to eq("mxg:change/pin-stale")
      expect(diagnostic).to be_warning
      expect(diagnostic.params["kind"]).to eq("formula")
      expect(report.events.map(&:node_id)).to eq(["formula-velocity-en"])
    end

    it "reports a vocabulary pin current and stale" do
      pin = NextGraph::Projection::RevisionPin.for_vocabulary(
        vocabulary_model, symbol: "v", edition: "4.10.0",
      )
      current = stream.pin_report(pin: pin, nodes: contract_nodes)
      expect(current).to be_current
      expect(current.node.id).to eq("vocab-iso-80000-en")
      expect(current.events.map(&:node_id)).to eq(["vocab-iso-80000-en"])

      stale = NextGraph::Projection::RevisionPin.from_hash(
        pin.to_hash.merge("content_hash" => "old-hash"),
      )
      stale_report = stream.pin_report(pin: stale, nodes: contract_nodes)
      expect(stale_report).to be_stale
      expect(stale_report.diagnostics.map(&:code)).to include("mxg:change/pin-stale")
    end

    it "reports an unresolvable typed pin as unresolved" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_model, edition: "4.10.0",
      )
      report = stream.pin_report(pin: pin, nodes: [])
      expect(report).to be_unresolved
      expect(report.events).to be_empty
      expect(report.diagnostics.map(&:code)).to include("mxg:change/pin-unresolved")
    end
  end

  describe "agent resolve with typed pins" do
    let(:formula_model) { formula }

    it "loads a typed pin document through the agent pin loader" do
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_model, edition: "4.10.0",
      )
      Dir.mktmpdir("mxg-pin") do |dir|
        path = File.join(dir, "pin.json")
        File.write(path, JSON.pretty_generate(pin.to_hash))
        loaded = NextGraph::Agent::Loader.load_pin(path)
        expect(loaded).to eq(pin)
        expect(loaded.formula.target).to eq("v")
        expect(loaded.formula.vocabulary).to eq("glossarist:iso-80000")
      end
    end

    it "resolves a formula pin through a round-tripped graph snapshot" do
      info = collection_information_node(
        id: "formula-velocity-en", kind: "formula",
        canonical: "urn:collection:s4#formula:velocity",
        metadata: { "formula" => formula_hash,
                    "anchor" => "formula-velocity" },
      )
      graph = Metanorma::Document::Collection::Graph.new(
        nodes: [info], relations: [], metadata: { "collection" => "s4" },
      )
      snapshot = NextGraph::Agent::GraphSnapshot.from_graph(graph)
      loaded = NextGraph::Agent::GraphSnapshot.from_json(snapshot.to_json)
      pin = NextGraph::Projection::RevisionPin.for_formula(
        formula_model, edition: "4.10.0",
      )
      request = NextGraph::Agent::Request.new(
        schema_version: "1", operation: "resolve", pin: pin, graph: loaded,
      )
      response = NextGraph::Agent.execute(request)
      expect(response).to be_valid
      expect(response.status).to eq("resolved")
      expect(response.nodes.map(&:id)).to eq(["formula-velocity-en"])
      expect(response.pin).to eq(pin)

      stale = NextGraph::Projection::RevisionPin.from_hash(
        pin.to_hash.merge("content_hash" => "old-hash"),
      )
      stale_request = NextGraph::Agent::Request.new(
        schema_version: "1", operation: "resolve", pin: stale, graph: loaded,
      )
      stale_response = NextGraph::Agent.execute(stale_request)
      expect(stale_response.status).to eq("stale")
      expect(stale_response).to be_valid
      expect(stale_response.diagnostics.map(&:code))
        .to include("mxg:revision/pin-stale")
    end
  end

  def collection_information_node(id:, kind:, canonical:, edition: "4.10.0",
                                  metadata: {})
    Metanorma::Document::Collection::InformationNode.new(
      id: id, kind: kind, title: "Node",
      identity: Metanorma::Document::Collection::Identity.new(
        canonical: canonical, content_hash: "hash-#{id}",
      ),
      variant: Metanorma::Document::Collection::Variant.new(
        edition: edition, locale: "en", language: "en", script: "Latn",
        stage: "in-force",
      ),
      metadata: metadata,
    )
  end
end
