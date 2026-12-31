# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::Projection::Evaluator do
  let(:collection) { Metanorma::Document::Collection }

  def node(id:, kind:, title:, canonical:, edition: "4.10.0", locale: "en",
           amendment: nil, metadata: {}, aliases: [])
    collection::InformationNode.new(
      id: id, kind: kind, title: title,
      identity: collection::Identity.new(
        canonical: canonical, aliases: aliases,
        content_hash: "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: edition, locale: locale, language: locale, script: "Latn",
        stage: "in-force", amendment: amendment,
      ),
      metadata: metadata,
    )
  end

  def relation(type, from, to, order: 1, role: nil)
    collection::Relation.new(type: type, from: from, to: to, order: order,
                             role: role)
  end

  # an S-4-shaped collection graph: one publication, two editions
  # (4.9.0 / 4.10.0), a part, sections in two editions and two locales, a
  # clause and an amendment record amending it
  let(:nodes) do
    [
      node(id: "s4-en-4.10.0", kind: "publication", title: "IHO S-4",
           canonical: "urn:collection:s4",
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
           metadata: { "anchor" => "a-101", "number" => "A-101" }),
      node(id: "part-a-section-100-amendment-2027-en", kind: "update-record",
           title: "Amendment 2027",
           canonical: "urn:collection:s4#amendment:2027",
           amendment: "2027"),
    ]
  end

  let(:graph) do
    collection::Graph.new(
      nodes: nodes,
      relations: [
        relation("contains", "s4-en-4.10.0", "edition-4.9.0-en", order: 1, role: "edition"),
        relation("contains", "s4-en-4.10.0", "edition-4.10.0-en", order: 2, role: "edition"),
        relation("contains", "edition-4.9.0-en", "part-a-section-100-4-9-0-en", order: 1, role: "section"),
        relation("contains", "edition-4.10.0-en", "part-a-en", order: 1, role: "part"),
        relation("contains", "part-a-en", "part-a-section-100-en", order: 1, role: "section"),
        relation("contains", "part-a-en", "part-a-section-100-fr", order: 2, role: "section"),
        relation("contains", "part-a-section-100-en", "part-a-section-100-clause-a-101-en", order: 1, role: "clause"),
        relation("amends", "part-a-section-100-amendment-2027-en", "part-a-section-100-clause-a-101-en", order: 1),
      ],
      metadata: { "collection" => "s4" },
    )
  end

  def definition(yaml)
    NextGraph::Projection::Definition.from_yaml(yaml)
  end

  def evaluate(yaml, parameters: {}, profiles: {})
    evaluator = described_class.new(
      definition: definition(yaml), graph: graph,
      parameters: parameters, profiles: profiles
    )
    evaluator.evaluate
  end

  def codes(result)
    result.diagnostics.map(&:code)
  end

  # a copy of the S-4 graph where one node carries a new content hash
  def graph_with_content_hash(id, content_hash)
    altered = nodes.map do |item|
      next item unless item.id == id

      collection::InformationNode.new(
        id: item.id, kind: item.kind, title: item.title,
        identity: collection::Identity.new(
          canonical: item.identity.canonical,
          aliases: item.identity.aliases,
          content_hash: content_hash,
        ),
        variant: item.variant, metadata: item.metadata,
      )
    end
    collection::Graph.new(nodes: altered, relations: graph.relations,
                          metadata: graph.metadata)
  end

  describe "select and variant parameters" do
    let(:edition_yaml) do
      <<~YAML
        schema_version: "1"
        name: s4-edition-query
        parameters:
          - {name: edition, type: string, default: "4.10.0"}
        select:
          kind: section
          ancestor_kinds: [edition]
      YAML
    end

    it "resolves the edition parameter against the graph" do
      default = evaluate(edition_yaml)
      expect(default.valid?).to be(true)
      expect(default.output_model.entries.map(&:id))
        .to contain_exactly("part-a-section-100-en", "part-a-section-100-fr")

      old = evaluate(edition_yaml, parameters: { "edition" => "4.9.0" })
      expect(old.valid?).to be(true)
      expect(old.output_model.entries.map(&:id))
        .to eq(["part-a-section-100-4-9-0-en"])
      expect(old.output_model.parameters).to eq("edition" => "4.9.0")
    end

    it "selects both editions from the same graph when no edition binding is applied" do
      yaml = <<~YAML
        schema_version: "1"
        name: all-editions
        select:
          kind: section
          ancestor_kinds: [edition]
      YAML
      result = evaluate(yaml)
      expect(result.valid?).to be(true)
      editions = result.output_model.entries.map { |entry| entry.variant["edition"] }.uniq
      expect(editions).to contain_exactly("4.9.0", "4.10.0")
    end

    it "addresses one node in two locale variants with the same stable address" do
      yaml = <<~YAML
        schema_version: "1"
        name: locale-pages
        parameters:
          - {name: locale, type: string, default: "en"}
        select:
          kind: section
          ancestor_kinds: [edition]
      YAML
      english = evaluate(yaml, parameters: { "locale" => "en" })
                           .output_model.entries.find { |entry| entry.variant["edition"] == "4.10.0" }
      french = evaluate(yaml, parameters: { "locale" => "fr" })
                          .output_model.entries.first
      expect(english.variant["locale"]).to eq("en")
      expect(french.variant["locale"]).to eq("fr")
      expect(english.address).to eq("urn:collection:s4#section:100")
      expect(french.address).to eq(english.address)
    end

    it "reports an empty selection as a diagnostic" do
      result = evaluate(edition_yaml, parameters: { "edition" => "9.9.9" })
      expect(result.valid?).to be(false)
      expect(codes(result)).to include("mxg:projection/empty-selection")
      expect(result.output_model.entries).to eq([])
    end

    it "validates parameters (unknown, type, enum constraints)" do
      yaml = <<~YAML
        schema_version: "1"
        name: parameter-check
        parameters:
          - {name: edition, type: enum, values: ["4.10.0"], default: "4.10.0"}
        select:
          kind: section
      YAML
      expect(codes(evaluate(yaml, parameters: { "bogus" => "x" })))
        .to include("mxg:projection/unknown-parameter")
      invalid = evaluate(yaml, parameters: { "edition" => "4.9.0" })
      expect(codes(invalid)).to include("mxg:projection/invalid-parameter")
    end
  end

  describe "compose" do
    let(:spine_yaml) do
      <<~YAML
        schema_version: "1"
        name: spine
        select:
          predicates:
            - {field: kind, operator: in, values: [publication, edition, part, section, clause]}
        compose:
          order: spine
          context: true
      YAML
    end

    it "orders entries along the spine and derives the ancestor context" do
      result = evaluate(spine_yaml)
      expect(result.valid?).to be(true)
      levels = result.output_model.entries.map { |entry| entry.ancestors.size }
      expect(levels).to eq(levels.sort)
      publication = result.output_model.entries.find { |entry| entry.id == "s4-en-4.10.0" }
      expect(publication.address).to eq("urn:collection:s4")
      clause = result.output_model.entries.find do |entry|
        entry.id == "part-a-section-100-clause-a-101-en"
      end
      expect(clause.ancestors.map { |ancestor| ancestor["id"] })
        .to include("part-a-section-100-en", "part-a-en", "edition-4.10.0-en",
                    "s4-en-4.10.0")
      expect(clause.title).to eq("A-101 Purpose")
    end

    it "collapses a subtree into its ancestor entry and applies include/exclude" do
      yaml = <<~YAML
        schema_version: "1"
        name: collapsed
        select:
          predicates:
            - {field: kind, operator: in, values: [part, section]}
          edition: "4.10.0"
        compose:
          collapse_kinds: [part]
      YAML
      result = evaluate(yaml)
      expect(result.output_model.entries.map(&:id)).to eq(["part-a-en"])

      without_context = <<~YAML
        schema_version: "1"
        name: no-context
        select:
          kind: clause
        compose:
          context: false
      YAML
      clause = evaluate(without_context).output_model.entries.first
      expect(clause.ancestors).to eq([])
    end
  end

  describe "derive transforms" do
    it "folds amendment records into the amended entry (amendment state)" do
      yaml = <<~YAML
        schema_version: "1"
        name: amendments
        select:
          predicates:
            - {field: kind, operator: in, values: [clause, update-record]}
        derive:
          - name: fold-amendments
            parameters: {relation: amends}
      YAML
      result = evaluate(yaml)
      expect(result.valid?).to be(true)
      expect(result.output_model.entries.map(&:id))
        .to eq(["part-a-section-100-clause-a-101-en"])
      clause = result.output_model.entries.first
      amendments = clause.derived["amendment_state"]
      expect(amendments.size).to eq(1)
      expect(amendments.first).to include(
        "id" => "part-a-section-100-amendment-2027-en",
        "kind" => "update-record",
        "relation" => "amends",
      )
      expect(amendments.first["variant"]["amendment"]).to eq("2027")
    end

    it "indexes entries by kind through a registered transform" do
      yaml = <<~YAML
        schema_version: "1"
        name: indexed
        select:
          kind: section
          edition: "4.10.0"
        derive:
          - name: index-by-kind
      YAML
      result = evaluate(yaml)
      entry = result.output_model.entries.first
      expect(entry.derived["kind_index"]["section"])
        .to include("part-a-section-100-en", "part-a-section-100-fr")
    end

    it "reports unknown transforms and unknown transform parameters" do
      unknown = <<~YAML
        schema_version: "1"
        name: bad-transform
        select: {kind: section}
        derive:
          - name: nope
      YAML
      expect(codes(evaluate(unknown))).to include("mxg:projection/unknown-transform")

      bad_param = <<~YAML
        schema_version: "1"
        name: bad-transform-param
        select: {kind: section}
        derive:
          - name: fold-amendments
            parameters: {bogus: 1}
      YAML
      expect(codes(evaluate(bad_param)))
        .to include("mxg:projection/unknown-transform-parameter")
    end
  end

  describe "path tokens" do
    it "renders slug, title_slug, root and root_id with OutputLayout semantics" do
      yaml = <<~YAML
        schema_version: "1"
        name: root-tokens
        select:
          kind: section
          edition: "4.10.0"
          locale: en
        compose:
          order: spine
          context: true
        emit:
          - kind: site-spa
            destination: _site
            path_template: "{root}/{root_id}/{title_slug}/{slug}.html"
      YAML
      route = evaluate(yaml).output_model.emissions.first.routes.first
      expect(route.path).to eq(
        "s4-en-4.10.0/s4-en-4.10.0/section-100-general/part-a-section-100-en.html"
      )

      root_entry = <<~YAML
        schema_version: "1"
        name: root-entry-tokens
        select: {kind: publication}
        emit:
          - {kind: site-spa, destination: _site, path_template: "{root}/{root_id}/{slug}.html"}
      YAML
      expect(evaluate(root_entry).output_model.emissions.first.routes.first.path)
        .to eq("s4-en-4.10.0/s4-en-4.10.0/s4-en-4-10-0.html")
    end
  end

  describe "label, present, emit, fidelity and lineage" do
    let(:yaml) do
      <<~YAML
        schema_version: "1"
        name: s4-pages
        description: S-4 section pages
        parameters:
          - {name: edition, type: string, default: "4.10.0"}
        select:
          kind: section
          ancestor_kinds: [part]
        compose:
          order: spine
        label:
          profile: web
        present:
          - {kind: site-spa, profile: web}
          - {kind: site-static, profile: web}
        emit:
          - kind: site-spa
            destination: _site
            path_template: "{ancestor_path}/{slug}.html"
            profile: web
          - kind: site-static
            destination: _site-static
            path_template: "{ancestor_path}/{slug}.html"
            profile: web
          - kind: pdf
            destination: editions
            layout: grouped
            path_template: "{slug}.pdf"
            profile: pdf-profile
        fidelity:
          preserves: [ids, anchors, links, titles, semantics]
          allows: [route-splitting, context-duplication]
          description: section pages preserve node identities and anchors
      YAML
    end

    let(:profiles) do
      {
        "web" => { "version" => "1", "kind" => "site" },
        "pdf-profile" => { "version" => "1", "kind" => "pdf" },
      }
    end

    it "emits multiple artifact kinds from the same entries" do
      result = evaluate(yaml, profiles: profiles)
      expect(result.valid?).to be(true)
      model = result.output_model
      expect(model.emissions.map(&:kind)).to eq(%w[site-spa site-static pdf])
      entry_ids = model.entries.map(&:id)
      model.emissions.each { |emission| expect(emission.entry_ids).to eq(entry_ids) }
      site_routes = model.emissions.first.routes.map(&:path)
      expect(site_routes).to include(
        "s4-en-4.10.0/edition-4.10.0-en/part-a-en/part-a-section-100-en.html"
      )
      pdf_routes = model.emissions.last.routes.map(&:path)
      expect(pdf_routes).to include("part-a-section-100-en.pdf")
      expect(model.stages).to eq(%w[select compose label present emit])
    end

    it "carries the fidelity contract, bindings and lineage" do
      result = evaluate(yaml, profiles: profiles)
      model = result.output_model
      expect(model.fidelity["preserves"]).to include("ids", "anchors")
      expect(model.fidelity["allows"]).to include("route-splitting")
      expect(model.label).to eq("profile" => "web")
      expect(model.presentations.map { |item| item["kind"] }).to eq(%w[site-spa site-static])
      expect(model.parameters).to eq("edition" => "4.10.0")

      lineage = result.lineage
      expect(lineage["projection"]["name"]).to eq("s4-pages")
      expect(lineage["projection"]["sha256"]).to match(/\A[0-9a-f]{64}\z/)
      expect(lineage["parameters"]).to eq("edition" => "4.10.0")
      expect(lineage["profiles"].keys).to include("web", "pdf-profile")
      expect(lineage["node_set"].map { |item| item["address"] })
        .to all(eq("urn:collection:s4#section:100"))
      expect(lineage["emissions"].map { |item| item["kind"] })
        .to eq(%w[site-spa site-static pdf])
    end

    it "is pure and deterministic (same inputs → identical OutputModel)" do
      first = evaluate(yaml, profiles: profiles)
      second = evaluate(yaml, profiles: profiles)
      expect(first.output_model.checksum).to eq(second.output_model.checksum)
      expect(first.output_model.report).to eq(second.output_model.report)
      expect(first.lineage).to eq(second.lineage)
    end

    it "derives the projection cache key from the definition, bindings, profiles and selected nodes" do
      result = evaluate(yaml, profiles: profiles)
      key = result.lineage["cache_key"]
      expect(key).to match(/\A[0-9a-f]{64}\z/)
      expect(evaluate(yaml, profiles: profiles).lineage["cache_key"]).to eq(key)

      bound = evaluate(yaml, parameters: { "edition" => "4.9.0" }, profiles: profiles)
      expect(bound.lineage["cache_key"]).not_to eq(key)

      changed_profile = evaluate(yaml, profiles: profiles.merge(
        "web" => { "version" => "2", "kind" => "site" }
      ))
      expect(changed_profile.lineage["cache_key"]).not_to eq(key)

      changed_definition = evaluate(
        yaml.sub("destination: _site-static", "destination: _static"),
        profiles: profiles
      )
      expect(changed_definition.lineage["cache_key"]).not_to eq(key)

      selected_changed = described_class.new(
        definition: definition(yaml),
        graph: graph_with_content_hash("part-a-section-100-en", "changed-hash"),
        profiles: profiles,
      ).evaluate
      expect(selected_changed.lineage["cache_key"]).not_to eq(key)
      expect(selected_changed.lineage["node_set"].map { |item| item["content_hash"] })
        .to include("changed-hash")

      unselected_changed = described_class.new(
        definition: definition(yaml),
        graph: graph_with_content_hash("part-a-section-100-clause-a-101-en",
                                       "changed-hash"),
        profiles: profiles,
      ).evaluate
      expect(unselected_changed.lineage["cache_key"]).to eq(key)
    end

    it "reports duplicate layout paths" do
      duplicate = <<~YAML
        schema_version: "1"
        name: duplicate-routes
        select:
          kind: section
        emit:
          - kind: site-spa
            destination: _site
            path_template: "{kind}.html"
      YAML
      result = evaluate(duplicate)
      expect(codes(result)).to include("mxg:projection/duplicate-route")
      diagnostic = result.diagnostics.find { |item| item.code == "mxg:projection/duplicate-route" }
      expect(diagnostic.params["path"]).to eq("section.html")
    end

    it "groups routes for a grouped emit layout with group_by" do
      grouped = <<~YAML
        schema_version: "1"
        name: grouped-edition
        select:
          kind: section
        compose:
          order: spine
          context: true
        emit:
          - kind: pdf
            layout: grouped
            destination: editions
            group_by: kind
            path_template: "editions/{group_slug}/{slug}.pdf"
      YAML
      result = evaluate(grouped)
      expect(codes(result)).not_to include("mxg:projection/duplicate-route")
      emission = result.output_model.emissions.first
      expect(emission.routes.map(&:path).uniq)
        .to eq(["editions/section/part-a-section-100-4-9-0-en.pdf"])
      expect(emission.routes.map(&:entry_id).size)
        .to eq(result.output_model.entries.size)
    end

    it "skips grouped entries whose group key cannot be resolved" do
      missing = <<~YAML
        schema_version: "1"
        name: grouped-missing
        select:
          kind: clause
        emit:
          - kind: pdf
            layout: grouped
            destination: editions
            group_by: attributes.does_not_exist
            path_template: "editions/{group_slug}.pdf"
      YAML
      result = evaluate(missing)
      expect(codes(result)).to include("mxg:projection/missing-group-key")
      expect(result.output_model.emissions.first.routes).to eq([])
    end

    it "parses the definition from YAML and reports unknown stages" do
      parsed = definition(<<~YAML)
        schema_version: "1"
        name: minimal
        select:
          kind: section
        emit:
          - {kind: site-static, destination: _site-static}
      YAML
      expect(parsed.name).to eq("minimal")
      expect(parsed.emits.first.kind).to eq("site-static")

      missing = definition(<<~YAML)
        schema_version: "1"
        name: no-select
      YAML
      expect(codes(described_class.new(definition: missing, graph: graph).evaluate))
        .to include("mxg:projection/missing-select")
    end
  end

  describe "validation diagnostics" do
    it "reports unknown predicate fields and operators" do
      yaml = <<~YAML
        schema_version: "1"
        name: bad-query
        select:
          kind: section
          predicates:
            - {field: bogus.field, operator: eq, value: x}
            - {field: kind, operator: regex, value: ".*"}
      YAML
      diagnostics = evaluate(yaml).diagnostics
      expect(diagnostics.map(&:code)).to include(
        "mxg:projection/unknown-field", "mxg:projection/invalid-predicate"
      )
    end

    it "reports invalid compose orders, unknown artifact kinds, path templates and profiles" do
      yaml = <<~YAML
        schema_version: "1"
        name: bad-stages
        select: {kind: section}
        compose: {order: magic}
        emit:
          - {kind: nope, destination: out, path_template: "{bogus}.html", profile: missing}
      YAML
      diagnostics = evaluate(yaml, profiles: { "web" => {} }).diagnostics
      expect(diagnostics.map(&:code)).to include(
        "mxg:projection/invalid-compose",
        "mxg:projection/unknown-artifact-kind",
        "mxg:projection/invalid-path-template",
        "mxg:projection/unresolved-profile",
      )
    end

    it "reports nodes whose kind has no registered node family" do
      unknown = NextGraph::GraphModel.new(id: "x", kind: "bogus:thing@1")
      yaml = <<~YAML
        schema_version: "1"
        name: unknown-family
        select: {kind: "bogus:thing@1"}
      YAML
      result = described_class.new(
        definition: definition(yaml), nodes: [unknown]
      ).evaluate
      expect(codes(result)).to include("mxg:projection/unknown-node-family")
    end
  end
end
