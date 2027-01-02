# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::Projection::LocaleVariants::LocaleParityEvaluator do
  def variant(**attributes)
    NextGraph::Projection::LocaleVariants::LocaleVariant.new(**attributes)
  end

  def capability(**attributes)
    NextGraph::Projection::LocaleVariants::RenderCapability.new(**attributes)
  end

  def capabilities(profiles)
    NextGraph::Projection::LocaleVariants::RenderCapabilities.new(
      profiles: profiles,
    )
  end

  def policy(**attributes)
    NextGraph::Projection::LocaleVariants::RoutingPolicy.new(**attributes)
  end

  def parity_policy(**attributes)
    NextGraph::Projection::LocaleVariants::ParityPolicy.new(**attributes)
  end

  def locale_variant(locale, profile: "default", identity: "s4-section-100",
                     anchor: "s4-section-100", node_id: nil, **rest)
    variant(
      identity: identity, node_id: node_id || "#{identity}-#{locale}",
      address: "anchor:#{anchor}", title: "Section 100",
      locale: locale, language: locale, script: "Latn",
      direction: "ltr", anchor: anchor, profile: profile,
      **rest,
    )
  end

  def trilingual
    %w[en fr es].map { |locale| locale_variant(locale) }
  end

  def codes(result)
    result.diagnostics.map(&:code)
  end

  describe "lutaml-model declarations" do
    it "round-trips locale variants, policies and capabilities" do
      original =
        NextGraph::Projection::LocaleVariants::LocaleVariant.from_hash(
          "identity" => "s4-section-100",
          "node_id" => "s4-section-100-en",
          "address" => "anchor:s4-section-100",
          "title" => "Section 100",
          "locale" => "en",
          "language" => "en",
          "script" => "Latn",
          "direction" => "ltr",
          "vertical_layout" => false,
          "edition" => "4.10.0",
          "prerelease" => false,
          "anchor" => "s4-section-100",
          "profile" => "default",
        )
      restored =
        NextGraph::Projection::LocaleVariants::LocaleVariant.from_hash(
          original.to_hash,
        )
      expect(restored.to_hash).to eq(original.to_hash)
      expect(restored.locale).to eq("en")

      routing = NextGraph::Projection::LocaleVariants::RoutingPolicy.from_hash(
        "route_template" => "{identity}/{locale}.html",
        "hreflang_field" => "language",
        "include_script" => true,
        "latest_segment" => "latest",
        "prerelease_segment" => "latest-prerelease",
      )
      expect(routing.validation_errors).to be_empty
      expect(NextGraph::Projection::LocaleVariants::RoutingPolicy.from_hash(
        routing.to_hash,
      ).to_hash).to eq(routing.to_hash)

      render = NextGraph::Projection::LocaleVariants::RenderCapability.from_hash(
        "profile" => "rtl",
        "bidi" => true,
        "semantic_punctuation" => true,
        "directions" => %w[ltr rtl],
      )
      expect(render.validation_errors).to be_empty
      expect(render.directions).to eq(%w[ltr rtl])
    end
  end

  describe "locale parity" do
    it "is green for one identity addressed in en/fr/es with identical anchors" do
      report = described_class.call(
        variants: trilingual,
        policy: parity_policy(required_locales: %w[en fr es]),
      )
      expect(report).to be_valid
      expect(report).to be_complete
      expect(report).to be_green
      expect(report.groups.size).to eq(1)
      group = report.group("s4-section-100")
      expect(group.anchor).to eq("s4-section-100")
      expect(group.locales).to eq(%w[en es fr])
      expect(group.missing_locales).to be_empty
      expect(group.complete).to be(true)
      expect(group.node_ids.size).to eq(3)
    end

    it "reports missing required locales" do
      report = described_class.call(
        variants: trilingual.first(2),
        policy: parity_policy(required_locales: %w[en fr es]),
      )
      expect(report).not_to be_valid
      expect(report).not_to be_green
      expect(codes(report)).to include("mxg:locale/parity-missing-locale")
      group = report.group("s4-section-100")
      expect(group.missing_locales).to eq(["es"])
      expect(group.complete).to be(false)
    end

    it "reports different anchors on the same identity" do
      variants = trilingual
      variants[1].anchor = "s4-section-100-fr"
      report = described_class.call(
        variants: variants,
        policy: parity_policy(required_locales: %w[en fr es]),
      )
      expect(report).not_to be_valid
      expect(codes(report)).to include("mxg:locale/anchor-mismatch")
    end

    it "reports an anchor shared by different identities" do
      variants = trilingual + [
        locale_variant("de", identity: "s4-section-200",
                       anchor: "s4-section-100"),
      ]
      report = described_class.call(variants: variants)
      expect(report).not_to be_valid
      expect(codes(report)).to include("mxg:locale/anchor-collision")
    end

    it "reports duplicate variants and missing anchors" do
      duplicated = trilingual + [locale_variant("en")]
      report = described_class.call(variants: duplicated)
      expect(report).not_to be_valid
      expect(codes(report)).to include("mxg:locale/duplicate-variant")

      missing_anchor = locale_variant("en")
      missing_anchor.anchor = ""
      report = described_class.call(variants: [missing_anchor])
      expect(report).not_to be_valid
      expect(codes(report)).to include("mxg:locale/invalid-variant")
    end

    it "extracts locale variants from node contracts" do
      contracts = %w[en fr es].map do |locale|
        NextGraph::NodeContract.new(
          id: "s4-section-100-#{locale}", kind: "section",
          family: "document", address: "urn:s4#section-100",
          title: "Section 100",
          variants: {
            "locale" => locale, "language" => locale, "script" => "Latn",
            "direction" => "ltr", "edition" => "4.10.0",
          },
          attributes: {
            "canonical" => "urn:s4#section-100",
            "anchor" => "s4-section-100",
            "render_profile" => "default",
          },
        )
      end

      extracted = NextGraph::Projection::LocaleVariants.extract(contracts)
      expect(extracted.map(&:locale)).to contain_exactly("en", "fr", "es")
      expect(extracted.map(&:identity).uniq).to eq(["urn:s4#section-100"])
      expect(extracted.map(&:anchor).uniq).to eq(["s4-section-100"])
      expect(extracted.map(&:profile).uniq).to eq(["default"])

      report = described_class.call(
        nodes: contracts,
        policy: parity_policy(required_locales: %w[en fr es]),
      )
      expect(report).to be_green

      # one node addressed in two locale variants with identical anchors
      two = described_class.call(
        nodes: contracts.first(2),
        policy: parity_policy(required_locales: %w[en fr]),
      )
      expect(two).to be_green
      expect(two.group("urn:s4#section-100").locales).to eq(%w[en fr])
    end

    it "falls back to the node id anchor on collection graph nodes without authored anchors" do
      collection = Metanorma::Document::Collection
      graph = collection::Graph.new(nodes: [
        collection::InformationNode.new(
          id: "s4-part-a-en", kind: "part", title: "Part A",
          identity: collection::Identity.new(
            canonical: "urn:collection:s4#part:a", aliases: [],
            content_hash: "hash-part-a",
          ),
          variant: collection::Variant.new(
            edition: "4.10.0", locale: "en", language: "en",
            script: "Latn", stage: "in-force", direction: "ltr",
          ),
          metadata: {},
        ),
      ])
      nodes = graph.nodes.map do |node|
        NextGraph::Projection::Node.new(node, graph: graph)
      end
      extracted = NextGraph::Projection::LocaleVariants::Extractor
                  .from_nodes(nodes)
      expect(extracted.map(&:anchor)).to eq(["s4-part-a-en"])
      expect(extracted.flat_map(&:validation_errors)).to be_empty

      report = described_class.call(
        nodes: nodes,
        policy: parity_policy(required_locales: %w[en]),
      )
      expect(report).to be_green
      expect(report.group("urn:collection:s4#part:a").anchor)
        .to eq("s4-part-a-en")
    end
  end

  describe "script/direction render capabilities" do
    def bidi_vertical_variants
      [
        locale_variant("en", profile: "default"),
        variant(
          identity: "s4-section-100", node_id: "s4-section-100-ar",
          address: "anchor:s4-section-100-ar", title: "القسم 100",
          locale: "ar", language: "ar", script: "Arab", direction: "rtl",
          anchor: "s4-section-100", profile: "rtl",
        ),
        variant(
          identity: "s4-section-100", node_id: "s4-section-100-mn",
          address: "anchor:s4-section-100-mn", title: "Section 100 mn",
          locale: "mn", language: "mn", script: "Mong", direction: "ttb",
          vertical_layout: true, anchor: "s4-section-100",
          profile: "vertical",
        ),
      ]
    end

    def declared_capabilities
      capabilities([
        capability(profile: "default", directions: ["ltr"]),
        capability(
          profile: "rtl", bidi: true, semantic_punctuation: true,
          directions: %w[ltr rtl], scripts: ["Arab"],
        ),
        capability(
          profile: "vertical", vertical_layout: true,
          semantic_punctuation: true, directions: %w[ltr ttb], scripts: ["Mong"],
        ),
      ])
    end

    it "renders a bidi/vertical fixture with its declared capabilities" do
      checker = NextGraph::Projection::LocaleVariants::CapabilityChecker
      report = checker.call(
        variants: bidi_vertical_variants,
        capabilities: declared_capabilities,
      )
      expect(report).to be_valid

      english = report.check("s4-section-100", "en")
      expect(english).to be_supported
      expect(english.html_dir).to eq("ltr")
      expect(english.writing_mode).to eq("horizontal-tb")
      expect(english.bidi_required).to be(false)
      expect(english.vertical_required).to be(false)

      arabic = report.check("s4-section-100", "ar")
      expect(arabic).to be_supported
      expect(arabic.html_dir).to eq("rtl")
      expect(arabic.writing_mode).to eq("horizontal-tb")
      expect(arabic.bidi_required).to be(true)
      expect(arabic.semantic_punctuation_required).to be(true)
      expect(arabic.missing_capabilities).to be_empty

      mongolian = report.check("s4-section-100", "mn")
      expect(mongolian).to be_supported
      expect(mongolian.html_dir).to eq("ltr")
      expect(mongolian.writing_mode).to eq("vertical-rl")
      expect(mongolian.vertical_required).to be(true)
      expect(mongolian.semantic_punctuation_required).to be(true)
    end

    it "reports missing render capabilities per profile" do
      checker = NextGraph::Projection::LocaleVariants::CapabilityChecker
      variants = bidi_vertical_variants
      variants[1].profile = "default"
      variants[2].profile = "default"
      variants << locale_variant("de", profile: "missing")
      report = checker.call(
        variants: variants,
        capabilities: declared_capabilities,
      )
      expect(report).not_to be_valid
      codes = report.diagnostics.map(&:code)
      expect(codes).to include("mxg:locale/capability-direction")
      expect(codes).to include("mxg:locale/capability-bidi")
      expect(codes).to include("mxg:locale/capability-vertical")
      expect(codes).to include("mxg:locale/capability-punctuation")
      expect(codes).to include("mxg:locale/missing-render-profile")

      arabic = report.check("s4-section-100", "ar")
      expect(arabic).not_to be_supported
      expect(arabic.missing_capabilities)
        .to include("direction:rtl", "bidi", "semantic_punctuation")

      mongolian = report.check("s4-section-100", "mn")
      expect(mongolian).not_to be_supported
      expect(mongolian.missing_capabilities)
        .to include("direction:ttb", "vertical_layout", "semantic_punctuation")

      german = report.check("s4-section-100", "de")
      expect(german.missing_capabilities).to eq(["profile"])
    end

    it "reports an invalid capability declaration" do
      report = NextGraph::Projection::LocaleVariants::CapabilityChecker.call(
        variants: [locale_variant("en")],
        capabilities: [capability(profile: "default", directions: ["north"])],
      )
      expect(report).not_to be_valid
      expect(report.diagnostics.map(&:code))
        .to include("mxg:locale/invalid-capability")
    end
  end

  describe "variant routing" do
    def editioned_variants
      [
        locale_variant("en", edition: "4.10.0"),
        locale_variant("fr", edition: "4.10.0"),
        locale_variant("es", edition: "4.10.0"),
        locale_variant("en", edition: "4.11.0", prerelease: true,
                             node_id: "s4-section-100-en-pre"),
      ]
    end

    def routing_policy(**overrides)
      policy(
        route_template: "{identity}/{locale}/{edition}.html",
        symbolic_route_template: "{identity}/{locale}/{selector}.html",
        hreflang_field: "locale",
        x_default: "en",
        latest_segment: "latest",
        prerelease_segment: "latest-prerelease",
        default_locale: "en",
        **overrides,
      )
    end

    it "derives per-variant routes, hreflang and alternates" do
      router = NextGraph::Projection::LocaleVariants::VariantRouter
      result = router.call(
        variants: editioned_variants, policy: routing_policy,
      )
      expect(result).to be_valid
      expect(result.routes.size).to eq(4)

      english = result.route_for("s4-section-100", "en", edition: "4.10.0")
      expect(english.path).to eq("s4-section-100/en/4-10-0.html")
      expect(english.hreflang).to eq("en")
      expect(english.canonical).to be(true)
      expect(english.alternates.map(&:hreflang))
        .to eq(%w[en es fr x-default])
      expect(english.alternates.find { |a| a.hreflang == "x-default" }.path)
        .to eq("s4-section-100/en/4-10-0.html")

      french = result.route_for("s4-section-100", "fr", edition: "4.10.0")
      expect(french.path).to eq("s4-section-100/fr/4-10-0.html")
      expect(french.canonical).to be(false)
      expect(french.alternates.map(&:hreflang))
        .to eq(%w[en es fr x-default])

      prerelease = result.route_for("s4-section-100", "en", edition: "4.11.0")
      expect(prerelease.path).to eq("s4-section-100/en/4-11-0.html")
      expect(prerelease.prerelease).to be(true)
      expect(prerelease.alternates).to be_empty
    end

    it "routes symbolic latest and latest-prerelease selectors" do
      router = NextGraph::Projection::LocaleVariants::VariantRouter
      result = router.call(
        variants: editioned_variants, policy: routing_policy,
      )
      expect(result).to be_valid

      latest_en = result.symbolic_route("s4-section-100", "latest",
                                        locale: "en")
      expect(latest_en.segment).to eq("latest")
      expect(latest_en.edition).to eq("4.10.0")
      expect(latest_en.path).to eq("s4-section-100/en/latest.html")
      expect(latest_en.target_path)
        .to eq("s4-section-100/en/4-10-0.html")
      expect(latest_en.prerelease).to be(false)

      prerelease_en = result.symbolic_route(
        "s4-section-100", "latest-prerelease", locale: "en",
      )
      expect(prerelease_en.segment).to eq("latest-prerelease")
      expect(prerelease_en.edition).to eq("4.11.0")
      expect(prerelease_en.path)
        .to eq("s4-section-100/en/latest-prerelease.html")
      expect(prerelease_en.target_path)
        .to eq("s4-section-100/en/4-11-0.html")
      expect(prerelease_en.prerelease).to be(true)

      latest_fr = result.symbolic_route("s4-section-100", "latest",
                                        locale: "fr")
      expect(latest_fr.edition).to eq("4.10.0")
      expect(result.symbolic_route("s4-section-100", "latest-prerelease",
                                   locale: "fr")).to be_nil
      expect(result.selectors.size).to eq(4)
    end

    it "supports custom segments and script-qualified hreflang" do
      router = NextGraph::Projection::LocaleVariants::VariantRouter
      variants = [
        variant(
          identity: "s4-section-100", node_id: "ar",
          address: "anchor:ar", title: "Arabic", locale: "ar",
          language: "ar", script: "Arab", direction: "rtl",
          anchor: "s4-section-100", profile: "rtl", edition: "4.10.0",
        ),
      ]
      result = router.call(
        variants: variants,
        policy: policy(
          route_template: "{identity}/{locale}/{script}.html",
          symbolic_route_template: "{identity}/{locale}/{selector}.html",
          hreflang_field: "language",
          include_script: true,
          latest_segment: "current",
          prerelease_segment: "next",
        ),
      )
      expect(result).to be_valid
      route = result.route_for("s4-section-100", "ar")
      expect(route.path).to eq("s4-section-100/ar/arab.html")
      expect(route.hreflang).to eq("ar-Arab")
      selector = result.symbolic_route("s4-section-100", "latest",
                                       locale: "ar")
      expect(selector.segment).to eq("current")
      expect(selector.path).to eq("s4-section-100/ar/current.html")
    end

    it "reports route collisions and invalid policies" do
      router = NextGraph::Projection::LocaleVariants::VariantRouter
      collision = router.call(
        variants: editioned_variants.first(3),
        policy: routing_policy(route_template: "{identity}/{edition}.html"),
      )
      expect(collision).not_to be_valid
      expect(collision.diagnostics.map(&:code))
        .to include("mxg:locale/route-collision")

      invalid_policy = router.call(
        variants: editioned_variants,
        policy: policy(route_template: "{identity}/{nope}.html"),
      )
      expect(invalid_policy).not_to be_valid
      expect(invalid_policy.diagnostics.map(&:code))
        .to include("mxg:locale/invalid-routing-policy")
    end

    it "routes variants extracted from node contracts" do
      contracts = %w[en fr].map do |locale|
        NextGraph::NodeContract.new(
          id: "s4-section-100-#{locale}", kind: "section",
          family: "document", address: "urn:s4#section-100",
          title: "Section 100",
          variants: {
            "locale" => locale, "language" => locale, "script" => "Latn",
            "direction" => "ltr", "edition" => "4.10.0",
          },
          attributes: {
            "canonical" => "s4-section-100",
            "anchor" => "s4-section-100",
            "render_profile" => "default",
          },
        )
      end
      router = NextGraph::Projection::LocaleVariants::VariantRouter
      result = router.call(
        nodes: contracts,
        policy: policy(
          route_template: "{identity}/{locale}.html",
          symbolic_route_template: "{identity}/{locale}/{selector}.html",
        ),
      )
      expect(result).to be_valid
      expect(result.routes.map(&:path))
        .to contain_exactly("s4-section-100/en.html",
                            "s4-section-100/fr.html")
      expect(result.route_for("s4-section-100", "en").hreflang).to eq("en")
      expect(result.route_for("s4-section-100", "en").alternates.map(&:hreflang))
        .to eq(%w[en fr])
    end

    it "reports deterministic routing results" do
      router = NextGraph::Projection::LocaleVariants::VariantRouter
      first = router.call(variants: editioned_variants,
                          policy: routing_policy).to_report
      second = router.call(variants: editioned_variants,
                           policy: routing_policy).to_report
      expect(first).to eq(second)
    end
  end
end
