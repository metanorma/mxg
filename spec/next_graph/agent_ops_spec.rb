# frozen_string_literal: true

require "spec_helper"
require "json"

RSpec.describe "agent graph operations (#46)" do
  let(:collection) { Metanorma::Document::Collection }

  def node(id:, kind:, title:, canonical:, edition: "4.10.0", locale: "en",
           amendment: nil, metadata: {}, aliases: [], payload: nil,
           content_hash: nil)
    collection::InformationNode.new(
      id: id, kind: kind, title: title,
      identity: collection::Identity.new(
        canonical: canonical, aliases: aliases,
        content_hash: content_hash || "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: edition, locale: locale, language: locale, script: "Latn",
        stage: "in-force", amendment: amendment,
      ),
      metadata: metadata,
      payload: payload,
    )
  end

  def relation(type, from, to, order: 1, role: nil)
    collection::Relation.new(type: type, from: from, to: to, order: order,
                             role: role)
  end

  let(:payload) do
    collection::PayloadReference.new(
      family: "ceradoc", ref: "document-model:clause-a-101",
      media_type: "application/vnd.metanorma.document+json",
      digest: "sha256:payload",
    )
  end

  let(:nodes) do
    [
      node(id: "s4-en-4.10.0", kind: "publication", title: "IHO S-4",
           canonical: "urn:collection:s4", aliases: ["s4"],
           metadata: { "anchor" => "s4-en" }),
      node(id: "edition-4.9.0-en", kind: "edition", title: "Edition 4.9.0",
           canonical: "urn:collection:s4#edition:4.9.0", edition: "4.9.0"),
      node(id: "edition-4.10.0-en", kind: "edition", title: "Edition 4.10.0",
           canonical: "urn:collection:s4#edition:4.10.0", edition: "4.10.0"),
      node(id: "part-a-en", kind: "part", title: "Part A",
           canonical: "urn:collection:s4#part:a",
           metadata: { "anchor" => "part-a-en" }),
      node(id: "part-a-section-100-en", kind: "section",
           title: "Section 100 - General",
           canonical: "urn:collection:s4#section:100", edition: "4.10.0",
           locale: "en",
           metadata: { "anchor" => "part-a-section-100-en", "number" => "100" }),
      node(id: "part-a-section-100-fr", kind: "section",
           title: "Section 100 - Général",
           canonical: "urn:collection:s4#section:100", edition: "4.10.0",
           locale: "fr",
           metadata: { "anchor" => "part-a-section-100-fr", "number" => "100" }),
      node(id: "part-a-section-100-4-9-0-en", kind: "section",
           title: "Section 100 - General",
           canonical: "urn:collection:s4#section:100", edition: "4.9.0",
           locale: "en",
           metadata: { "anchor" => "part-a-section-100-4-9-0-en", "number" => "100" }),
      node(id: "part-a-section-100-clause-a-101-en", kind: "clause",
           title: "A-101 Purpose",
           canonical: "urn:collection:s4#clause:A-101",
           metadata: { "anchor" => "a-101", "number" => "A-101" },
           payload: payload),
    ]
  end

  let(:relations) do
    [
      relation("contains", "s4-en-4.10.0", "edition-4.9.0-en", order: 1,
                role: "edition"),
      relation("contains", "s4-en-4.10.0", "edition-4.10.0-en", order: 2,
                role: "edition"),
      relation("contains", "edition-4.9.0-en", "part-a-section-100-4-9-0-en",
               order: 1, role: "section"),
      relation("contains", "edition-4.10.0-en", "part-a-en", order: 1,
               role: "part"),
      relation("contains", "part-a-en", "part-a-section-100-en", order: 1,
               role: "section"),
      relation("contains", "part-a-en", "part-a-section-100-fr", order: 2,
               role: "section"),
      relation("contains", "part-a-section-100-en",
               "part-a-section-100-clause-a-101-en", order: 1, role: "clause"),
    ]
  end

  let(:graph) do
    collection::Graph.new(
      nodes: nodes, relations: relations,
      metadata: { "collection" => "s4" },
    )
  end

  let(:snapshot) { NextGraph::Agent::GraphSnapshot.from_graph(graph) }

  def execute(attributes)
    request = NextGraph::Agent::Request.new(
      schema_version: "1", **attributes
    )
    NextGraph::Agent.execute(request)
  end

  def resolve(target, graph_snapshot: snapshot, pin: nil)
    execute(operation: "resolve", target: target, pin: pin,
            graph: graph_snapshot)
  end

  def run_query(attributes)
    query = NextGraph::Projection::Query.from_hash(attributes)
    execute(operation: "query", query: query, graph: snapshot)
  end

  def evaluate(definition, graph_snapshot: snapshot, parameters: {},
               profiles: {})
    execute(operation: "evaluate", definition: definition,
            graph: graph_snapshot, parameters: parameters,
            profiles: profiles)
  end

  def definition(yaml)
    NextGraph::Projection::Definition.from_yaml(yaml)
  end

  describe NextGraph::Agent::GraphSnapshot do
    it "round-trips a Collection graph through its lutaml key_value mapping" do
      restored = described_class.from_json(snapshot.to_json)
      expect(restored.name).to eq("s4")
      expect(restored.nodes.map(&:id)).to eq(nodes.map(&:id))
      expect(restored.relations.size).to eq(relations.size)
      expect(restored.nodes.first.address).to eq("urn:collection:s4")
      expect(restored.nodes.first.aliases).to eq(["s4"])

      rebuilt = restored.to_collection_graph
      nodes.each_with_index do |raw, index|
        original = NextGraph::Projection::Node.new(raw, graph: graph)
        copy = NextGraph::Projection::Node.new(rebuilt.nodes[index], graph: rebuilt)
        expect(copy.contract.to_report).to eq(original.contract.to_report)
      end
    end

    it "snapshots GraphObject model nodes with attributes, variants and aliases" do
      model = NextGraph::GraphModel.new(
        id: "doc-1", kind: "metanorma:document@1",
        attributes: NextGraph::GraphRecord.from(
          "title" => "Doc 1", "canonical" => "urn:doc:1", "anchor" => "doc-1",
          "content_hash" => "hash-doc", "variant" => { "edition" => "2" }
        ),
        aliases: ["doc-alias"],
      )
      snap = described_class.from_nodes([model])
      expect(snap.nodes.first.address).to eq("urn:doc:1")
      expect(snap.nodes.first.variant.edition).to eq("2")
      expect(snap.nodes.first.aliases).to eq(["doc-alias"])

      restored = described_class.from_json(snap.to_json)
      rebuilt = restored.to_collection_graph
      copy = NextGraph::Projection::Node.new(rebuilt.nodes.first, graph: rebuilt)
      original = NextGraph::Projection::Node.new(model)
      expect(copy.contract.to_report).to eq(original.contract.to_report)
    end
  end

  describe "resolve" do
    it "resolves a node by id and returns its node-level context" do
      response = resolve("part-a-section-100-en")
      expect(response.status).to eq("resolved")
      expect(response).to be_valid
      expect(response.nodes.size).to eq(1)
      view = response.nodes.first
      expect(view.id).to eq("part-a-section-100-en")
      expect(view.kind).to eq("section")
      expect(view.family).to eq("document")
      expect(view.address).to eq("urn:collection:s4#section:100")
      expect(view.title).to eq("Section 100 - General")
      expect(view.variant.edition).to eq("4.10.0")
      expect(view.attributes).to include("anchor" => "part-a-section-100-en")
      expect(view.ancestors.map(&:kind))
        .to eq(%w[publication edition part])
      expect(view.ancestors.last.address).to eq("urn:collection:s4#part:a")
    end

    it "resolves by alias and by address, and reports variant ambiguity" do
      by_alias = resolve("s4")
      expect(by_alias.status).to eq("resolved")
      expect(by_alias.nodes.first.id).to eq("s4-en-4.10.0")

      ambiguous = resolve("urn:collection:s4#section:100")
      expect(ambiguous.status).to eq("ambiguous")
      expect(ambiguous).not_to be_valid
      expect(ambiguous.nodes.map(&:id)).to contain_exactly(
        "part-a-section-100-en", "part-a-section-100-fr",
        "part-a-section-100-4-9-0-en"
      )
      expect(ambiguous.diagnostics.map(&:code))
        .to include("mxg:agent/resolve-ambiguous")
    end

    it "carries the payload reference and structural relations" do
      response = resolve("part-a-section-100-clause-a-101-en")
      view = response.nodes.first
      expect(view.payload.ref).to eq("document-model:clause-a-101")
      expect(view.payload.family).to eq("ceradoc")
      expect(view.ancestors.map(&:id)).to eq(
        ["s4-en-4.10.0", "edition-4.10.0-en", "part-a-en",
         "part-a-section-100-en"]
      )
      expect(view.relations).to be_empty
    end

    it "reports an unresolved reference as a typed error diagnostic" do
      response = resolve("urn:collection:s4#missing")
      expect(response.status).to eq("unresolved")
      expect(response).not_to be_valid
      expect(response.diagnostics.map(&:code))
        .to include("mxg:agent/resolve-unresolved")
      expect(response.diagnostics.first.severity).to eq("error")
    end

    it "requires a target when no revision pin is given" do
      response = resolve("")
      expect(response.status).to eq("error")
      expect(response.diagnostics.map(&:code))
        .to include("mxg:agent/invalid-request")
    end

    it "resolves a revision pin through the shared RevisionPinResolver" do
      pin = NextGraph::Projection::RevisionPin.from_hash(
        "address" => "urn:collection:s4#clause:A-101",
        "edition" => "4.10.0",
        "content_hash" => "hash-part-a-section-100-clause-a-101-en",
      )
      response = resolve(nil, pin: pin)
      expect(response.status).to eq("resolved")
      expect(response).to be_valid
      expect(response.nodes.first.id)
        .to eq("part-a-section-100-clause-a-101-en")
      expect(response.pin.address).to eq("urn:collection:s4#clause:A-101")
    end

    it "reports edition mismatches as errors and stale pins as warnings" do
      mismatch = NextGraph::Projection::RevisionPin.from_hash(
        "address" => "urn:collection:s4#clause:A-101",
        "edition" => "4.9.0",
      )
      mismatch_response = resolve(nil, pin: mismatch)
      expect(mismatch_response.status).to eq("edition-mismatch")
      expect(mismatch_response).not_to be_valid
      expect(mismatch_response.diagnostics.map(&:code))
        .to include("mxg:revision/pin-edition-mismatch")
      expect(mismatch_response.nodes.first.id)
        .to eq("part-a-section-100-clause-a-101-en")

      stale = NextGraph::Projection::RevisionPin.from_hash(
        "address" => "urn:collection:s4#clause:A-101",
        "edition" => "4.10.0",
        "content_hash" => "old-hash",
      )
      stale_response = resolve(nil, pin: stale)
      expect(stale_response.status).to eq("stale")
      expect(stale_response).to be_valid
      expect(stale_response.diagnostics.map(&:code))
        .to include("mxg:revision/pin-stale")
      expect(stale_response.diagnostics.first.severity).to eq("warning")
    end

    it "reports an unknown pin address as unresolved" do
      pin = NextGraph::Projection::RevisionPin.from_hash(
        "address" => "urn:collection:s4#nope", "edition" => "4.10.0"
      )
      response = resolve(nil, pin: pin)
      expect(response.status).to eq("unresolved")
      expect(response.diagnostics.map(&:code))
        .to include("mxg:revision/pin-unresolved")
    end
  end

  describe "query" do
    it "selects nodes with a typed query including variant axes and metadata" do
      response = run_query(
        "kind" => "section", "edition" => "4.10.0", "locale" => "en",
        "predicates" => [
          { "field" => "metadata.anchor", "operator" => "eq",
            "value" => "part-a-section-100-en" },
        ]
      )
      expect(response.status).to eq("ok")
      expect(response).to be_valid
      expect(response.nodes.map(&:id)).to eq(["part-a-section-100-en"])
      expect(response.nodes.first.title).to eq("Section 100 - General")
    end

    it "filters by ancestor kind and depth and by ids" do
      by_ancestor = run_query(
        "kind" => "section", "ancestor_kinds" => ["part"]
      )
      expect(by_ancestor.nodes.map(&:id)).to contain_exactly(
        "part-a-section-100-en", "part-a-section-100-fr"
      )

      deep = run_query("kind" => "clause", "depth" => 4)
      expect(deep.nodes.map(&:id))
        .to eq(["part-a-section-100-clause-a-101-en"])
      shallow = run_query("kind" => "clause", "depth" => 3)
      expect(shallow.nodes).to be_empty
      expect(shallow.diagnostics.map(&:code)).to include("mxg:agent/query-empty")

      by_id = run_query("ids" => ["part-a-section-100-fr"])
      expect(by_id.nodes.map(&:id)).to eq(["part-a-section-100-fr"])
    end

    it "supports predicate operators over title and variant fields" do
      response = run_query(
        "kind" => "section",
        "predicates" => [
          { "field" => "title", "operator" => "contains", "value" => "General" },
          { "field" => "variant.edition", "operator" => "eq", "value" => "4.9.0" },
        ]
      )
      expect(response.nodes.map(&:id))
        .to eq(["part-a-section-100-4-9-0-en"])
    end

    it "reports unknown predicate fields and operators as projection diagnostics" do
      unknown_field = run_query(
        "kind" => "section",
        "predicates" => [{ "field" => "bogus.field", "operator" => "eq",
                           "value" => "x" }]
      )
      expect(unknown_field.status).to eq("error")
      expect(unknown_field.diagnostics.map(&:code))
        .to include("mxg:projection/unknown-field")

      bad_operator = run_query(
        "kind" => "section",
        "predicates" => [{ "field" => "title", "operator" => "regex",
                           "value" => ".*" }]
      )
      expect(bad_operator.status).to eq("error")
      expect(bad_operator.diagnostics.map(&:code))
        .to include("mxg:projection/invalid-predicate")
    end

    it "requires a query document" do
      response = execute(operation: "query", graph: snapshot)
      expect(response.status).to eq("error")
      expect(response.diagnostics.map(&:code))
        .to include("mxg:agent/invalid-request")
    end
  end

  describe "diff" do
    def modified_graph(changes)
      modified_nodes = nodes.map do |raw|
        replacement = changes[raw.id.to_s]
        replacement.nil? ? raw : replacement
      end
      collection::Graph.new(nodes: modified_nodes, relations: relations,
                            metadata: { "collection" => "s4" })
    end

    it "reports identical snapshots with no changes" do
      other = NextGraph::Agent::GraphSnapshot.from_graph(graph)
      response = execute(operation: "diff", before_graph: snapshot,
                         after_graph: other)
      expect(response.status).to eq("ok")
      expect(response).to be_valid
      expect(response.changes).to be_empty
    end

    it "reports changed nodes by stable address and variant with typed changes" do
      changed_section = node(
        id: "part-a-section-100-en", kind: "section",
        title: "Section 100 - General (revised)",
        canonical: "urn:collection:s4#section:100", edition: "4.10.0",
        locale: "en", aliases: ["sec-100"],
        metadata: { "anchor" => "part-a-section-100-en", "number" => "101" },
        content_hash: "hash-revised",
      )
      other = NextGraph::Agent::GraphSnapshot.from_graph(
        modified_graph("part-a-section-100-en" => changed_section)
      )
      response = execute(operation: "diff", before_graph: snapshot,
                         after_graph: other)
      expect(response.status).to eq("ok")
      expect(response.changes.size).to eq(1)
      change = response.changes.first
      expect(change.type).to eq("changed")
      expect(change.address).to eq("urn:collection:s4#section:100")
      expect(change.id).to eq("part-a-section-100-en")
      expect(change.kind).to eq("section")
      expect(change.variant.locale).to eq("en")
      fields = change.fields.map { |item| [item.field, item.before_value, item.after_value] }
      expect(fields).to include(
        ["title", "Section 100 - General", "Section 100 - General (revised)"],
        ["attributes.number", "100", "101"],
        ["aliases", nil, "sec-100"],
      )
      expect(change.fields.map(&:field)).to include("content_hash")
    end

    it "reports added and removed nodes with node views" do
      added = node(id: "part-a-section-200-en", kind: "section",
                   title: "Section 200", canonical: "urn:collection:s4#section:200",
                   metadata: { "anchor" => "part-a-section-200-en" })
      other_nodes = nodes.reject { |raw| raw.id == "part-a-section-100-fr" } + [added]
      other = NextGraph::Agent::GraphSnapshot.from_graph(
        collection::Graph.new(nodes: other_nodes, relations: relations,
                              metadata: { "collection" => "s4" })
      )
      response = execute(operation: "diff", before_graph: snapshot,
                         after_graph: other)
      expect(response.status).to eq("ok")
      added_change = response.changes.find { |change| change.type == "added" }
      removed_change = response.changes.find { |change| change.type == "removed" }
      expect(added_change.address).to eq("urn:collection:s4#section:200")
      expect(added_change.node.title).to eq("Section 200")
      expect(removed_change.id).to eq("part-a-section-100-fr")
      expect(removed_change.node.variant.locale).to eq("fr")
    end

    it "requires both snapshots" do
      response = execute(operation: "diff", before_graph: snapshot)
      expect(response.status).to eq("error")
      expect(response.diagnostics.map(&:code))
        .to include("mxg:agent/invalid-request")
    end
  end

  describe "evaluate" do
    let(:definition_yaml) do
      <<~YAML
        schema_version: "1"
        name: s4-pages
        parameters:
          - {name: edition, type: string, default: "4.10.0"}
        select:
          kind: section
          ancestor_kinds: [edition]
        compose:
          order: spine
        emit:
          - kind: site-static
            destination: _site
            path_template: "{ancestor_path}/{slug}.html"
      YAML
    end

    it "evaluates a projection definition to an OutputModel summary" do
      response = evaluate(definition(definition_yaml))
      expect(response.status).to eq("ok")
      expect(response).to be_valid
      summary = response.output_model
      expect(summary.name).to eq("s4-pages")
      expect(summary.checksum).to match(/\A[0-9a-f]{64}\z/)
      expect(summary.entries.map(&:id)).to contain_exactly(
        "part-a-section-100-en", "part-a-section-100-fr"
      )
      entry = summary.entries.find { |item| item.id == "part-a-section-100-en" }
      expect(entry.address).to eq("urn:collection:s4#section:100")
      expect(entry.family).to eq("document")
      expect(entry.ancestors.map(&:kind)).to include("part")
      expect(summary.emissions.map(&:kind)).to eq(["site-static"])
      emission = summary.emissions.first
      expect(emission.routes.map(&:path)).to include(
        "s4-en-4.10.0/edition-4.10.0-en/part-a-en/part-a-section-100-en.html"
      )
      expect(emission.entry_ids).to contain_exactly(
        "part-a-section-100-en", "part-a-section-100-fr"
      )
      expect(summary.parameters).to eq("edition" => "4.10.0")
      expect(summary.stages).to eq(%w[select compose emit])
      expect(summary.lineage["projection"]["name"]).to eq("s4-pages")
      expect(summary.lineage["node_set"].map { |item| item["address"] })
        .to all(eq("urn:collection:s4#section:100"))
    end

    it "binds projection parameters and reports constraint failures" do
      pinned = evaluate(definition(definition_yaml),
                        parameters: { "edition" => "4.9.0" })
      expect(pinned.status).to eq("ok")
      expect(pinned.output_model.entries.map(&:id))
        .to eq(["part-a-section-100-4-9-0-en"])
      expect(pinned.output_model.parameters).to eq("edition" => "4.9.0")

      unknown = evaluate(definition(definition_yaml),
                         parameters: { "bogus" => "1" })
      expect(unknown.status).to eq("error")
      expect(unknown.diagnostics.map(&:code))
        .to include("mxg:projection/unknown-parameter")
    end

    it "returns evaluator diagnostics for empty selections and duplicate routes" do
      empty = definition(<<~YAML)
        schema_version: "1"
        name: empty
        select:
          kind: section
          predicates:
            - {field: title, operator: eq, value: "Nonexistent"}
      YAML
      empty_response = evaluate(empty)
      expect(empty_response.status).to eq("error")
      expect(empty_response.diagnostics.map(&:code))
        .to include("mxg:projection/empty-selection")

      duplicate = definition(<<~YAML)
        schema_version: "1"
        name: duplicate
        select:
          kind: section
        emit:
          - {kind: site-static, destination: _site, path_template: "{kind}.html"}
      YAML
      duplicate_response = evaluate(duplicate)
      expect(duplicate_response.status).to eq("error")
      expect(duplicate_response.diagnostics.map(&:code))
        .to include("mxg:projection/duplicate-route")
    end

    it "requires a definition" do
      response = execute(operation: "evaluate", graph: snapshot)
      expect(response.status).to eq("error")
      expect(response.diagnostics.map(&:code))
        .to include("mxg:agent/invalid-request")
    end
  end

  describe "node family diagnostics" do
    it "reports nodes whose kind has no registered node family" do
      model = NextGraph::GraphModel.new(id: "x", kind: "bogus:thing@1")
      snap = NextGraph::Agent::GraphSnapshot.from_nodes([model])

      query_response = NextGraph::Agent.execute(NextGraph::Agent::Request.new(
        schema_version: "1", operation: "query",
        query: NextGraph::Projection::Query.from_hash("kind" => "bogus:thing@1"),
        graph: snap,
      ))
      expect(query_response.status).to eq("error")
      expect(query_response.diagnostics.map(&:code))
        .to include("mxg:projection/unknown-node-family")

      definition = NextGraph::Projection::Definition.from_yaml(<<~YAML)
        schema_version: "1"
        name: unknown-family
        select: {kind: "bogus:thing@1"}
      YAML
      evaluate_response = NextGraph::Agent.execute(NextGraph::Agent::Request.new(
        schema_version: "1", operation: "evaluate",
        definition: definition, graph: snap,
      ))
      expect(evaluate_response.status).to eq("error")
      expect(evaluate_response.diagnostics.map(&:code))
        .to include("mxg:projection/unknown-node-family")
    end
  end

  describe "evaluate formula bindings" do
    def formula_node(attributes)
      NextGraph::Projection::Formula::FormulaNode.from_hash(attributes)
    end

    let(:sum_ratio) do
      formula_node(
        "id" => "sum-ratio",
        "target" => "r",
        "semantic" => {
          "kind" => "binary", "operator" => "/",
          "left" => {
            "kind" => "binary", "operator" => "+",
            "left" => { "kind" => "variable", "name" => "a" },
            "right" => { "kind" => "variable", "name" => "b" },
          },
          "right" => { "kind" => "variable", "name" => "c" },
        },
        "type" => "number",
      )
    end

    it "evaluates a formula node for instance bindings deterministically" do
      response = execute(
        operation: "evaluate", formula: sum_ratio,
        environment: { "a" => "1", "b" => "2", "c" => "3" },
      )
      expect(response.status).to eq("ok")
      expect(response).to be_valid
      expect(response.formula.status).to eq("evaluated")
      expect(response.formula.target).to eq("r")
      expect(response.formula.value.type).to eq("number")
      expect(response.formula.value.kind).to eq("integer")
      expect(response.formula.value.value).to eq("1")
      expect(response.formula.value.exact).to eq(true)
      expect(response.formula.semantic["kind"]).to eq("binary")

      json = JSON.parse(response.to_json)
      expect(json["formula"]["value"]["value"]).to eq("1")
      expect(json["formula"]["status"]).to eq("evaluated")
      restored = NextGraph::Agent::Response.from_hash(json)
      expect(restored.formula.value.value).to eq("1")
      expect(restored.to_hash).to eq(response.to_hash)

      repeated = execute(
        operation: "evaluate", formula: sum_ratio,
        environment: { "a" => "1", "b" => "2", "c" => "3" },
      )
      expect(repeated.to_json).to eq(response.to_json)
    end

    it "reports formula diagnostics as an error response" do
      response = execute(
        operation: "evaluate",
        formula: formula_node(
          "id" => "unbound",
          "semantic" => { "kind" => "variable", "name" => "missing" },
        ),
        environment: {},
      )
      expect(response.status).to eq("error")
      expect(response).not_to be_valid
      expect(response.formula.status).to eq("error")
      expect(response.diagnostics.map(&:code))
        .to include("mxg:formula/unbound-symbol")
    end
  end

  describe "validate" do
    it "validates a well-formed graph snapshot" do
      response = execute(operation: "validate", graph: snapshot)
      expect(response.status).to eq("ok")
      expect(response).to be_valid
      expect(response.diagnostics).to be_empty
      expect(response.nodes).to be_empty
    end

    it "reports duplicates, dangling relations, invalid nodes and unknown families" do
      original = snapshot.nodes.find { |record| record.id == "part-a-section-100-en" }
      duplicate = NextGraph::Agent::NodeRecord.from_hash(
        original.to_hash.merge("id" => "duplicate-section")
      )
      invalid = NextGraph::Agent::NodeRecord.new(
        id: "invalid-node", kind: "", title: "Invalid", address: ""
      )
      unknown = NextGraph::Agent::NodeRecord.new(
        id: "unknown-node", kind: "bogus:thing", title: "Unknown",
        address: "bogus:thing/unknown-node",
      )
      relation = NextGraph::Agent::RelationRecord.new(
        type: "cites", from: "part-a-section-100-en", to: "ghost"
      )
      bad = NextGraph::Agent::GraphSnapshot.new(
        schema_version: "1", name: "bad",
        nodes: [original, duplicate, invalid, unknown],
        relations: [relation],
      )

      response = execute(operation: "validate", graph: bad)
      expect(response.status).to eq("error")
      expect(response).not_to be_valid
      codes = response.diagnostics.map(&:code)
      expect(codes).to include(
        "mxg:agent/duplicate-identity",
        "mxg:agent/dangling-relation",
        "mxg:agent/invalid-node",
      )
      duplicate_diagnostic = response.diagnostics.find do |diagnostic|
        diagnostic.code == "mxg:agent/duplicate-identity"
      end
      expect(duplicate_diagnostic.params["ids"])
        .to contain_exactly("part-a-section-100-en", "duplicate-section")
    end

    it "requires a graph snapshot" do
      response = execute(operation: "validate")
      expect(response.status).to eq("error")
      expect(response.diagnostics.map(&:code))
        .to include("mxg:agent/invalid-request")
    end
  end

  describe "pilot corpus operations" do
    def pilot_graph
      NextGraph::Agent::Loader.load_graph(
        File.join(__dir__, "fixtures", "ts_bindings", "pilot-graph.json")
      )
    end

    def pilot_definition
      NextGraph::Projection::Definition.from_yaml(
        File.read(File.join(__dir__, "fixtures", "ts_bindings",
                            "pilot-projection.yml"))
      )
    end

    it "runs resolve, query, evaluate and validate over the pilot graph" do
      graph_snapshot = pilot_graph
      resolved = execute(operation: "resolve", target: "s4",
                         graph: graph_snapshot)
      expect(resolved.status).to eq("resolved")
      expect(resolved.nodes.first.id).to eq("s4-en-4.10.0")
      expect(resolved.nodes.first.address).to eq("urn:collection:s4")

      queried = execute(
        operation: "query",
        query: NextGraph::Projection::Query.from_hash(
          "kind" => "section", "edition" => "4.10.0", "locale" => "en"
        ),
        graph: graph_snapshot,
      )
      expect(queried.status).to eq("ok")
      expect(queried).to be_valid
      expect(queried.nodes.map(&:id)).to include("section-100-en")

      evaluated = execute(
        operation: "evaluate", definition: pilot_definition,
        graph: graph_snapshot,
        profiles: {
          "web" => { "version" => "1", "kind" => "site" },
          "pdf-profile" => { "version" => "1", "kind" => "pdf" },
        },
      )
      expect(evaluated.status).to eq("ok")
      expect(evaluated).to be_valid
      expect(evaluated.output_model.name).to eq("s4-pages")
      expect(evaluated.output_model.entries.map(&:id))
        .to eq(["section-100-en"])
      expect(evaluated.output_model.emissions.map(&:kind))
        .to eq(%w[site-spa site-static pdf])

      validated = execute(operation: "validate", graph: graph_snapshot)
      expect(validated.status).to eq("ok")
      expect(validated).to be_valid
      document = JSON.parse(validated.to_json)
      expect(document["operation"]).to eq("validate")
      expect(document["status"]).to eq("ok")
      expect(document["diagnostics"] || []).to eq([])
    end
  end

  describe "the JSON request/response protocol" do
    it "round-trips a Request through its key_value mapping" do
      request = NextGraph::Agent::Request.new(
        schema_version: "1",
        operation: "resolve",
        target: "part-a-section-100-en",
        graph: snapshot,
        pin: NextGraph::Projection::RevisionPin.from_hash(
          "address" => "urn:collection:s4#clause:A-101", "edition" => "4.10.0"
        ),
      )
      json = request.to_json
      parsed = JSON.parse(json)
      expect(parsed["operation"]).to eq("resolve")
      expect(parsed["graph"]["name"]).to eq("s4")
      expect(parsed["graph"]["nodes"].size).to eq(nodes.size)

      restored = NextGraph::Agent::Request.from_json(json)
      expect(restored.to_hash).to eq(request.to_hash)
      expect(restored.graph.nodes.first.address).to eq("urn:collection:s4")
      expect(restored.pin.edition).to eq("4.10.0")
    end

    it "round-trips a Response with node views and diagnostics" do
      response = resolve("part-a-section-100-en")
      json = response.to_json
      restored = NextGraph::Agent::Response.from_json(json)
      expect(restored.to_hash).to eq(response.to_hash)
      expect(restored.valid?).to be(true)
      expect(restored.nodes.first.ancestors.map(&:kind))
        .to eq(%w[publication edition part])

      unresolved = resolve("missing")
      restored_unresolved = NextGraph::Agent::Response.from_json(unresolved.to_json)
      expect(restored_unresolved.to_hash).to eq(unresolved.to_hash)
      expect(restored_unresolved.valid?).to be(false)
      expect(restored_unresolved.diagnostics.first.code)
        .to eq("mxg:agent/resolve-unresolved")
    end

    it "round-trips an evaluated OutputModel summary" do
      response = evaluate(definition(<<~YAML))
        schema_version: "1"
        name: round-trip
        select:
          kind: section
          ancestor_kinds: [part]
        emit:
          - {kind: site-static, destination: _site}
      YAML
      json = response.to_json
      restored = NextGraph::Agent::Response.from_json(json)
      expect(restored.to_hash).to eq(response.to_hash)
      expect(restored.output_model.entries.size).to eq(2)
      expect(restored.output_model.emissions.first.kind).to eq("site-static")
      expect(restored.output_model.lineage["projection"]["name"])
        .to eq("round-trip")
    end

    it "reports an unknown operation as a typed error response" do
      response = execute(operation: "frobnicate", graph: snapshot)
      expect(response.status).to eq("error")
      expect(response).not_to be_valid
      expect(response.diagnostics.map(&:code))
        .to eq(["mxg:agent/unknown-operation"])
    end
  end
end
