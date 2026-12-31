# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Delivery
    # Corpus-side gate thresholds for `delivery verify --expectations`: the
    # measured site-shape conditions as data, so the calling workflow
    # states its delivery contract in one manifest instead of hand-rolled
    # shell checks. Unset attributes are not checked.
    #
    # The name suffix is the comparison: `_min` floors, `_max` caps, a bare
    # name (index_pages) is exact. The nested diagnostics_max thresholds
    # count against the report's diagnostics census (category => rule =>
    # maximum rows).
    class Expectations < Lutaml::Model::Serializable
      attribute :sections_min, :integer
      attribute :index_pages, :integer
      attribute :schema_attachments_min, :integer
      attribute :schema_docs_min, :integer
      attribute :missing_express_max, :integer, default: -> { 0 }
      attribute :broken_links_max, :integer, default: -> { 0 }
      # Category => rule => maximum live diagnostic rows: the stable
      # identity of an err.html row is category + rule, not the code,
      # which migrates across metanorma releases.
      attribute :diagnostics_max, :hash, default: -> { {} }
      # Page-shape gate maxima over the verifier's page-shape census. The
      # path prefixes scanned for build-directory leakage default to the
      # verifier's list; set them here to override.
      attribute :forbidden_path_prefixes, :string, collection: true,
                                                  default: -> { [] }
      attribute :build_dir_references_max, :integer, default: -> { 0 }
      attribute :incomplete_listings_max, :integer, default: -> { 0 }
      attribute :missing_schema_remarks_max, :integer, default: -> { 0 }
      attribute :asciidoc_leaks_max, :integer, default: -> { 0 }
      # svgmap hotspot gates: the floor is the delivered count of
      # SVG-internal anchors, the cap the count whose targets do not
      # resolve.
      attribute :hotspots_min, :integer
      attribute :keyed_remarks_max, :integer
      attribute :hotspots_broken_max, :integer, default: -> { 0 }

      key_value do
        map "sections_min", to: :sections_min
        map "index_pages", to: :index_pages
        map "schema_attachments_min", to: :schema_attachments_min
        map "schema_docs_min", to: :schema_docs_min
        map "missing_express_max", to: :missing_express_max
        map "broken_links_max", to: :broken_links_max
        map "diagnostics_max", to: :diagnostics_max
        map "forbidden_path_prefixes", to: :forbidden_path_prefixes
        map "build_dir_references_max", to: :build_dir_references_max
        map "incomplete_listings_max", to: :incomplete_listings_max
        map "missing_schema_remarks_max", to: :missing_schema_remarks_max
        map "asciidoc_leaks_max", to: :asciidoc_leaks_max
        map "hotspots_min", to: :hotspots_min
        map "keyed_remarks_max", to: :keyed_remarks_max
        map "hotspots_broken_max", to: :hotspots_broken_max
      end

      def self.load(path)
        expanded = File.expand_path(path.to_s)
        from_yaml(File.read(expanded))
      rescue SystemCallError => e
        raise Error, "expectations manifest cannot be read: #{path}: #{e.message}"
      rescue Psych::SyntaxError => e
        raise Error, "invalid expectations manifest #{path}: #{e.problem} (line #{e.line})"
      rescue Lutaml::Model::Error => e
        raise Error, "invalid expectations manifest #{path}: #{e.message}"
      end

      # Human-readable violation lines for every threshold the +report+
      # breaches; unset thresholds stay silent.
      def violations(report)
        threshold_violations(report) +
          diagnostics_violations(report.diagnostics || {})
      end

      PAGE_SHAPE_PAGE_KEYS = {
        "build_dir_references_max" => :build_dir_pages,
        "incomplete_listings_max" => :incomplete_listings,
        "missing_schema_remarks_max" => :missing_schema_remarks,
        "asciidoc_leaks_max" => :asciidoc_leak_pages,
      }.freeze

      MAX_DETAIL_PAGES = 20

      private

      def threshold_violations(report)
        actuals(report).filter_map do |name, actual|
          limit = public_send(name)
          next if limit.nil?

          relation = relation_of(name)
          next if relation_met?(relation, actual, limit)

          line = format("%<name>s: got %<actual>d, expected %<relation>s " \
                        "%<limit>d", name: name, actual: actual,
                                     relation: relation, limit: limit)
          detail = page_shape_detail(name, report)
          detail ? "#{line} (#{detail})" : line
        end
      end

      # The gate names what it counts: a page-shape violation carries the
      # offending pages, so a red run is a diagnosis.
      def page_shape_detail(name, report)
        key = PAGE_SHAPE_PAGE_KEYS[name]
        return unless key

        pages = Array(report.public_send(key))
        return if pages.empty?

        shown = pages.first(MAX_DETAIL_PAGES).join(", ")
        rest = pages.size - MAX_DETAIL_PAGES
        rest.positive? ? "pages: #{shown}, +#{rest} more" : "pages: #{shown}"
      end

      # diagnostics_max: { "Referencing" => { "XrefElement" => 282 } }. A
      # rule absent from the census counts zero rows.
      def diagnostics_violations(census)
        Array(diagnostics_max).flat_map do |category, rules|
          Array(rules).filter_map do |rule, limit|
            actual = (census || {}).dig(category, rule) || 0
            next if actual <= limit

            format("%<category>s/%<rule>s: got %<actual>d, expected at " \
                   "most %<limit>d", category: category, rule: rule,
                                     actual: actual, limit: limit)
          end
        end
      end

      def relation_of(name)
        return "at least" if name.end_with?("_min")
        return "at most" if name.end_with?("_max")

        "exactly"
      end

      def relation_met?(relation, actual, limit)
        case relation
        when "at least" then actual >= limit
        when "at most" then actual <= limit
        else actual == limit
        end
      end

      # Every threshold's observed value, keyed by threshold name.
      def actuals(report)
        inventory = report.inventory || Inventory.new
        {
          "sections_min" => inventory.sections.to_i,
          "index_pages" => inventory.index_pages.to_i,
          "schema_attachments_min" => inventory.schema_attachments.to_i,
          "schema_docs_min" => inventory.schema_docs.to_i,
          "missing_express_max" => Array(report.missing_express_pages).size,
          "broken_links_max" => Array(report.broken_links).size,
          "hotspots_min" => report.hotspots.to_i,
          "hotspots_broken_max" => Array(report.hotspots_broken).size,
          "build_dir_references_max" => report.build_dir_occurrences.to_i,
          "incomplete_listings_max" => Array(report.incomplete_listings).size,
          "missing_schema_remarks_max" =>
            Array(report.missing_schema_remarks).size,
          "asciidoc_leaks_max" => report.asciidoc_leak_occurrences.to_i,
          "keyed_remarks_max" => report.keyed_remark_occurrences.to_i,
        }
      end
    end
  end
end
