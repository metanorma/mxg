# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "json"
require "tmpdir"

# The M4 locale-variant bridge: the rendering configuration's projections
# that declare the locale-variant-routing derive are evaluated against the
# collection graph and contribute the SiteModel builder options
# (locale_variants:, entry_derived:) that the core collection pipeline
# forwards to Metanorma::Document::SiteModel.build.
RSpec.describe NextGraph::CollectionLocaleVariants do
  let(:collection) { Metanorma::Document::Collection }

  around do |example|
    Dir.mktmpdir("collection-locale-variants") do |dir|
      @dir = dir
      example.run
    end
  end

  def write_config(data, name: "views.json")
    path = File.join(@dir, name)
    File.write(path, data.is_a?(String) ? data : JSON.generate(data))
    path
  end

  def node(id:, kind:, canonical:, locale:, edition: "4.10.0",
           anchor: "s-100", title: nil)
    metadata = anchor.nil? ? {} : { "anchor" => anchor }
    collection::InformationNode.new(
      id: id, kind: kind, title: title || "#{kind} #{locale}",
      identity: collection::Identity.new(
        canonical: canonical, aliases: [], content_hash: "hash-#{id}",
      ),
      variant: collection::Variant.new(
        edition: edition, locale: locale, language: locale,
        script: locale == "ar" ? "Arab" : "Latn", stage: "in-force",
        direction: locale == "ar" ? "rtl" : "ltr",
      ),
      metadata: metadata,
    )
  end

  def graph(nodes)
    collection::Graph.new(nodes: nodes)
  end

  def locale_derive(required_locales: %w[en fr])
    [
      {
        "name" => "locale-variant-routing",
        "parameters" => {
          "required_locales" => required_locales,
          "policy" => {
            "route_template" => "{identity}/{locale}.html",
            "symbolic_route_template" => "{identity}/{locale}/{selector}.html",
            "hreflang_field" => "locale",
            "x_default" => "en",
            "default_locale" => "en",
          },
        },
      },
    ]
  end

  def projection(name: "site-pages", select_kinds: %w[section],
                 emit_kinds: %w[site-spa], derives: locale_derive,
                 parameters: nil)
    data = {
      "name" => name,
      "select" => {
        "predicates" => [
          { "field" => "kind", "operator" => "in", "values" => select_kinds },
        ],
      },
      "derive" => derives,
      "emit" => emit_kinds.map do |kind|
        { "kind" => kind, "destination" => "_site",
          "path_template" => "{slug}.html" }
      end,
    }
    data["parameters"] = parameters if parameters
    data
  end

  def configuration(projections, variants: nil, parameters: nil)
    data = {
      "schema_version" => "1",
      "collection" => "demo",
      "edition" => "4.10.0",
      "projections" => projections,
    }
    data["variants"] = variants if variants
    data["parameters"] = parameters if parameters
    data
  end

  def bridge(path, graph, kind: "site-spa")
    described_class.new(configuration_path: path, graph: graph, kind: kind)
  end

  let(:multilingual_graph) do
    graph(%w[en fr ar].map do |locale|
      node(id: "section-100-#{locale}", kind: "section",
           canonical: "urn:demo#section:100", locale: locale,
           anchor: "s-100", title: "Section 100")
    end)
  end

  it "evaluates the locale-variant projection into builder options" do
    path = write_config(configuration([projection]))
    result = bridge(path, multilingual_graph)
    options = result.builder_options

    expect(result.diagnostics).to eq([])
    expect(options.keys).to contain_exactly(:locale_variants, :entry_derived)

    view = options[:locale_variants]
    expect(view["parity"]).to include("green" => true)
    group = view["parity"]["groups"].first
    expect(group["identity"]).to eq("urn:demo#section:100")
    expect(group["anchor"]).to eq("s-100")
    expect(group["locales"]).to eq(%w[ar en fr])
    expect(view["routing"]["valid"]).to be(true)
    expect(view["routing"]["routes"].map { |route| route["locale"] })
      .to contain_exactly("en", "fr", "ar")
    expect(view["routing"]["selectors"].map { |item| item["selector"] }.uniq)
      .to eq(["latest"])

    derived = options[:entry_derived]
    expect(derived.keys).to contain_exactly(
      "section-100-en", "section-100-fr", "section-100-ar",
    )
    english = derived["section-100-en"]
    expect(english["hreflang"]).to eq("en")
    expect(english["html_dir"]).to eq("ltr")
    expect(english["writing_mode"]).to eq("horizontal-tb")
    expect(english["variant_route"]["locale"]).to eq("en")
    expect(english["alternates"].map { |item| item["hreflang"] })
      .to contain_exactly("en", "fr", "ar", "x-default")
    arabic = derived["section-100-ar"]
    expect(arabic["html_dir"]).to eq("rtl")
    expect(arabic["variant_route"]["direction"]).to eq("rtl")
  end

  it "binds the configuration variants to the projection's variant parameters" do
    nodes = [
      node(id: "section-410-en", kind: "section",
           canonical: "urn:demo#section:410", locale: "en",
           edition: "4.10.0", anchor: "s-410"),
      node(id: "section-49-en", kind: "section",
           canonical: "urn:demo#section:49", locale: "en",
           edition: "4.9.0", anchor: "s-49"),
    ]
    config = configuration(
      [projection(derives: locale_derive(required_locales: %w[en]),
                  parameters: [{ "name" => "edition", "type" => "variant" }])],
      variants: { "edition" => "4.10.0" },
      parameters: [{ "name" => "edition", "default" => "4.10.0" }],
    )
    path = write_config(config)
    options = bridge(path, graph(nodes)).builder_options

    expect(options[:entry_derived].keys)
      .to contain_exactly("section-410-en", "urn:demo#section:410")
    expect(options[:entry_derived]["section-410-en"]["hreflang"]).to eq("en")
    expect(options[:locale_variants]["routing"]["routes"].map { |r| r["edition"] })
      .to eq(["4.10.0"])
  end

  it "selects the site projection by the requested output kind" do
    nodes = [
      node(id: "section-100-en", kind: "section",
           canonical: "urn:demo#section:100", locale: "en", anchor: "s-100"),
      node(id: "annex-a-en", kind: "annex",
           canonical: "urn:demo#annex:a", locale: "en", anchor: "a"),
    ]
    config = configuration([
      projection(derives: locale_derive(required_locales: %w[en])),
      projection(name: "edition-pdf", select_kinds: %w[annex],
                  emit_kinds: %w[pdf],
                  derives: locale_derive(required_locales: %w[en])),
    ])
    path = write_config(config)
    built_graph = graph(nodes)

    site = bridge(path, built_graph, kind: "site-spa").builder_options
    expect(site[:entry_derived].keys)
      .to contain_exactly("section-100-en", "urn:demo#section:100")
    expect(site[:locale_variants]["routing"]["routes"].map { |r| r["identity"] })
      .to eq(["urn:demo#section:100"])

    pdf = bridge(path, built_graph, kind: "pdf").builder_options
    expect(pdf[:entry_derived].keys)
      .to contain_exactly("annex-a-en", "urn:demo#annex:a")

    all = bridge(path, built_graph, kind: nil).builder_options
    expect(all[:entry_derived].keys).to contain_exactly(
      "section-100-en", "urn:demo#section:100",
      "annex-a-en", "urn:demo#annex:a",
    )
  end

  it "falls back to the node id anchor on collection graph nodes without one" do
    built = graph([
      node(id: "publication-en", kind: "publication",
           canonical: "urn:demo:publication", locale: "en", anchor: nil),
    ])
    config = configuration([
      projection(select_kinds: %w[publication],
                 derives: locale_derive(required_locales: %w[en])),
    ])
    path = write_config(config)
    result = bridge(path, built)
    options = result.builder_options

    expect(result.diagnostics).to eq([])
    expect(options[:entry_derived]["publication-en"]["hreflang"]).to eq("en")
    expect(options[:locale_variants]["parity"]).to include("green" => true)
    expect(options[:locale_variants]["parity"]["groups"].first["anchor"])
      .to eq("publication-en")
  end

  it "contributes nothing when the configuration declares no locale-variant projection" do
    plain = {
      "name" => "plain-site",
      "select" => {
        "predicates" => [
          { "field" => "kind", "operator" => "in", "values" => %w[section] },
        ],
      },
      "emit" => [
        { "kind" => "site-spa", "destination" => "_site",
          "path_template" => "{slug}.html" },
      ],
    }
    path = write_config(configuration([plain]))
    result = bridge(path, multilingual_graph)

    expect(result.builder_options).to eq({})
    expect(result.diagnostics).to eq([])
  end

  it "skips an invalid projection and reports its diagnostics" do
    mismatched = graph(%w[en fr].map do |locale|
      node(id: "section-100-#{locale}", kind: "section",
           canonical: "urn:demo#section:100", locale: locale,
           anchor: "s-100-#{locale}", title: "Section 100")
    end)
    path = write_config(configuration([projection]))
    result = bridge(path, mismatched)
    options = result.builder_options

    expect(options).to eq({})
    expect(result.diagnostics.map(&:code))
      .to include("mxg:locale/anchor-mismatch")
  end

  it "contributes nothing for an unreadable or malformed configuration" do
    missing = described_class.new(
      configuration_path: File.join(@dir, "missing.json"),
      graph: multilingual_graph, kind: "site-spa",
    )
    expect(missing.builder_options).to eq({})

    malformed = write_config("{\"projections\": [", name: "broken.json")
    broken = described_class.new(
      configuration_path: malformed, graph: multilingual_graph,
      kind: "site-spa",
    )
    expect(broken.builder_options).to eq({})
  end
end
