# frozen_string_literal: true

require "spec_helper"

RSpec.describe "derived views (amendment state / RoU and locale variants)" do
  def node_contract(id:, kind:, address:, title:, canonical: nil,
                    anchor: nil, variants: {}, metadata: {},
                    relations: [])
    attributes = {}
    attributes["canonical"] = canonical if canonical
    attributes["anchor"] = anchor if anchor
    attributes["title"] = title
    attributes["content_hash"] = "hash-#{id}"
    attributes.merge!(metadata)
    NextGraph::NodeContract.new(
      id: id, kind: kind, family: "document", address: address,
      title: title, attributes: attributes, variants: variants,
      relations: relations,
    )
  end

  def graph_object(id:, kind:, title:, canonical: nil, anchor: nil,
                   variants: {}, metadata: {})
    attributes = {}
    attributes["canonical"] = canonical if canonical
    attributes["anchor"] = anchor if anchor
    attributes["title"] = title
    attributes["content_hash"] = "hash-#{id}"
    metadata.each { |key, value| attributes[key.to_s] = value }
    attributes["variant"] = NextGraph::GraphRecord.from(variants)
    NextGraph::GraphObject.new(
      id: id, kind: kind, attributes: NextGraph::GraphRecord.from(attributes),
    )
  end

  # S-4 loose-leaf corpus shape: publication → edition → part → section →
  # clause, plus an amendment update record.
  def s4_amendment_contracts
    [
      node_contract(
        id: "s4-en-4.10.0", kind: "publication",
        address: "urn:collection:s4",
        canonical: "urn:collection:s4", anchor: "s4-en",
        title: "IHO S-4", variants: { "edition" => "4.10.0", "locale" => "en" },
      ),
      node_contract(
        id: "edition-4.10.0-en", kind: "edition",
        address: "urn:collection:s4#edition:4.10.0",
        canonical: "urn:collection:s4#edition:4.10.0",
        anchor: "edition-4-10-0", title: "Edition 4.10.0",
        variants: { "edition" => "4.10.0", "locale" => "en" },
      ),
      node_contract(
        id: "part-a-en", kind: "part",
        address: "urn:collection:s4#part:a",
        canonical: "urn:collection:s4#part:a", anchor: "part-a",
        title: "Part A", variants: { "edition" => "4.10.0", "locale" => "en" },
      ),
      node_contract(
        id: "s4-clause-a-101-en", kind: "clause",
        address: "urn:collection:s4#clause:A-101",
        canonical: "urn:collection:s4#clause:A-101",
        anchor: "a-101", title: "A-101 Purpose",
        variants: { "edition" => "4.10.0", "locale" => "en" },
      ),
      node_contract(
        id: "s4-clause-a-102-en", kind: "clause",
        address: "urn:collection:s4#clause:A-102",
        canonical: "urn:collection:s4#clause:A-102",
        anchor: "a-102", title: "A-102 Scope",
        variants: { "edition" => "4.10.0", "locale" => "en" },
      ),
      node_contract(
        id: "amendment-2027-en", kind: "update-record",
        address: "urn:collection:s4#amendment:2027",
        canonical: "urn:collection:s4#amendment:2027",
        anchor: "amendment-2027", title: "Amendment 2027",
        variants: { "edition" => "4.10.0", "locale" => "en",
                    "amendment" => "2027" },
        metadata: {
          "sequence" => 1,
          "effective_date" => "2027-01-01",
          "circular_letter" => {
            "identifier" => "IHO CL 2027/01",
            "title" => "Amendments to S-4",
            "date" => "2026-12-15",
          },
          "changes" => [
            {
              "address" => "urn:collection:s4#clause:A-101",
              "action" => "replace",
              "title" => "A-101 Purpose (amended 2027)",
              "content_hash" => "hash-amended-a-101",
            },
            {
              "address" => "urn:collection:s4#clause:A-103",
              "action" => "insert",
              "id" => "s4-clause-a-103-en",
              "kind" => "clause",
              "title" => "A-103 New provision",
              "content_hash" => "hash-a-103",
            },
          ],
          "amends" => ["urn:collection:s4#clause:A-102"],
        },
      ),
    ]
  end

  # PDFA corpus shape: publication + member documents with shared identities
  # in en/fr/es, plus Arabic (bidi) and Mongolian (vertical) variants.
  def pdfa_locale_contracts
    [
      node_contract(
        id: "pdfa-publication", kind: "publication",
        address: "urn:collection:pdfa",
        canonical: "urn:collection:pdfa", anchor: "pdfa",
        title: "PDF/A collection", variants: { "edition" => "2.0" },
      ),
      node_contract(
        id: "pdfa-document-en", kind: "document",
        address: "urn:collection:pdfa#doc:pdfa-2",
        canonical: "urn:collection:pdfa#doc:pdfa-2",
        anchor: "pdfa-2", title: "PDF/A-2 requirements",
        variants: { "locale" => "en", "language" => "en",
                    "script" => "Latn", "direction" => "ltr",
                    "edition" => "2.0" },
        metadata: { "render_profile" => "default" },
      ),
      node_contract(
        id: "pdfa-document-fr", kind: "document",
        address: "urn:collection:pdfa#doc:pdfa-2",
        canonical: "urn:collection:pdfa#doc:pdfa-2",
        anchor: "pdfa-2", title: "Exigences PDF/A-2",
        variants: { "locale" => "fr", "language" => "fr",
                    "script" => "Latn", "direction" => "ltr",
                    "edition" => "2.0" },
        metadata: { "render_profile" => "default" },
      ),
      node_contract(
        id: "pdfa-document-es", kind: "document",
        address: "urn:collection:pdfa#doc:pdfa-2",
        canonical: "urn:collection:pdfa#doc:pdfa-2",
        anchor: "pdfa-2", title: "Requisitos PDF/A-2",
        variants: { "locale" => "es", "language" => "es",
                    "script" => "Latn", "direction" => "ltr",
                    "edition" => "2.0" },
        metadata: { "render_profile" => "default" },
      ),
      node_contract(
        id: "pdfa-document-ar", kind: "document",
        address: "urn:collection:pdfa#doc:pdfa-2",
        canonical: "urn:collection:pdfa#doc:pdfa-2",
        anchor: "pdfa-2", title: "متطلبات PDF/A-2",
        variants: { "locale" => "ar", "language" => "ar",
                    "script" => "Arab", "direction" => "rtl",
                    "edition" => "2.0" },
        metadata: { "render_profile" => "rtl" },
      ),
      node_contract(
        id: "pdfa-document-mn", kind: "document",
        address: "urn:collection:pdfa#doc:pdfa-2",
        canonical: "urn:collection:pdfa#doc:pdfa-2",
        anchor: "pdfa-2", title: "PDF/A-2 шаардлага",
        variants: { "locale" => "mn", "language" => "mn",
                    "script" => "Mong", "direction" => "ttb",
                    "edition" => "2.0" },
        metadata: { "render_profile" => "vertical",
                    "vertical_layout" => true },
      ),
    ]
  end

  def locale_options
    {
      required_locales: %w[en fr es],
      policy: {
        route_template: "{identity}/{locale}.html",
        symbolic_route_template: "{identity}/{locale}/{selector}.html",
        hreflang_field: "locale",
        x_default: "en",
        default_locale: "en",
      },
      capabilities: [
        { profile: "default", directions: ["ltr"] },
        { profile: "rtl", bidi: true, semantic_punctuation: true,
          directions: %w[ltr rtl], scripts: ["Arab"] },
        { profile: "vertical", vertical_layout: true,
          semantic_punctuation: true, directions: %w[ltr ttb],
          scripts: ["Mong"] },
      ],
      check_parity: true,
      check_capabilities: true,
    }
  end

  describe "corpus NodeContract derived views" do
    it "folds the S-4 amendment state, RoU and change package" do
      result = NextGraph::Projection::DerivedViews.build(
        nodes: s4_amendment_contracts,
        amendment: {
          through: 1, edition: "4.10.0", identity: "S-4",
          per_page: 25,
        },
      )
      expect(result).to be_valid
      amendments = result.amendments
      expect(amendments["valid"]).to be(true)
      expect(amendments["state"]["through"]).to eq(1)
      expect(amendments["state"]["edition"]).to eq("4.10.0")
      nodes = amendments["state"]["nodes"].to_h do |node|
        [node["address"], node]
      end
      expect(nodes["urn:collection:s4#clause:A-101"]["title"])
        .to eq("A-101 Purpose (amended 2027)")
      expect(nodes["urn:collection:s4#clause:A-103"]["title"])
        .to eq("A-103 New provision")
      expect(nodes["urn:collection:s4#clause:A-102"]["applied"].map { |a| a["sequence"] })
        .to eq([1])

      rou = amendments["records_of_updates"]
      expect(rou["identity"]).to eq("S-4")
      expect(rou["records"].map { |record| record["sequence"] }).to eq([1])
      expect(rou["pages"].first["path"])
        .to eq("records-of-updates/s-4.html")

      package = amendments["change_package"]
      changes = package["changes"].to_h { |item| [item["address"], item] }
      expect(changes["urn:collection:s4#clause:A-101"]["change"])
        .to eq("modified")
      expect(changes["urn:collection:s4#clause:A-103"]["change"])
        .to eq("added")
    end

    it "checks PDF/A trilingual parity, bidi/vertical capabilities and hreflang routing" do
      result = NextGraph::Projection::DerivedViews.build(
        nodes: pdfa_locale_contracts,
        locale_variants: locale_options,
      )
      expect(result).to be_valid
      report = result.locale_variants

      parity = report["parity"]
      expect(parity["green"]).to be(true)
      group = parity["groups"].find do |item|
        item["identity"] == "urn:collection:pdfa#doc:pdfa-2"
      end
      expect(group["anchor"]).to eq("pdfa-2")
      expect(group["locales"]).to include("en", "fr", "es", "ar", "mn")
      expect(Array(group["missing_locales"])).to be_empty

      capabilities = report["capabilities"]
      expect(capabilities["valid"]).to be(true)
      checks = capabilities["checks"].to_h { |item| [item["locale"], item] }
      expect(checks["ar"]["html_dir"]).to eq("rtl")
      expect(checks["ar"]["supported"]).to be(true)
      expect(checks["mn"]["writing_mode"]).to eq("vertical-rl")
      expect(checks["mn"]["supported"]).to be(true)

      routing = report["routing"]
      expect(routing["valid"]).to be(true)
      routes = routing["routes"]
      english = routes.find do |route|
        route["identity"] == "urn:collection:pdfa#doc:pdfa-2" &&
          route["locale"] == "en"
      end
      expect(english["path"])
        .to eq("urn-collection-pdfa-doc-pdfa-2/en.html")
      expect(english["hreflang"]).to eq("en")
      expect(english["canonical"]).to be(true)
      expect(english["alternates"].map { |alt| alt["hreflang"] })
        .to contain_exactly("en", "fr", "es", "ar", "mn", "x-default")
      expect(routing["selectors"].map { |item| item["selector"] }.uniq)
        .to eq(["latest"])
    end

    it "is deterministic across repeated builds" do
      first = NextGraph::Projection::DerivedViews.build(
        nodes: pdfa_locale_contracts,
        locale_variants: locale_options,
      ).to_report
      second = NextGraph::Projection::DerivedViews.build(
        nodes: pdfa_locale_contracts,
        locale_variants: locale_options,
      ).to_report
      expect(first).to eq(second)
    end
  end

  describe "projection evaluator hooks" do
    def definition(yaml)
      NextGraph::Projection::Definition.from_yaml(yaml)
    end

    def evaluate(yaml, nodes, parameters: {})
      NextGraph::Projection::Evaluator.new(
        definition: definition(yaml), nodes: nodes, parameters: parameters,
      ).evaluate
    end

    it "attaches the amendment fold, RoU and change package to the OutputModel" do
      nodes = [
        graph_object(
          id: "s4-clause-a-101-en", kind: "clause",
          canonical: "urn:collection:s4#clause:A-101",
          anchor: "a-101", title: "A-101 Purpose",
          variants: { "edition" => "4.10.0", "locale" => "en" },
        ),
        graph_object(
          id: "amendment-2027-en", kind: "update-record",
          canonical: "urn:collection:s4#amendment:2027",
          anchor: "amendment-2027", title: "Amendment 2027",
          variants: { "edition" => "4.10.0", "locale" => "en" },
          metadata: {
            "sequence" => 1,
            "effective_date" => "2027-01-01",
            "circular_letter" => {
              "identifier" => "IHO CL 2027/01",
              "date" => "2026-12-15",
            },
            "changes" => [
              {
                "address" => "urn:collection:s4#clause:A-101",
                "action" => "replace",
                "title" => "A-101 Purpose (amended 2027)",
                "content_hash" => "hash-amended-a-101",
              },
            ],
          },
        ),
      ]
      result = evaluate(<<~YAML, nodes)
        schema_version: "1"
        name: s4-amendment-view
        select:
          predicates:
            - {field: kind, operator: in, values: [clause, update-record]}
        derive:
          - name: fold-amendment-state
            parameters: {through: 1, per_page: 10, identity: S-4}
      YAML

      expect(result).to be_valid
      model = result.output_model
      expect(model.amendments).not_to be_nil
      expect(model.amendments["state"]["through"]).to eq(1)
      expect(model.amendments["records_of_updates"]["identity"]).to eq("S-4")
      expect(model.amendments["records_of_updates"]["pages"].first["path"])
        .to eq("records-of-updates/s-4.html")
      expect(model.amendments["change_package"]["changes"].first["change"])
        .to eq("modified")
      expect(model.report["amendments"]).to eq(model.amendments)

      entry = model.entries.find { |item| item.id == "s4-clause-a-101-en" }
      expect(entry.title).to eq("A-101 Purpose (amended 2027)")
      expect(entry.derived["amendment_state"]["title"])
        .to eq("A-101 Purpose (amended 2027)")
      expect(model.entries.map(&:id)).not_to include("amendment-2027-en")
    end

    it "scopes the amendment fold to the selected variant entries" do
      nodes = [
        graph_object(
          id: "clause-a-101-4.10-en", kind: "clause",
          canonical: "urn:collection:s4#clause:A-101",
          anchor: "a-101", title: "A-101 Purpose",
          variants: { "edition" => "4.10.0", "locale" => "en" },
        ),
        graph_object(
          id: "clause-a-101-4.9-en", kind: "clause",
          canonical: "urn:collection:s4#clause:A-101-old",
          anchor: "a-101-old", title: "A-101 Purpose (4.9.0)",
          variants: { "edition" => "4.9.0", "locale" => "en" },
        ),
        graph_object(
          id: "amendment-2027-en", kind: "update-record",
          canonical: "urn:collection:s4#amendment:2027",
          anchor: "amendment-2027", title: "Amendment 2027",
          variants: { "edition" => "4.10.0", "locale" => "en" },
          metadata: {
            "sequence" => 1,
            "effective_date" => "2027-01-01",
            "circular_letter" => {
              "identifier" => "IHO CL 2027/01",
              "date" => "2026-12-15",
            },
            "changes" => [
              {
                "address" => "urn:collection:s4#clause:A-101",
                "action" => "replace",
                "title" => "A-101 Purpose (amended 2027)",
                "content_hash" => "hash-amended-a-101",
              },
            ],
          },
        ),
        graph_object(
          id: "amendment-2026-en", kind: "update-record",
          canonical: "urn:collection:s4#amendment:2026",
          anchor: "amendment-2026", title: "Amendment 2026",
          variants: { "edition" => "4.9.0", "locale" => "en" },
          metadata: {
            "sequence" => 1,
            "effective_date" => "2026-01-01",
            "circular_letter" => {
              "identifier" => "IHO CL 2026/01",
              "date" => "2025-12-15",
            },
            "changes" => [
              {
                "address" => "urn:collection:s4#clause:A-101-old",
                "action" => "replace",
                "title" => "A-101 Purpose (4.9.0 amended)",
                "content_hash" => "hash-amended-a-101-old",
              },
            ],
          },
        ),
      ]
      result = evaluate(<<~YAML, nodes, parameters: { "edition" => "4.10.0" })
        schema_version: "1"
        name: s4-amendment-variant
        parameters:
          - {name: edition, type: variant}
        select:
          predicates:
            - {field: kind, operator: in, values: [clause, update-record]}
        derive:
          - name: fold-amendment-state
            parameters: {through: 1, per_page: 10, identity: S-4}
      YAML

      expect(result).to be_valid
      expect(result.diagnostics).to eq([])
      model = result.output_model
      expect(model.amendments["state"]["nodes"].map { |node| node["address"] })
        .to eq(["urn:collection:s4#clause:A-101"])
      expect(model.amendments["records_of_updates"]["records"].map { |r| r["id"] })
        .to eq(["amendment-2027-en"])
      expect(model.amendments["change_package"]["changes"].map { |c| c["change"] })
        .to eq(["modified"])
      expect(model.entries.map(&:id)).to eq(["clause-a-101-4.10-en"])
    end

    it "folds entries passed to DerivedViews.build without graph nodes" do
      nodes = [
        graph_object(
          id: "s4-clause-a-101-en", kind: "clause",
          canonical: "urn:collection:s4#clause:A-101",
          anchor: "a-101", title: "A-101 Purpose",
          variants: { "edition" => "4.10.0", "locale" => "en" },
        ),
        graph_object(
          id: "amendment-2027-en", kind: "update-record",
          canonical: "urn:collection:s4#amendment:2027",
          anchor: "amendment-2027", title: "Amendment 2027",
          variants: { "edition" => "4.10.0", "locale" => "en" },
          metadata: {
            "sequence" => 1,
            "effective_date" => "2027-01-01",
            "circular_letter" => {
              "identifier" => "IHO CL 2027/01",
              "date" => "2026-12-15",
            },
            "changes" => [
              {
                "address" => "urn:collection:s4#clause:A-101",
                "action" => "replace",
                "title" => "A-101 Purpose (amended 2027)",
                "content_hash" => "hash-amended-a-101",
              },
            ],
          },
        ),
      ]
      definition = definition(<<~YAML)
        schema_version: "1"
        name: s4-amendment-entries
        select:
          predicates:
            - {field: kind, operator: in, values: [clause, update-record]}
      YAML
      result = NextGraph::Projection::Evaluator.new(
        definition: definition, nodes: nodes,
      ).evaluate
      expect(result).to be_valid

      views = NextGraph::Projection::DerivedViews.build(
        entries: result.output_model.entries,
        amendment: { through: 1, identity: "S-4", per_page: 25 },
      )
      expect(views).to be_valid
      amendments = views.amendments
      expect(amendments["valid"]).to be(true)
      state_nodes = amendments["state"]["nodes"].to_h do |node|
        [node["address"], node]
      end
      expect(state_nodes["urn:collection:s4#clause:A-101"]["title"])
        .to eq("A-101 Purpose (amended 2027)")
      expect(amendments["records_of_updates"]["records"].map { |r| r["sequence"] })
        .to eq([1])
    end

    it "attaches locale parity, capabilities and per-entry variant routes to the OutputModel" do
      nodes = %w[en fr es].map do |locale|
        graph_object(
          id: "s4-section-100-#{locale}", kind: "section",
          canonical: "urn:collection:s4#section:100",
          anchor: "s-100", title: "Section 100",
          variants: { "locale" => locale, "language" => locale,
                      "script" => "Latn", "direction" => "ltr",
                      "edition" => "4.10.0" },
          metadata: { "render_profile" => "default" },
        )
      end
      result = evaluate(<<~YAML, nodes)
        schema_version: "1"
        name: s4-locale-view
        select:
          predicates:
            - {field: kind, operator: in, values: [section]}
        derive:
          - name: locale-variant-routing
            parameters:
              required_locales: [en, fr, es]
              policy:
                route_template: "{identity}/{locale}.html"
                symbolic_route_template: "{identity}/{locale}/{selector}.html"
                hreflang_field: locale
                x_default: en
                default_locale: en
              capabilities:
                - {profile: default, directions: [ltr]}
              check_parity: true
              check_capabilities: true
      YAML

      expect(result).to be_valid
      model = result.output_model
      expect(model.locale_variants).not_to be_nil
      expect(model.locale_variants["parity"]["green"]).to be(true)
      expect(model.locale_variants["capabilities"]["valid"]).to be(true)
      routes = model.locale_variants["routing"]["routes"]
      expect(routes.map { |route| route["path"] }).to contain_exactly(
        "urn-collection-s4-section-100/en.html",
        "urn-collection-s4-section-100/fr.html",
        "urn-collection-s4-section-100/es.html",
      )
      expect(model.report["locale_variants"]).to eq(model.locale_variants)

      french = model.entries.find { |item| item.id == "s4-section-100-fr" }
      expect(french.derived["hreflang"]).to eq("fr")
      expect(french.derived["html_dir"]).to eq("ltr")
      expect(french.derived["variant_route"]["path"])
        .to eq("urn-collection-s4-section-100/fr.html")
      expect(french.derived["variant_route"]["alternates"].map { |alt| alt["hreflang"] })
        .to contain_exactly("en", "fr", "es", "x-default")
    end
  end
end
