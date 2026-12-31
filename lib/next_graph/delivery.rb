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
  module Delivery
    # the delivery gate failed (a manifest violation, a broken link or a
    # page-inventory drift)
    class Error < GraphError
      DEFAULT_CODE = "mxg:delivery/error"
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
  end
end
