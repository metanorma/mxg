# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

# Variant axes as projection parameters (#22): the rendering configuration's
# `variants:` block binds the declared projection parameters through
# Projection::Plan (configuration variants, parameter defaults and the
# rendering-configuration path), and the evaluator resolves the bindings
# against the collection graph as variant filters. The S-4, PDFA and SMOL
# configurations are represented by their real declared variant axes; the
# pilot rendering-configuration files are checked when the pilot data is
# available.
RSpec.describe "projection variant axes" do
  let(:collection) { Metanorma::Document::Collection }

  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def node(id:, kind:, title:, canonical:, edition: "4.10.0", locale: "en",
           language: "en", script: "Latn", stage: "in-force",
           direction: "ltr")
    collection::InformationNode.new(
      id: id, kind: kind, title: title,
      identity: collection::Identity.new(
        canonical: canonical, aliases: [], content_hash: "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: edition, locale: locale, language: language,
        script: script, stage: stage, direction: direction,
      ),
      metadata: {},
    )
  end

  def relation(type, from, to, order: 1, role: nil)
    collection::Relation.new(type: type, from: from, to: to, order: order,
                             role: role)
  end

  # S-4-shaped spine: publication -> edition -> part -> sections, with the
  # same node identities in two editions, two locales, two stages, two
  # scripts and two writing directions.
  let(:s4_graph) do
    collection::Graph.new(
      nodes: [
        node(id: "s4-en-4.10.0", kind: "publication", title: "IHO S-4",
             canonical: "urn:collection:s4"),
        node(id: "edition-4.10.0-en", kind: "edition", title: "Edition 4.10.0",
             canonical: "urn:collection:s4#edition:4.10.0"),
        node(id: "edition-4.9.0-en", kind: "edition", title: "Edition 4.9.0",
             canonical: "urn:collection:s4#edition:4.9.0", edition: "4.9.0"),
        node(id: "part-a-en", kind: "part", title: "Part A",
             canonical: "urn:collection:s4#part:a"),
        node(id: "section-100-en", kind: "section",
             title: "Section 100 - General",
             canonical: "urn:collection:s4#section:100"),
        node(id: "section-100-fr", kind: "section",
             title: "Section 100 - Général",
             canonical: "urn:collection:s4#section:100", locale: "fr",
             language: "fr"),
        node(id: "section-100-4.9.0-en", kind: "section",
             title: "Section 100 - General",
             canonical: "urn:collection:s4#section:100", edition: "4.9.0"),
        node(id: "section-100-draft-en", kind: "section",
             title: "Section 100 - Draft",
             canonical: "urn:collection:s4#section:100", stage: "draft"),
        node(id: "section-100-ar", kind: "section",
             title: "Section 100 - Arabic",
             canonical: "urn:collection:s4#section:100", locale: "ar",
             language: "ar", script: "Arab", direction: "rtl"),
      ],
      relations: [
        relation("contains", "s4-en-4.10.0", "edition-4.10.0-en",
                 order: 2, role: "edition"),
        relation("contains", "s4-en-4.10.0", "edition-4.9.0-en",
                 order: 1, role: "edition"),
        relation("contains", "edition-4.10.0-en", "part-a-en",
                 order: 1, role: "part"),
        relation("contains", "part-a-en", "section-100-en",
                 order: 1, role: "section"),
        relation("contains", "part-a-en", "section-100-fr",
                 order: 2, role: "section"),
        relation("contains", "part-a-en", "section-100-draft-en",
                 order: 3, role: "section"),
        relation("contains", "part-a-en", "section-100-ar",
                 order: 4, role: "section"),
        relation("contains", "edition-4.9.0-en", "section-100-4.9.0-en",
                 order: 1, role: "section"),
      ],
      metadata: { "collection" => "s4" },
    )
  end

  def graph_model(id:, graph:)
    NextGraph::GraphModel.new(
      id: id, kind: "metanorma:collection-graph@1", content: graph,
    )
  end

  def evaluate_config(dir, config_yaml, graph:, graph_id: "graph")
    path = write(dir, "config.yml", config_yaml)
    resolver = NextGraph::GraphResolver.new([path])
    workspace = NextGraph::GraphWorkspace.new(
      sample: dir, source_root: dir, out_root: dir,
    )
    plan = NextGraph::Projection::Plan.new(resolver: resolver,
                                           workspace: workspace)
    declarations = plan.declarations
    evaluations = plan.evaluate(
      graphs: [graph_model(id: graph_id, graph: graph)]
    )
    [declarations, evaluations]
  end

  def codes(evaluation)
    evaluation.diagnostics.map(&:code)
  end

  describe "S-4 variant axes" do
    let(:s4_config) do
      <<~YAML
        schema_version: "1"
        id: s4-projection
        variants:
          edition: "4.10.0"
          locale: en
          language: en
          script: Latn
          stage: in-force
          direction: ltr
        projections:
          - name: s4-edition-query
            parameters:
              - {name: edition, type: string, default: "4.9.0"}
              - {name: locale, type: string}
              - {name: language, type: string}
              - {name: script, type: string}
              - {name: stage, type: enum, values: [in-force, draft]}
              - {name: direction, type: string}
            select:
              kind: section
              ancestor_kinds: [edition]
            emit:
              - {kind: site-spa, layout: site-routes, destination: _site, path_template: "{ancestor_path}/{slug}.html"}
      YAML
    end

    it "binds the configuration variants as the projection parameters and filters the graph" do
      Dir.mktmpdir("mxg-variants") do |dir|
        declarations, evaluations = evaluate_config(dir, s4_config,
                                                   graph: s4_graph)
        expect(declarations.size).to eq(1)
        declaration = declarations.first
        expect(declaration.name).to eq("s4-edition-query")
        expect(declaration.source).to eq("config")
        expect(declaration.bindings).to eq(
          "edition" => "4.10.0",
          "locale" => "en",
          "language" => "en",
          "script" => "Latn",
          "stage" => "in-force",
          "direction" => "ltr",
        )
        expect(evaluations.size).to eq(1)
        evaluation = evaluations.first
        expect(evaluation).to be_valid
        expect(evaluation.output_model.parameters).to eq(declaration.bindings)
        expect(evaluation.output_model.entries.map(&:id))
          .to eq(["section-100-en"])
        expect(evaluation.output_model.entries.first.variant).to include(
          "edition" => "4.10.0", "locale" => "en", "script" => "Latn",
          "stage" => "in-force", "direction" => "ltr",
        )
      end
    end

    it "selects another edition from the same graph through the variant binding" do
      old_edition = s4_config.sub('edition: "4.10.0"', 'edition: "4.9.0"')
      Dir.mktmpdir("mxg-variants") do |dir|
        declarations, evaluations = evaluate_config(dir, old_edition,
                                                   graph: s4_graph)
        expect(declarations.first.bindings["edition"]).to eq("4.9.0")
        evaluation = evaluations.first
        expect(evaluation).to be_valid
        expect(evaluation.output_model.entries.map(&:id))
          .to eq(["section-100-4.9.0-en"])
      end
    end

    it "falls back to the declared parameter default when the variant omits the axis" do
      config = <<~YAML
        schema_version: "1"
        id: s4-stage-default
        variants:
          edition: "4.10.0"
          locale: en
        projections:
          - name: s4-stage-query
            parameters:
              - {name: edition, type: string}
              - {name: locale, type: string}
              - {name: stage, type: enum, values: [in-force, draft], default: in-force}
            select:
              kind: section
              ancestor_kinds: [edition]
            emit:
              - {kind: site-spa, destination: _site, path_template: "{slug}.html"}
      YAML
      Dir.mktmpdir("mxg-variants") do |dir|
        declarations, evaluations = evaluate_config(dir, config, graph: s4_graph)
        expect(declarations.first.bindings).to eq(
          "edition" => "4.10.0", "locale" => "en",
        )
        evaluation = evaluations.first
        expect(evaluation).to be_valid
        expect(evaluation.output_model.parameters).to eq(
          "edition" => "4.10.0", "locale" => "en", "stage" => "in-force",
        )
        expect(evaluation.output_model.entries.map(&:id))
          .to eq(["section-100-en"])
      end
    end

    it "lets a query variant predicate take precedence over a parameter binding" do
      config = <<~YAML
        schema_version: "1"
        id: s4-direction
        variants:
          direction: ltr
        projections:
          - name: rtl-sections
            parameters:
              - {name: direction, type: string}
            select:
              kind: section
              ancestor_kinds: [edition]
              direction: rtl
            emit:
              - {kind: site-spa, destination: _site, path_template: "{slug}.html"}
      YAML
      Dir.mktmpdir("mxg-variants") do |dir|
        _declarations, evaluations = evaluate_config(dir, config,
                                                    graph: s4_graph)
        evaluation = evaluations.first
        expect(evaluation).to be_valid
        expect(evaluation.output_model.entries.map(&:id))
          .to eq(["section-100-ar"])
      end
    end

    it "filters script, language and writing direction through the bindings" do
      config = <<~YAML
        schema_version: "1"
        id: s4-arabic
        variants:
          edition: "4.10.0"
          locale: ar
          language: ar
          script: Arab
          stage: in-force
          direction: rtl
        projections:
          - name: arabic-sections
            parameters:
              - {name: edition, type: string}
              - {name: locale, type: string}
              - {name: language, type: string}
              - {name: script, type: string}
              - {name: stage, type: string}
              - {name: direction, type: string}
            select:
              kind: section
              ancestor_kinds: [edition]
            emit:
              - {kind: site-spa, destination: _site, path_template: "{slug}.html"}
      YAML
      Dir.mktmpdir("mxg-variants") do |dir|
        _declarations, evaluations = evaluate_config(dir, config,
                                                    graph: s4_graph)
        evaluation = evaluations.first
        expect(evaluation).to be_valid
        expect(evaluation.output_model.entries.map(&:id))
          .to eq(["section-100-ar"])
        entry = evaluation.output_model.entries.first
        expect(entry.variant["script"]).to eq("Arab")
        expect(entry.variant["direction"]).to eq("rtl")
      end
    end
  end

  describe "PDFA flat collection variant axes" do
    let(:pdfa_graph) do
      collection::Graph.new(
        nodes: [
          node(id: "document-pdf-reference", kind: "document",
               title: "PDF Reference", edition: "current", stage: "published",
               canonical: "urn:collection:pdfa:document:pdf-reference"),
          node(id: "document-archive", kind: "document",
               title: "Archived Guide", edition: "2017", stage: "published",
               canonical: "urn:collection:pdfa:document:archive"),
        ],
        relations: [],
        metadata: { "collection" => "pdfa" },
      )
    end

    it "binds the PDFA edition/locale variants as projection parameters" do
      config = <<~YAML
        schema_version: "1"
        id: pdfa-projection
        variants:
          edition: current
          locale: en
        projections:
          - name: document-pages
            parameters:
              - {name: edition, type: string, default: current}
              - {name: locale, type: string, default: en}
            select:
              kind: document
            emit:
              - {kind: site-spa, layout: site-routes, destination: _site, path_template: "{slug}.html"}
      YAML
      Dir.mktmpdir("mxg-variants") do |dir|
        declarations, evaluations = evaluate_config(dir, config,
                                                   graph: pdfa_graph)
        expect(declarations.first.bindings).to eq(
          "edition" => "current", "locale" => "en",
        )
        evaluation = evaluations.first
        expect(evaluation).to be_valid
        expect(evaluation.output_model.entries.map(&:id))
          .to eq(["document-pdf-reference"])
      end
    end
  end

  describe "SMOL variant axes and depth query" do
    let(:smol_graph) do
      collection::Graph.new(
        nodes: [
          node(id: "smol-12", kind: "publication", title: "ISO 10303 SMOL",
               edition: "12", stage: "published",
               canonical: "urn:collection:smol"),
          node(id: "part-41", kind: "part", title: "Part 41",
               edition: "12", stage: "published",
               canonical: "urn:collection:smol:part:41"),
          node(id: "schema-clause", kind: "clause", title: "Schema Clause",
               edition: "12", stage: "published",
               canonical: "urn:collection:smol:part:41:clause:schema"),
        ],
        relations: [
          relation("contains", "smol-12", "part-41", role: "part"),
          relation("contains", "part-41", "schema-clause", role: "clause"),
        ],
        metadata: { "collection" => "smol" },
      )
    end

    it "selects the published edition-12 clause pages at depth 2" do
      config = <<~YAML
        schema_version: "1"
        id: smol-projection
        variants:
          edition: "12"
          locale: en
          stage: published
        projections:
          - name: smol-pages
            parameters:
              - {name: edition, type: string, default: "12"}
              - {name: locale, type: string, default: en}
              - {name: stage, type: enum, values: [published, draft], default: published}
            select:
              kind: clause
              depth: 2
            emit:
              - {kind: site-spa, layout: site-routes, destination: _site, path_template: "{ancestor_path}/{slug}.html"}
      YAML
      Dir.mktmpdir("mxg-variants") do |dir|
        declarations, evaluations = evaluate_config(dir, config,
                                                   graph: smol_graph)
        expect(declarations.first.bindings).to eq(
          "edition" => "12", "locale" => "en", "stage" => "published",
        )
        evaluation = evaluations.first
        expect(evaluation).to be_valid
        expect(evaluation.output_model.entries.map(&:id))
          .to eq(["schema-clause"])
      end
    end
  end

  describe "rendering configuration variant bindings" do
    it "binds the variants declared in a file:yaml rendering configuration" do
      Dir.mktmpdir("mxg-variants") do |dir|
        write(dir, "s4-views.yaml", <<~YAML)
          schema_version: "1"
          collection: s4
          edition: "4.10.0"
          variants:
            edition: "4.10.0"
            locale: en
            language: en
            script: Latn
            stage: in-force
          views:
            - name: site-pages
              query:
                predicates:
                  - {field: kind, operator: in, values: [publication, part, section]}
          outputs:
            - {name: site_spa, kind: site-spa, view: site-pages, destination: _site}
          projections:
            - name: s4-edition-query
              parameters:
                - {name: edition, type: string, default: "4.9.0"}
                - {name: locale, type: string}
                - {name: stage, type: enum, values: [in-force, draft]}
              select:
                kind: section
                ancestor_kinds: [edition]
              emit:
                - {kind: site-spa, layout: site-routes, destination: _site, path_template: "{ancestor_path}/{slug}.html"}
        YAML
        input = write(dir, "input.yml", <<~YAML)
          schema_version: "1"
          id: s4
          data_sources:
            - {id: s4-views, file: s4-views.yaml, kind: file:yaml}
        YAML
        resolver = NextGraph::GraphResolver.new([input])
        workspace = NextGraph::GraphWorkspace.new(
          sample: dir, source_root: dir, out_root: dir,
        )
        plan = NextGraph::Projection::Plan.new(resolver: resolver,
                                               workspace: workspace)
        declarations = plan.declarations
        expect(declarations.size).to eq(1)
        declaration = declarations.first
        expect(declaration.name).to eq("s4-edition-query")
        expect(declaration.source).to eq("rendering-configuration")
        expect(declaration.bindings).to eq(
          "edition" => "4.10.0", "locale" => "en", "stage" => "in-force",
        )
        evaluations = plan.evaluate(
          graphs: [graph_model(id: "graph", graph: s4_graph)]
        )
        expect(evaluations.size).to eq(1)
        expect(evaluations.first).to be_valid
        expect(evaluations.first.output_model.entries.map(&:id))
          .to eq(["section-100-en"])
      end
    end
  end

  describe "pilot rendering configurations" do
    {
      "6-iho-s4/s4-views.yaml" => { edition: "4.10.0", locale: "en" },
      "4-pdfa-site/pdfa-views.yaml" => { edition: "current", locale: "en" },
      "3-suma-iso-10303/smol-views.yaml" => { edition: "12", locale: "en" },
    }.each do |relative, expected|
      it "declares the variant axes in #{relative}" do
        path = File.join(NextGraph::ROOT, relative)
        skip "pilot rendering configuration #{relative} is not available" unless File.file?(path)

        declaration = NextGraph::Config::File.from_yaml(File.read(path))
        variants = declaration.variants.to_h.transform_keys(&:to_s)
        expect(variants).to include(expected.transform_keys(&:to_s))
        expect(variants["edition"]).not_to be_empty
        expect(variants["locale"]).not_to be_empty
        expect(variants.keys - NextGraph::Projection::Predicate::VARIANT_FIELDS)
          .to eq([])
      end
    end
  end
end
