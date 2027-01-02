# frozen_string_literal: true

require "spec_helper"
require "metanorma/document"

RSpec.describe NextGraph::AliasRedirects do
  let(:collection) { Metanorma::Document::Collection }
  let(:site_model) { Metanorma::Document::SiteModel }

  def node(id, aliases: [], title: nil)
    collection::InformationNode.new(
      id: id, kind: "document", title: title || id,
      identity: collection::Identity.new(
        canonical: "urn:demo:#{id}", aliases: aliases,
        content_hash: "sha256:#{id}"
      ),
      variant: collection::Variant.new(
        edition: "1", locale: "en", language: "en", script: "Latn",
        stage: "in-force"
      ),
    )
  end

  def configuration(site: true, layout_template: "{slug}.html", policy: nil)
    settings = if site
                 routing = policy ? collection::RoutingPolicy.new(**policy) : nil
                 collection::SiteSettings.new(
                   base_url: "https://example.test/demo",
                   routing_policy: routing,
                   redirects: [
                     collection::Redirect.new(
                       from: "/old.html", to: "/document-4-en.html"
                     ),
                   ],
                 )
               end
    collection::RenderingConfiguration.new(
      schema_version: "1", collection: "demo", edition: "1",
      views: [
        collection::View.new(
          name: "site-pages",
          query: collection::NodeQuery.new(kind: "document")
        ),
      ],
      layouts: [
        collection::OutputLayout.new(
          name: "site-routes", strategy: "one-entry-per-route",
          path_template: layout_template
        ),
      ],
      outputs: [
        collection::OutputConfig.new(
          name: "site_spa", kind: "site-spa", view: "site-pages",
          layout: "site-routes", destination: "_site"
        ),
      ],
      site: settings,
    )
  end

  def site_model_for(graph, config)
    site_model.build(
      graph: graph, view: config.view("site-pages"),
      layout: config.layout("site-routes"), site: config.site,
      collection: "demo", edition: "1",
    )
  end

  it "derives sibling redirects from node aliases and merges them into the site settings" do
    graph = collection::Graph.new(
      nodes: [
        node("document-4-en",
             aliases: ["ISO 32000-2", "DEMO-001", "  "]),
        node("other-doc", aliases: ["document-4-en"]),
        node("third-doc", aliases: ["ISO 32000-2"]),
      ],
    )
    config = configuration

    NextGraph::AliasRedirects.new(graph: graph, configuration: config).apply!

    redirects = config.site.redirects.map do |item|
      [item.from, item.to, item.status]
    end
    expect(redirects).to include(
      ["/old.html", "/document-4-en.html", 301],
      ["/iso-32000-2.html", "/document-4-en.html", 301],
      ["/demo-001.html", "/document-4-en.html", 301],
    )
    # an alias whose slug collides with another node's route is skipped,
    # and the second claimant of an alias does not derive a redirect
    expect(redirects.map(&:first).tally.values).to all(eq(1))
    expect(redirects.size).to eq(3)

    model = site_model_for(graph, config)
    expect(model.error_codes).not_to include(
      "unresolved_redirect_target", "redirect_route_collision", "redirect_loop"
    )
    route = model.routes.find { |item| item.path == "/document-4-en.html" }
    expect(route.aliases).to include(
      "/iso-32000-2.html", "/demo-001.html", "/old.html"
    )
    derivations = model.redirects.map { |item| [item.from, item.to] }
    expect(derivations).to include(
      ["/iso-32000-2.html", "/document-4-en.html"],
      ["/demo-001.html", "/document-4-en.html"],
    )
  end

  it "keeps root-absolute aliases and follows the routing style" do
    graph = collection::Graph.new(
      nodes: [node("document-4-en",
                   aliases: ["ISO 32000-2", "/legacy/iso-32000-2.html"])],
    )

    drop = configuration(policy: { html_extension_style: "drop" })
    NextGraph::AliasRedirects.new(graph: graph, configuration: drop).apply!
    expect(drop.site.redirects.map { |item| [item.from, item.to] })
      .to include(
        ["/iso-32000-2", "/document-4-en"],
        ["/legacy/iso-32000-2.html", "/document-4-en"],
      )

    indexify = configuration(policy: { html_extension_style: "indexify" })
    NextGraph::AliasRedirects.new(graph: graph, configuration: indexify).apply!
    expect(indexify.site.redirects.map { |item| [item.from, item.to] })
      .to include(
        ["/iso-32000-2/", "/document-4-en/"],
        ["/legacy/iso-32000-2.html", "/document-4-en/"],
      )

    model = site_model_for(graph, indexify)
    route = model.routes.find { |item| item.path == "/document-4-en/" }
    expect(route.aliases).to include("/iso-32000-2/")
  end

  it "creates the site block when the configuration has none" do
    graph = collection::Graph.new(
      nodes: [node("document-4-en", aliases: ["ISO 32000-2"])],
    )
    config = configuration(site: false)

    NextGraph::AliasRedirects.new(graph: graph, configuration: config).apply!

    expect(config.site).to be_a(collection::SiteSettings)
    expect(config.site.redirects.map { |item| [item.from, item.to] })
      .to eq([["/iso-32000-2.html", "/document-4-en.html"]])
  end
end
