# frozen_string_literal: true

require "spec_helper"
require "json"

# The additive projection-language declarations in mxg-pilot-data (#13/#15):
# each pilot rendering configuration declares its site and complete-edition
# outputs as projection definitions alongside the unchanged views, layouts
# and outputs. The definitions validate, evaluate against the collection
# graph, and expand to the same route paths the metanorma OutputLayout
# produces for the existing pilot outputs (id-based slug, raw ancestor ids,
# root/root_id tokens). The node ids below are the ids recorded in the
# existing pilot emission records (build/collection/emissions/*.json).
PILOT_ROOTS = [
  ENV["MXG_PILOT_DATA"],
  File.expand_path("../mxg-pilot-data", NextGraph::ROOT),
  File.join(NextGraph::ROOT, "pilot-data"),
].compact.freeze

PILOT_S4_SITE_ROUTES = [
  "s4-en.html",
  "s4-en/edition-4.10.0-en/part-a-en.html",
  "s4-en/edition-4.10.0-en/part-a-en/part-a-section-100-en.html",
  "s4-en/edition-4.10.0-en/part-a-en/part-a-section-c-appendix-a-en.html",
].freeze

PILOT_SMOL_ROUTES = {
  "smol-site-pages" => {
    "site-spa" => [
      "smol-en.html",
      "smol-en/edition-12-en/part-41-en.html",
      "smol-en/edition-12-en/part-41-en/part-41-en-clause-introduction.html",
    ],
    "site-static" => [
      "smol-en.html",
      "smol-en/edition-12-en/part-41-en.html",
      "smol-en/edition-12-en/part-41-en/part-41-en-clause-introduction.html",
    ],
  },
  "smol-complete-edition" => {
    "pdf" => ["editions/smol-en/smol-complete-edition.pdf"],
  },
}.freeze

PILOT_SRL_ROUTES = {
  "srl-site-pages" => {
    "site-spa" => [
      "srl-en.html",
      "srl-en/edition-12-en/part-41-en.html",
      "srl-en/edition-12-en/part-41-en/part-41-en-clause-introduction.html",
    ],
    "site-static" => [
      "srl-en.html",
      "srl-en/edition-12-en/part-41-en.html",
      "srl-en/edition-12-en/part-41-en/part-41-en-clause-introduction.html",
    ],
  },
  "srl-complete-edition" => {
    "pdf" => ["editions/srl-en/srl-complete-edition.pdf"],
  },
}.freeze

PILOT_CASES = [
  {
    config: "6-iho-s4/s4-views.yaml", graph: :s4,
    routes: {
      "s4-site-pages" => {
        "site-spa" => PILOT_S4_SITE_ROUTES,
        "site-static" => PILOT_S4_SITE_ROUTES,
      },
      "s4-complete-edition" => {
        "pdf" => ["editions/s4-en/s4-complete-edition.pdf"],
      },
    },
  },
  {
    config: "3-suma-iso-10303/smol-views.yaml", graph: :smol,
    routes: PILOT_SMOL_ROUTES,
  },
  {
    config: "3-suma-iso-10303-smol-all/smol-views.yaml", graph: :smol_all,
    routes: PILOT_SMOL_ROUTES,
  },
  {
    config: "3-suma-iso-10303-srl/srl-views.yaml", graph: :srl,
    routes: PILOT_SRL_ROUTES,
  },
  {
    config: "4-pdfa-site/pdfa-views.yaml", graph: :pdfa,
    routes: {
      "pdfa-site-pages" => {
        "site-spa" => ["pdfa-en.html", "pdfa-en/document-hdr-faq-en.html"],
        "site-static" => ["pdfa-en.html", "pdfa-en/document-hdr-faq-en.html"],
      },
      "pdfa-publication" => { "pdf" => ["pdfa-en.pdf"] },
    },
  },
].freeze

RSpec.describe "pilot projection definitions (#13/#15)" do
  let(:collection) { Metanorma::Document::Collection }

  def pilot_config(relative)
    PILOT_ROOTS.each do |root|
      path = File.join(root, relative)
      next unless File.file?(path)

      text = File.read(path)
      return [path, text] if text.include?("\nprojections:")
    end
    nil
  end

  def info_node(id:, kind:, title:, canonical:)
    collection::InformationNode.new(
      id: id, kind: kind, title: title,
      identity: collection::Identity.new(
        canonical: canonical, aliases: [], content_hash: "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: "1", locale: "en", language: "en", script: "Latn",
        stage: "in-force",
      ),
      metadata: {},
    )
  end

  def contains(from, to)
    collection::Relation.new(type: "contains", from: from, to: to,
                             order: 1, role: nil)
  end

  def graph_for(kind)
    case kind
    when :s4
      nodes = [
        info_node(id: "s4-en", kind: "publication", title: "IHO S-4",
                  canonical: "urn:collection:s4"),
        info_node(id: "edition-4.10.0-en", kind: "edition",
                  title: "Edition 4.10.0",
                  canonical: "urn:collection:s4:edition:4.10.0"),
        info_node(id: "part-a-en", kind: "part", title: "Part A",
                  canonical: "urn:collection:s4:part:a"),
        info_node(id: "part-a-section-100-en", kind: "section",
                  title: "Section 100",
                  canonical: "urn:collection:s4:part:a:section:100"),
        info_node(id: "part-a-section-c-appendix-a-en", kind: "annex",
                  title: "Appendix A",
                  canonical: "urn:collection:s4:part:a:annex:a"),
      ]
      relations = [
        contains("s4-en", "edition-4.10.0-en"),
        contains("edition-4.10.0-en", "part-a-en"),
        contains("part-a-en", "part-a-section-100-en"),
        contains("part-a-en", "part-a-section-c-appendix-a-en"),
      ]
      collection::Graph.new(nodes: nodes, relations: relations,
                            metadata: { "collection" => "s4" })
    when :smol, :smol_all, :srl
      prefix = kind == :srl ? "srl" : "smol"
      nodes = [
        info_node(id: "#{prefix}-en", kind: "publication",
                  title: "#{prefix.upcase} collection",
                  canonical: "urn:collection:#{prefix}"),
        info_node(id: "edition-12-en", kind: "edition", title: "Edition 12",
                  canonical: "urn:collection:#{prefix}:edition:12"),
        info_node(id: "part-41-en", kind: "part", title: "Part 41",
                  canonical: "urn:collection:#{prefix}:part:41"),
        info_node(id: "part-41-en-clause-introduction", kind: "clause",
                  title: "Introduction",
                  canonical: "urn:collection:#{prefix}:part:41:clause:introduction"),
      ]
      relations = [
        contains("#{prefix}-en", "edition-12-en"),
        contains("edition-12-en", "part-41-en"),
        contains("part-41-en", "part-41-en-clause-introduction"),
      ]
      collection::Graph.new(nodes: nodes, relations: relations,
                            metadata: { "collection" => prefix })
    when :pdfa
      nodes = [
        info_node(id: "pdfa-en", kind: "publication",
                  title: "PDF Association Documents",
                  canonical: "urn:collection:pdfa"),
        info_node(id: "document-hdr-faq-en", kind: "document",
                  title: "FAQ on HDR in PDF",
                  canonical: "urn:collection:pdfa:document:hdr-faq"),
      ]
      relations = [contains("pdfa-en", "document-hdr-faq-en")]
      collection::Graph.new(nodes: nodes, relations: relations,
                            metadata: { "collection" => "pdfa" })
    end
  end

  def declaration_profiles(declaration)
    declaration.profiles.each_with_object({}) do |profile, map|
      map[profile.name.to_s] = NextGraph::GraphCanonical.value(profile.to_hash)
    end
  end

  it "declares ten projection definitions across the pilot rendering configurations" do
    found = PILOT_CASES.filter_map do |test_case|
      config = pilot_config(test_case[:config])
      next unless config

      NextGraph::Config::File.from_yaml(config.last)
    end
    skip "pilot rendering configurations with projections are not checked out" if found.empty?

    expect(found.sum { |declaration| declaration.projections.size }).to eq(10)
  end

  describe "against the existing pilot configurations" do
    PILOT_CASES.each do |test_case|
      it "validates and evaluates #{test_case[:config]} to the existing output routes" do
        found = pilot_config(test_case[:config])
        skip "pilot rendering configuration with projections is not available" unless found

        path, text = found
        loaded = Metanorma::Document::Collection::ConfigurationLoader.load_file(path)
        expect(loaded.valid?).to be(true)

        declaration = NextGraph::Config::File.from_yaml(text)
        # the migration is additive: the views, layouts and outputs that drive
        # the metanorma Pipeline are still declared
        expect(declaration.views).not_to be_empty
        expect(declaration.layouts).not_to be_empty
        expect(declaration.outputs).not_to be_empty
        expect(declaration.projections.map(&:name)).to eq(test_case[:routes].keys)

        graph = graph_for(test_case[:graph])
        profiles = declaration_profiles(declaration)
        declaration.projections.each do |definition|
          evaluator = NextGraph::Projection::Evaluator.new(
            definition: definition, graph: graph, profiles: profiles,
          )
          expect(evaluator.validate.select(&:error?)).to eq([])
          result = evaluator.evaluate
          expect(result.valid?).to be(true)
          entry_ids = result.output_model.entries.map(&:id).sort
          expect(entry_ids).not_to be_empty
          expect(result.output_model.fidelity).not_to be_nil

          expected = test_case[:routes].fetch(definition.name)
          expect(result.output_model.emissions.map(&:kind))
            .to match_array(expected.keys)
          result.output_model.emissions.each do |emission|
            expect(emission.routes.map(&:path).uniq)
              .to match_array(expected.fetch(emission.kind))
            expect(emission.entry_ids.uniq.sort).to eq(entry_ids)
          end
        end
      end
    end
  end
end
