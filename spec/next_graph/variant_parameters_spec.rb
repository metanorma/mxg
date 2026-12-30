# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

RSpec.describe "variant axes as typed projection parameters (#22)" do
  let(:collection) { Metanorma::Document::Collection }

  def node(id:, canonical:, edition: "4.10.0", locale: "en",
           language: nil, script: "Latn", stage: "in-force",
           amendment: "2027", direction: "ltr", title: nil)
    collection::InformationNode.new(
      id: id, kind: "section", title: title || id,
      identity: collection::Identity.new(
        canonical: canonical, content_hash: "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: edition, locale: locale, language: language || locale,
        script: script, stage: stage, amendment: amendment,
        direction: direction,
      ),
      metadata: {},
    )
  end

  let(:nodes) do
    [
      node(id: "section-100-4.9.0-en", canonical: "urn:collection:s4#section:100",
           edition: "4.9.0", amendment: "2027"),
      node(id: "section-100-4.10.0-en", canonical: "urn:collection:s4#section:100",
           edition: "4.10.0", amendment: "2027"),
      node(id: "section-100-4.10.0-fr", canonical: "urn:collection:s4#section:100",
           edition: "4.10.0", locale: "fr", language: "fr",
           amendment: "2027"),
      node(id: "section-100-amendment-2026-en", canonical: "urn:collection:s4#section:103",
           edition: "4.10.0", amendment: "2026"),
      node(id: "section-100-draft-en", canonical: "urn:collection:s4#section:101",
           edition: "4.10.0", stage: "draft", amendment: "2027"),
      node(id: "section-100-ar", canonical: "urn:collection:s4#section:102",
           edition: "4.10.0", locale: "ar", language: "ar",
           script: "Arab", amendment: "2027", direction: "rtl"),
    ]
  end

  let(:graph) do
    collection::Graph.new(
      nodes: nodes,
      relations: [],
      metadata: { "collection" => "s4" },
    )
  end

  def definition(yaml)
    NextGraph::Projection::Definition.from_yaml(yaml)
  end

  def evaluate(yaml, parameters: {})
    NextGraph::Projection::Evaluator.new(
      definition: definition(yaml), graph: graph, parameters: parameters,
    ).evaluate
  end

  def codes(result)
    result.diagnostics.map(&:code)
  end

  let(:all_axes_yaml) do
    <<~YAML
      schema_version: "1"
      name: variant-axes
      parameters:
        - {name: edition, type: variant, default: "4.10.0", values: ["4.9.0", "4.10.0"]}
        - {name: locale, type: variant, default: en}
        - {name: stage, type: variant, default: in-force}
        - {name: amendment_state, type: variant, default: "2027"}
        - {name: script, type: variant, default: Latn}
        - {name: direction, type: variant, default: ltr}
      select:
        kind: section
    YAML
  end

  describe "typed variant parameters" do
    it "registers the variant axes and their aliases" do
      expect(NextGraph::Projection::VariantAxes.fields).to eq(
        %w[edition locale script language stage amendment direction]
      )
      expect(NextGraph::Projection::VariantAxes.canonical_field("amendment_state"))
        .to eq("amendment")
      expect(NextGraph::Projection::VariantAxes.known?("direction")).to be(true)
      expect(NextGraph::Projection::VariantAxes.known?("flavor")).to be(false)

      values = NextGraph::Projection::VariantValues.from_hash(
        "edition" => "4.10.0", "amendment_state" => "2027",
        "script" => "Latn", "direction" => "ltr"
      )
      expect(values.amendment).to eq("2027")
      expect(values.to_filter).to eq(
        "edition" => "4.10.0", "script" => "Latn",
        "amendment" => "2027", "direction" => "ltr"
      )

      axis = NextGraph::Projection::VariantAxes.axis("stage")
      expect(axis).to be_a(NextGraph::Projection::VariantAxis)
      expect(axis.name).to eq("stage")
    end

    it "validates variant parameter types, axes and constraints" do
      edition = NextGraph::Projection::Parameter.from_hash(
        "name" => "edition", "type" => "variant", "default" => "4.10.0",
        "values" => ["4.9.0", "4.10.0"],
      )
      expect(edition.type_valid?).to be(true)
      expect(edition.variant?).to be(true)
      expect(edition.variant_field).to eq("edition")
      expect(edition.constraint_error("4.10.0")).to be_nil
      expect(edition.constraint_error("9.9.9"))
        .to include("must be one of 4.9.0, 4.10.0")

      amendment = NextGraph::Projection::Parameter.from_hash(
        "name" => "amendment_state", "type" => "variant"
      )
      expect(amendment.variant_field).to eq("amendment")

      unknown = NextGraph::Projection::Parameter.from_hash(
        "name" => "flavor", "type" => "variant", "default" => "x"
      )
      expect(unknown.constraint_error("x"))
        .to include("not a known variant axis")
    end
  end

  describe "binding variant axes against the graph" do
    it "resolves edition, locale, stage, amendment state, script and direction" do
      default = evaluate(all_axes_yaml)
      expect(default.valid?).to be(true)
      expect(default.output_model.entries.map(&:id))
        .to contain_exactly("section-100-4.10.0-en")
      expect(default.output_model.parameters).to include(
        "edition" => "4.10.0", "locale" => "en", "stage" => "in-force",
        "amendment_state" => "2027", "script" => "Latn",
        "direction" => "ltr"
      )
      expect(default.output_model.entries.map(&:id) - nodes.map(&:id))
        .to be_empty

      old = evaluate(all_axes_yaml, parameters: { "edition" => "4.9.0" })
      expect(old.valid?).to be(true)
      expect(old.output_model.entries.map(&:id))
        .to contain_exactly("section-100-4.9.0-en")

      french = evaluate(all_axes_yaml, parameters: { "locale" => "fr" })
      expect(french.valid?).to be(true)
      expect(french.output_model.entries.map(&:id))
        .to contain_exactly("section-100-4.10.0-fr")
      english = default.output_model.entries.first
      french_entry = french.output_model.entries.first
      expect(french_entry.address).to eq(english.address)
      expect(french_entry.variant["locale"]).to eq("fr")

      draft = evaluate(all_axes_yaml, parameters: { "stage" => "draft" })
      expect(draft.output_model.entries.map(&:id))
        .to contain_exactly("section-100-draft-en")

      at_2026 = evaluate(all_axes_yaml,
                         parameters: { "amendment_state" => "2026" })
      expect(at_2026.output_model.entries.map(&:id))
        .to contain_exactly("section-100-amendment-2026-en")

      arabic = evaluate(all_axes_yaml,
                        parameters: { "locale" => "ar", "script" => "Arab",
                                      "direction" => "rtl" })
      expect(arabic.valid?).to be(true)
      expect(arabic.output_model.entries.map(&:id))
        .to contain_exactly("section-100-ar")
      expect(arabic.output_model.entries.first.variant["direction"])
        .to eq("rtl")
    end

    it "reports invalid variant parameter values and unknown axes" do
      invalid = evaluate(all_axes_yaml, parameters: { "edition" => "9.9.9" })
      expect(invalid.valid?).to be(false)
      diagnostic = invalid.diagnostics.find do |item|
        item.code == "mxg:projection/invalid-parameter"
      end
      expect(diagnostic).not_to be_nil
      expect(diagnostic.message).to include("must be one of 4.9.0, 4.10.0")

      unknown = evaluate(<<~YAML)
        schema_version: "1"
        name: unknown-axis
        parameters:
          - {name: flavor, type: variant, default: vanilla}
        select:
          kind: section
      YAML
      expect(unknown.valid?).to be(false)
      diagnostic = unknown.diagnostics.find do |item|
        item.code == "mxg:projection/invalid-parameter"
      end
      expect(diagnostic).not_to be_nil
      expect(diagnostic.message).to include("not a known variant axis")
    end

    it "canonicalizes variant predicates and query aliases" do
      query = NextGraph::Projection::Query.from_yaml(<<~YAML)
        kind: section
        amendment_state: "2026"
      YAML
      expect(query.variant_filter).to eq("amendment" => "2026")
      alias_result = evaluate(<<~YAML)
        schema_version: "1"
        name: alias-query
        select:
          kind: section
          amendment_state: "2026"
      YAML
      expect(alias_result.valid?).to be(true)
      expect(alias_result.output_model.entries.map(&:id))
        .to contain_exactly("section-100-amendment-2026-en")

      expect(NextGraph::Projection::Predicate.supported_field?("amendment_state"))
        .to be(true)
      expect(NextGraph::Projection::Predicate.supported_field?("variant.amendment_state"))
        .to be(true)
      predicate_result = evaluate(<<~YAML)
        schema_version: "1"
        name: alias-predicate
        select:
          kind: section
          predicates:
            - {field: variant.amendment_state, operator: eq, value: "2026"}
      YAML
      expect(predicate_result.valid?).to be(true)
      expect(predicate_result.output_model.entries.map(&:id))
        .to contain_exactly("section-100-amendment-2026-en")
    end

    it "binds configuration variants to declared parameters across axis aliases" do
      Dir.mktmpdir("mxg-variant-config") do |dir|
        File.write(File.join(dir, "views.yaml"), <<~YAML)
          schema_version: "1"
          collection: demo
          edition: "1"
          variants:
            edition: "4.9.0"
            amendment_state: "2026"
          views:
            - name: pages
              query: {kind: section}
          projections:
            - name: config-pages
              parameters:
                - {name: edition, type: variant}
                - {name: amendment, type: variant}
                - {name: amendment_state, type: variant}
              select: {kind: section}
              emit:
                - {kind: site-spa, destination: _site, path_template: "{slug}.html"}
        YAML
        input = File.join(dir, "input.yml")
        File.write(input, <<~YAML)
          schema_version: "1"
          id: demo
          data_sources:
            - {id: views, file: views.yaml, kind: file:yaml}
        YAML
        resolver = NextGraph::GraphResolver.new([input])
        declarations = NextGraph::Projection::Plan.new(resolver: resolver)
                                               .declarations
        declaration = declarations.find { |item| item.name == "config-pages" }
        expect(declaration).not_to be_nil
        expect(declaration.bindings).to eq(
          "edition" => "4.9.0", "amendment" => "2026",
          "amendment_state" => "2026"
        )

        schema_path = File.join(dir, "config.yml")
        schema_text = <<~YAML
          schema_version: "1"
          id: variant-schema
          variants:
            edition: "4.9.0"
            amendment_state: "2026"
        YAML
        File.write(schema_path, schema_text)
        schema_diagnostics = NextGraph::GraphConfigSchema.new(
          schema_path, schema_text
        ).diagnostics
        expect(schema_diagnostics.map(&:code)).not_to include("mxg:config/unknown-key")
        expect(schema_diagnostics.map(&:code)).not_to include("mxg:schema/unknown-key")
      end
    end

    it "binds derive parameters from projection parameters by reference" do
      result = evaluate(<<~YAML)
        schema_version: "1"
        name: bound-derive
        parameters:
          - {name: attribute, type: string, default: kind_index}
        select:
          kind: section
        derive:
          - name: index-by-kind
            parameters:
              attribute: "${attribute}"
      YAML
      expect(result.valid?).to be(true)
      expect(result.output_model.entries).not_to be_empty
      expect(result.output_model.entries).to all(
        satisfy { |entry| entry.derived.key?("kind_index") }
      )
    end
  end
end
