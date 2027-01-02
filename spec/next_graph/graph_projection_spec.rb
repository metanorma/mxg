# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "stringio"
require "tmpdir"

RSpec.describe "projection evaluation in the build pipeline" do
  let(:collection) { Metanorma::Document::Collection }

  # --- real collection graph nodes (corpus grains) -----------------------

  def collection_node(id:, kind:, title:, canonical:, edition: "1",
                      locale: "en", metadata: {}, aliases: [])
    collection::InformationNode.new(
      id: id, kind: kind, title: title,
      identity: collection::Identity.new(
        canonical: canonical, aliases: aliases, content_hash: "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: edition, locale: locale, language: locale, script: "Latn",
        stage: "in-force",
      ),
      metadata: metadata,
    )
  end

  def relation(type, from, to, order: 1, role: nil)
    collection::Relation.new(type: type, from: from, to: to, order: order,
                             role: role)
  end

  def definition(yaml)
    NextGraph::Projection::Definition.from_yaml(yaml)
  end

  def evaluate(yaml, graph:, parameters: {}, profiles: {})
    NextGraph::Projection::Evaluator.new(
      definition: definition(yaml), graph: graph,
      parameters: parameters, profiles: profiles,
    ).evaluate
  end

  def codes(result)
    result.diagnostics.map(&:code)
  end

  # publication -> edition -> part -> section -> clause; the schema clause
  # and the schema node hang directly off the part (the SMOL shape)
  let(:corpus_graph) do
    nodes = [
      collection_node(id: "pub-en", kind: "publication", title: "Demo",
                      canonical: "urn:collection:demo"),
      collection_node(id: "edition-1-en", kind: "edition", title: "Edition 1",
                      canonical: "urn:collection:demo:edition:1"),
      collection_node(id: "part-a-en", kind: "part", title: "Part A",
                      canonical: "urn:collection:demo:part:a"),
      collection_node(id: "section-100-en", kind: "section",
                      title: "Section 100",
                      canonical: "urn:collection:demo:part:a:section:100"),
      collection_node(id: "annex-a-en", kind: "annex", title: "Annex A",
                      canonical: "urn:collection:demo:part:a:annex:a"),
      collection_node(id: "document-1-en", kind: "document",
                      title: "Document 1",
                      canonical: "urn:collection:demo:document:1"),
      collection_node(id: "clause-1-en", kind: "clause", title: "Clause 1",
                      canonical: "urn:collection:demo:clause:1"),
      collection_node(id: "schema-1-en", kind: "schema", title: "Schema 1",
                      canonical: "urn:collection:demo:schema:1"),
      collection_node(id: "schema-clause-en", kind: "clause",
                      title: "Schema Clause",
                      canonical: "urn:collection:demo:schema:clause"),
    ]
    relations = [
      relation("contains", "pub-en", "edition-1-en", role: "edition"),
      relation("contains", "edition-1-en", "part-a-en", role: "part"),
      relation("contains", "part-a-en", "section-100-en", role: "section"),
      relation("contains", "part-a-en", "annex-a-en", role: "annex"),
      relation("contains", "part-a-en", "schema-1-en", role: "schema"),
      relation("contains", "part-a-en", "schema-clause-en", role: "clause"),
      relation("contains", "edition-1-en", "document-1-en", role: "document"),
      relation("contains", "section-100-en", "clause-1-en", role: "clause"),
    ]
    collection::Graph.new(nodes: nodes, relations: relations,
                          metadata: { "collection" => "demo" })
  end

  describe "corpus grain selection" do
    it "selects publication, edition, part, section, annex, document, clause and schema nodes" do
      yaml = <<~YAML
        schema_version: "1"
        name: grains
        select:
          predicates:
            - field: kind
              operator: in
              values: [publication, edition, part, section, annex, document, clause, schema]
      YAML
      result = evaluate(yaml, graph: corpus_graph)
      expect(result.valid?).to be(true)
      expect(result.output_model.entries.map(&:kind).uniq)
        .to contain_exactly("publication", "edition", "part", "section",
                            "annex", "document", "clause", "schema")
      schema = result.output_model.entries.find { |entry| entry.kind == "schema" }
      expect(schema.family).to eq("schema")
      expect(schema.address).to eq("urn:collection:demo:schema:1")
    end

    it "treats depth as the maximum ancestor depth: depth 3 selects the schema clause" do
      yaml = <<~YAML
        schema_version: "1"
        name: schema-clauses
        select:
          kind: clause
          depth: 3
      YAML
      result = evaluate(yaml, graph: corpus_graph)
      expect(result.valid?).to be(true)
      # schema-clause has 3 ancestors (publication, edition, part);
      # clause-1 has 4 (through the section)
      expect(result.output_model.entries.map(&:id)).to eq(["schema-clause-en"])
    end

    it "keeps the clause out when the depth is shallower" do
      yaml = <<~YAML
        schema_version: "1"
        name: shallow
        select:
          kind: clause
          depth: 2
      YAML
      result = evaluate(yaml, graph: corpus_graph)
      expect(codes(result)).to include("mxg:projection/empty-selection")
    end
  end

  describe "fidelity diagnostics" do
    let(:fidelity_graph) do
      nodes = [
        collection_node(id: "pub-en", kind: "publication", title: "Demo",
                        canonical: "urn:collection:demo"),
        collection_node(id: "clause-en", kind: "clause", title: "Clause",
                        canonical: "urn:collection:demo:clause:1"),
        collection_node(id: "untitled-en", kind: "document", title: "",
                        canonical: "urn:collection:demo:document:untitled"),
      ]
      relations = [
        relation("contains", "pub-en", "clause-en", role: "clause"),
        relation("cite", "clause-en", "missing-node", role: "cite"),
      ]
      collection::Graph.new(nodes: nodes, relations: relations,
                            metadata: { "collection" => "demo" })
    end

    it "reports unknown fidelity preserves and allows tokens" do
      yaml = <<~YAML
        schema_version: "1"
        name: bad-fidelity
        select: {kind: clause}
        fidelity:
          preserves: [ids, bogus]
          allows: [magic]
      YAML
      result = evaluate(yaml, graph: fidelity_graph)
      expect(result.valid?).to be(false)
      diagnostics = result.diagnostics.select do |diagnostic|
        diagnostic.code == "mxg:projection/invalid-fidelity"
      end
      expect(diagnostics.map { |diagnostic| diagnostic.params["section"] })
        .to contain_exactly("preserves", "allows")
    end

    it "checks the declared preserves dimensions against the evaluated entries" do
      yaml = <<~YAML
        schema_version: "1"
        name: checked-fidelity
        select:
          predicates:
            - {field: kind, operator: in, values: [publication, clause, document]}
        fidelity:
          preserves: [ids, addresses, titles, links, semantics]
          allows: [route-splitting]
          description: test contract
      YAML
      result = evaluate(yaml, graph: fidelity_graph)
      expect(result.valid?).to be(true)
      expect(result.passed?).to be(true)
      expect(result.passed?(strict: true)).to be(false)
      violations = result.diagnostics.select do |diagnostic|
        diagnostic.code == "mxg:projection/fidelity-violation"
      end
      expect(violations.map { |diagnostic| diagnostic.params["dimension"] })
        .to contain_exactly("titles", "links")
      expect(violations).to all(be_warning)
      expect(result.output_model.fidelity).to include(
        "preserves" => %w[ids addresses titles links semantics],
        "allows" => ["route-splitting"],
      )
    end
  end

  describe "build integration" do
    def write(dir, relative, content)
      path = File.join(dir, relative)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
      path
    end

    def quiet
      original = $stdout
      $stdout = StringIO.new
      yield
    ensure
      $stdout = original
    end

    def render_config(projections: nil, variants: nil, profiles: nil)
      text = <<~YAML
        schema_version: "1"
        collection: demo
        edition: "1"
        views:
          - name: pages
            query:
              predicates:
                - {field: kind, operator: in, values: [document, clause]}
        outputs:
          - name: site_spa
            kind: site-spa
            view: pages
            destination: _site
      YAML
      text += variants if variants
      text += profiles if profiles
      text += projections if projections
      text
    end

    def write_collection_config(dir, views_yaml:,
                                doc: "= Demo Document\n\n== First Section\n\nSome text.\n")
      write(dir, "doc.adoc", doc)
      write(dir, "views.yaml", views_yaml)
      write(dir, "input.yml", <<~YAML)
        schema_version: "1"
        id: demo
        data_sources:
          - {id: doc, file: doc.adoc, kind: file:metanorma+adoc}
          - {id: views, file: views.yaml, kind: file:yaml}
        models:
          - {id: parsed, kind: ceradoc:document@1}
          - {id: graph, kind: metanorma:collection-graph@1}
        processes:
          - id: parse-doc
            processor: ceradoc
            method: parse
            input: {source: doc}
            output: parsed
          - id: build-graph
            processor: metanorma
            method: collection-graph
            input: {documents: parsed, configuration: views}
            output: graph
      YAML
    end

    it "evaluates the rendering configuration's projection on the built collection graph" do
      Dir.mktmpdir("mxg-projection") do |dir|
        views = render_config(
          variants: "variants:\n  edition: \"1\"\n  locale: en\n",
          profiles: "profiles:\n  - {name: web, kind: site, version: \"1\"}\n",
          projections: <<~YAML,
            projections:
              - name: demo-pages
                parameters:
                  - {name: edition, type: string, default: "999"}
                select:
                  predicates:
                    - {field: kind, operator: in, values: [document, clause]}
                  depth: 1
                compose:
                  order: spine
                  context: true
                present:
                  - {kind: site-spa, profile: web}
                emit:
                  - kind: site-spa
                    layout: site-routes
                    destination: _site
                    profile: web
                    path_template: "{ancestor_path}/{slug}.html"
                fidelity:
                  preserves: [ids, addresses, anchors, links, titles, semantics]
                  allows: [route-splitting, context-duplication]
          YAML
        )
        input = write_collection_config(dir, views_yaml: views)
        build = NextGraph::Build.new([input], targets: ["graph"])
        quiet { build.run }

        expect(build.projection_results.size).to eq(1)
        evaluation = build.projection_results.first
        expect(evaluation.name).to eq("demo-pages")
        expect(evaluation.declaration.source).to eq("rendering-configuration")
        expect(evaluation.graph_id).to eq("graph")
        expect(evaluation).to be_valid
        expect(evaluation.output_model.parameters).to eq("edition" => "1")
        expect(evaluation.output_model.entries.map(&:kind))
          .to eq(%w[document clause])
        expect(evaluation.output_model.emissions.map(&:kind)).to eq(["site-spa"])
        routes = evaluation.output_model.emissions.first.routes
        expect(routes.map(&:path))
          .to eq(["document-doc-en.html",
                  "document-doc-en/document-doc-en-clause-dd828cddb0d0.html"])
        expect(evaluation.output_model.fidelity["preserves"])
          .to include("ids", "titles")
        expect(evaluation.output_model.stages)
          .to eq(%w[select compose present emit])
        expect(evaluation.lineage["projection"]["name"]).to eq("demo-pages")
        expect(build.all_diagnostics).to eq([])

        report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
        summary = report["projections"].first
        expect(summary).to include(
          "name" => "demo-pages",
          "source" => "rendering-configuration",
          "graph" => "graph",
          "entries" => 2,
          "emissions" => [include("kind" => "site-spa", "routes" => 2)],
        )
        expect(summary["checksum"]).to eq(evaluation.output_model.checksum)
        expect(evaluation.cache_key).to match(/\A[0-9a-f]{64}\z/)
        expect(summary["cache_key"]).to eq(evaluation.cache_key)
        expect(evaluation.lineage["node_set"].first).to have_key("content_hash")

        sidecar = JSON.parse(
          File.read(File.join(dir, "build", "collection", "projections",
                              "demo-pages.json"))
        )
        expect(sidecar["name"]).to eq("demo-pages")
        expect(sidecar["lineage"]["cache_key"]).to eq(evaluation.cache_key)
        expect(sidecar["output_model"]["emissions"].first["kind"]).to eq("site-spa")
        expect(sidecar["output_model"]["fidelity"]["allows"])
          .to include("route-splitting")
        expect(sidecar["diagnostics"]).to eq([])
        expect(sidecar["lineage"]["projection"]["name"]).to eq("demo-pages")
      end
    end

    it "evaluates a projection declared in the composed config and fails on an empty selection" do
      Dir.mktmpdir("mxg-projection") do |dir|
        write_collection_config(dir, views_yaml: render_config)
        config = write(dir, "config.yml", <<~YAML)
          schema_version: "1"
          id: demo-build
          strict: true
          include:
            - input.yml
          variants:
            edition: "1"
          profiles:
            - {name: web, kind: site, version: "1"}
          projections:
            - name: composed-pages
              parameters:
                - {name: edition, type: string, default: "999"}
              select:
                predicates:
                  - {field: kind, operator: in, values: [annex]}
              present:
                - {kind: site-spa, profile: web}
              emit:
                - {kind: site-spa, destination: _site, profile: web, path_template: "{slug}.html"}
        YAML
        build = NextGraph::Build.new([config], targets: ["graph"])
        error = nil
        quiet do
          begin
            build.run
          rescue NextGraph::GraphValidationError => e
            error = e
          end
        end
        expect(error).to be_a(NextGraph::GraphValidationError)
        expect(error.message).to include("projection evaluation reported 1 error")
        expect(build.projection_results.size).to eq(1)
        evaluation = build.projection_results.first
        expect(evaluation.declaration.source).to eq("config")
        expect(evaluation.diagnostics.map(&:code))
          .to include("mxg:projection/empty-selection")
        diagnostic = build.all_diagnostics.find do |item|
          item.code == "mxg:projection/empty-selection"
        end
        expect(diagnostic).to be_error
        expect(diagnostic.channel).to eq("projection")

        report = JSON.parse(File.read(File.join(dir, "build", "report.json")))
        expect(report["status"]).to eq("failed")
        expect(report["diagnostics"]["diagnostics"].map { |item| item["code"] })
          .to include("mxg:projection/empty-selection")
        expect(report["projections"].first["diagnostics"].map { |item| item["code"] })
          .to include("mxg:projection/empty-selection")
      end
    end

    it "fails a strict build on projection fidelity warnings" do
      Dir.mktmpdir("mxg-projection") do |dir|
        views = render_config(projections: <<~YAML)
          projections:
            - name: titled-pages
              select:
                kind: document
              fidelity:
                preserves: [ids, titles]
        YAML
        write_collection_config(dir, views_yaml: views,
                                doc: "== First Section\n\nSome text.\n")
        config = write(dir, "config.yml", <<~YAML)
          schema_version: "1"
          id: strict-demo
          strict: true
          include:
            - input.yml
        YAML
        build = NextGraph::Build.new([config], targets: ["graph"])
        error = nil
        quiet do
          begin
            build.run
          rescue NextGraph::GraphValidationError => e
            error = e
          end
        end
        expect(error).to be_a(NextGraph::GraphValidationError)
        expect(error.message).to include("under strict policy")
        diagnostic = build.all_diagnostics.find do |item|
          item.code == "mxg:projection/fidelity-violation"
        end
        expect(diagnostic).to be_warning
        expect(diagnostic.params["dimension"]).to eq("titles")
      end
    end

    it "surfaces projection definition diagnostics with positions through mxg validate" do
      Dir.mktmpdir("mxg-projection") do |dir|
        views = render_config(projections: <<~YAML)
          projections:
            - name: bad-pages
              select:
                predicates:
                  - {field: bogus.field, operator: eq, value: x}
              emit:
                - {kind: nope, destination: out, path_template: "{bogus}.html", profile: missing}
        YAML
        input = write_collection_config(dir, views_yaml: views)
        views_path = File.join(dir, "views.yaml")

        resolver = NextGraph::GraphResolver.new([input])
        validator = NextGraph::GraphValidator.new(resolver)
        project_diagnostics = validator.diagnostics.select do |diagnostic|
          diagnostic.channel == "projection"
        end
        expect(project_diagnostics.map(&:code)).to include(
          "mxg:projection/unknown-field",
          "mxg:projection/unknown-artifact-kind",
          "mxg:projection/invalid-path-template",
          "mxg:projection/unresolved-profile",
        )
        expect(project_diagnostics).to all(be_error)
        expect(project_diagnostics.map { |diagnostic| diagnostic.origin&.path }.uniq)
          .to eq([views_path])
        expect(project_diagnostics.map(&:line)).to all(be_a(Integer))

        original = $stdout
        $stdout = StringIO.new
        error = nil
        begin
          NextGraph::CLI.start(["validate", input])
        rescue StandardError => e
          error = e
        ensure
          output = $stdout.string
          $stdout = original
        end
        expect(error).to be_a(NextGraph::GraphValidationError)
        expect(error.diagnostics.map(&:code))
          .to include("mxg:projection/unknown-field")
        expect(output).to include("unsupported projection predicate field")
        expect(output).to include(views_path)
      end
    end
  end
end
