# frozen_string_literal: true

require "json"
require "lutaml/model"

module NextGraph
  module Delivery
    # A cross-file href whose target file does not exist on the site.
    class BrokenLink < Lutaml::Model::Serializable
      attribute :source, :string
      attribute :href, :string

      key_value do
        map "source", to: :source
        map "href", to: :href
      end
    end

    # A cross-file href fragment whose target file exists but the anchor
    # is missing from it.
    class BrokenFragment < Lutaml::Model::Serializable
      attribute :source, :string
      attribute :href, :string
      attribute :fragment, :string
      attribute :target_file, :string

      key_value do
        map "source", to: :source
        map "href", to: :href
        map "fragment", to: :fragment
        map "target_file", to: :target_file
      end
    end

    # An intra-file fragment href whose anchor is absent from the page
    # (reported, never failing).
    class BrokenIntraFragment < Lutaml::Model::Serializable
      attribute :source, :string
      attribute :fragment, :string

      key_value do
        map "source", to: :source
        map "fragment", to: :fragment
      end
    end

    # A dead svgmap hotspot (an SVG-internal anchor whose target does not
    # resolve).
    class BrokenHotspot < Lutaml::Model::Serializable
      attribute :source, :string
      attribute :href, :string

      key_value do
        map "source", to: :source
        map "href", to: :href
      end
    end

    # The stitched site's shape: the counts the delivery contract is
    # stated against (section pages, index pages, schema attachments,
    # schema doc pages).
    class Inventory < Lutaml::Model::Serializable
      attribute :sections, :integer
      attribute :index_pages, :integer
      attribute :schema_attachments, :integer
      attribute :schema_docs, :integer

      key_value do
        map "sections", to: :sections
        map "index_pages", to: :index_pages
        map "schema_attachments", to: :schema_attachments
        map "schema_docs", to: :schema_docs
      end
    end

    # The site verification report — a faithful port of the Suma
    # `delivery verify` JSON report: the link and fragment census, the
    # svgmap hotspot census, the inventory, the site-shape census
    # (build-directory paths, incomplete listings, unpublished schema
    # remarks, asciidoc leaks, keyed remarks), the per-page img/link
    # inventory and the diagnostic-row census (category => rule => rows).
    #
    # Every attribute is always present in the serialized report (empty
    # collections and maps included): the mapping keeps empty values so
    # the JSON document is the stable report contract the expectations
    # manifests are stated against.
    class VerifyReport < Lutaml::Model::Serializable
      EMPTY = { to: { empty: :empty } }.freeze

      attribute :total_links, :integer
      attribute :resolved_links, :integer
      attribute :broken_links, BrokenLink, collection: true
      attribute :total_fragments, :integer
      attribute :resolved_fragments, :integer
      attribute :broken_fragments, BrokenFragment, collection: true
      attribute :cross_document_links, :integer
      attribute :total_intra_fragments, :integer
      attribute :resolved_intra_fragments, :integer
      attribute :broken_intra_fragments, BrokenIntraFragment, collection: true
      attribute :hotspots, :integer
      attribute :hotspots_broken, BrokenHotspot, collection: true
      attribute :missing_express_pages, :string, collection: true
      attribute :build_dir_pages, :string, collection: true
      attribute :build_dir_occurrences, :integer
      attribute :incomplete_listings, :string, collection: true
      attribute :missing_schema_remarks, :string, collection: true
      attribute :asciidoc_leak_pages, :string, collection: true
      attribute :asciidoc_leak_occurrences, :integer
      attribute :keyed_remark_pages, :string, collection: true
      attribute :keyed_remark_occurrences, :integer
      attribute :page_inventory, :hash
      attribute :inventory, Inventory
      attribute :diagnostics, :hash

      key_value do
        map "total_links", to: :total_links
        map "resolved_links", to: :resolved_links
        map "broken_links", to: :broken_links, value_map: EMPTY
        map "total_fragments", to: :total_fragments
        map "resolved_fragments", to: :resolved_fragments
        map "broken_fragments", to: :broken_fragments, value_map: EMPTY
        map "cross_document_links", to: :cross_document_links
        map "total_intra_fragments", to: :total_intra_fragments
        map "resolved_intra_fragments", to: :resolved_intra_fragments
        map "broken_intra_fragments", to: :broken_intra_fragments,
                                      value_map: EMPTY
        map "hotspots", to: :hotspots
        map "hotspots_broken", to: :hotspots_broken, value_map: EMPTY
        map "missing_express_pages", to: :missing_express_pages,
                                     value_map: EMPTY
        map "build_dir_pages", to: :build_dir_pages, value_map: EMPTY
        map "build_dir_occurrences", to: :build_dir_occurrences
        map "incomplete_listings", to: :incomplete_listings, value_map: EMPTY
        map "missing_schema_remarks", to: :missing_schema_remarks,
                                      value_map: EMPTY
        map "asciidoc_leak_pages", to: :asciidoc_leak_pages, value_map: EMPTY
        map "asciidoc_leak_occurrences", to: :asciidoc_leak_occurrences
        map "keyed_remark_pages", to: :keyed_remark_pages, value_map: EMPTY
        map "keyed_remark_occurrences", to: :keyed_remark_occurrences
        map "page_inventory", to: :page_inventory, value_map: EMPTY
        map "inventory", to: :inventory
        map "diagnostics", to: :diagnostics, value_map: EMPTY
      end

      # the number of broken links and broken cross-file fragments (the
      # no-expectations gate is zero)
      def broken_count
        Array(broken_links).size + Array(broken_fragments).size
      end

      # the report as pretty-printed JSON through the model's own
      # serialization (lutaml-model)
      def render_json
        JSON.pretty_generate(JSON.parse(to_json))
      end
    end
  end
end
