# frozen_string_literal: true

module NextGraph
  # Delivery verification and expectations gates (#72) — the SRL, SMOL and
  # part2 delivery contract of the ISO 10303 corpus, ported from Suma's
  # `delivery verify`:
  #
  #   Delivery::Expectations   the YAML threshold manifest (sections_min,
  #                            index_pages, broken_links_max, diagnostics_max
  #                            category => rule => max rows, page-shape
  #                            maxima, hotspot floor/cap, …)
  #   Delivery::SiteVerifier   the site walk: cross-file links, fragments,
  #                            intra-file fragments, svgmap hotspots, the
  #                            diagnostic census (.err.html category + rule),
  #                            site inventory, page-shape census (build-dir
  #                            paths, incomplete listings, unpublished schema
  #                            remarks, asciidoc leaks, keyed remarks) and
  #                            the per-page img/link inventory
  #   Delivery::DiagnosticCensus   the .err.html category/rule row census
  #   Delivery::PageInventory  the per-page inventory baseline ratchet
  #   Delivery::Verifier       the gate: the verifier's report against the
  #                            expectations manifest and baseline, as typed
  #                            GraphDiagnostic findings
  #   Delivery::PublishedArtifact  an already-published site (directory or
  #                            zip) verified without rebuilding the corpus
  #                            (`verify-published`)
  #
  # The SRL delivery stitcher parity (#71): `Plan` (plan.json), `Pack`
  # (per-part bundle.json + site/), `Stitcher` (merge bundles, rewrite
  # cross-document erefs, synthesize the merged-site artifacts, inject
  # invariants), `CrossPageFragments` (resolve-fragments),
  # `SvgmapBinder` (bind-svgmaps), `FrameNav` (frame-nav) and `Publisher`
  # (publish to wg12-ci).
  module Delivery
    # the delivery gate failed (a manifest violation, a broken link or a
    # page-inventory drift)
    class Error < GraphError
      DEFAULT_CODE = "mxg:delivery/error"
    end

    # The JSON value-map that keeps empty collections and maps in the
    # serialized delivery reports: the report contracts list every key.
    EMPTY = { to: { empty: :empty } }.freeze

    # Pretty-print a lutaml model's JSON through the model framework's own
    # serialization (never a hand-written serializer).
    module PrettyJson
      def render_json
        JSON.pretty_generate(JSON.parse(to_json))
      end
    end

    autoload :Expectations,       "next_graph/delivery/expectations"
    autoload :VerifyReport,       "next_graph/delivery/verify_report"
    autoload :BrokenLink,         "next_graph/delivery/verify_report"
    autoload :BrokenFragment,     "next_graph/delivery/verify_report"
    autoload :BrokenIntraFragment, "next_graph/delivery/verify_report"
    autoload :BrokenHotspot,      "next_graph/delivery/verify_report"
    autoload :Inventory,          "next_graph/delivery/verify_report"
    autoload :DiagnosticCensus,   "next_graph/delivery/diagnostic_census"
    autoload :PageInventory,      "next_graph/delivery/page_inventory"
    autoload :SiteVerifier,       "next_graph/delivery/site_verifier"
    autoload :Verifier,           "next_graph/delivery/verifier"
    autoload :Outcome,            "next_graph/delivery/verifier"
    autoload :PublishedArtifact,  "next_graph/delivery/published_artifact"
    autoload :Plan,               "next_graph/delivery/plan"
    autoload :PlanDocument,       "next_graph/delivery/plan"
    autoload :PlanPart,           "next_graph/delivery/plan"
    autoload :PartIdentity,       "next_graph/delivery/plan"
    autoload :Bundle,             "next_graph/delivery/bundle"
    autoload :UnresolvedXref,     "next_graph/delivery/bundle"
    autoload :Pack,               "next_graph/delivery/pack"
    autoload :CrossPageFragments, "next_graph/delivery/cross_page_fragments"
    autoload :SvgmapBinder,       "next_graph/delivery/svgmap_binder"
    autoload :FrameNav,           "next_graph/delivery/frame_nav"
    autoload :Stitcher,           "next_graph/delivery/stitcher"
    autoload :StitchResult,       "next_graph/delivery/stitcher"
    autoload :BuildInfo,          "next_graph/delivery/stitch_models"
    autoload :StitchSummary,      "next_graph/delivery/stitch_models"
    autoload :BrokenXrefs,        "next_graph/delivery/stitch_models"
    autoload :BrokenXrefEntry,    "next_graph/delivery/stitch_models"
    autoload :XrefRewriteTable,   "next_graph/delivery/stitch_models"
    autoload :XrefRewriteEntry,   "next_graph/delivery/stitch_models"
    autoload :ReorganizationLog,  "next_graph/delivery/stitch_models"
    autoload :ReorganizationEntry, "next_graph/delivery/stitch_models"
    autoload :Publisher,          "next_graph/delivery/publisher"
  end
end
