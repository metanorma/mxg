# frozen_string_literal: true

module NextGraph
  module Delivery
    # The delivery gate: run the site verifier over a built (or published)
    # site and hold its report against the expectations manifest and the
    # page-inventory baseline, as typed GraphDiagnostic findings.
    #
    # Without an expectations manifest the contract is zero broken links.
    # With one, the manifest's thresholds (broken_links_max included) are
    # the contract. The inventory baseline, when given, is its own gate:
    # any page whose img/link counts moved since the baseline fails.
    class Verifier
      def initialize(site_dir, expectations: nil, check_fragments: true,
                     inventory_baseline: nil)
        @site_dir = site_dir
        @expectations = expectations
        @check_fragments = check_fragments
        @inventory_baseline = inventory_baseline
      end

      def verify
        report = SiteVerifier.new(
          @site_dir,
          check_fragments: @check_fragments,
          forbidden_path_prefixes: @expectations&.forbidden_path_prefixes,
        ).verify
        violations = @expectations ? @expectations.violations(report) : []
        changes = inventory_changes(report)
        Outcome.new(
          report: report,
          violations: violations,
          inventory_changes: changes,
          diagnostics: diagnostics_for(report, violations, changes),
          expectations: !@expectations.nil?,
        )
      end

      private

      def inventory_changes(report)
        return {} unless @inventory_baseline

        PageInventory.changes(report.page_inventory || {}, @inventory_baseline)
      end

      def diagnostics_for(report, violations, changes)
        diagnostics = []
        if @expectations
          violations.each do |line|
            diagnostics << GraphDiagnostic.error(
              "expectations violated: #{line}",
              code: "mxg:delivery/expectation-violation",
              channel: "delivery",
              params: GraphRecord.new([["violation", line]]),
            )
          end
        elsif report.broken_count.positive?
          diagnostics << GraphDiagnostic.error(
            "broken links found (#{report.broken_count})",
            code: "mxg:delivery/broken-links",
            channel: "delivery",
            params: GraphRecord.new([["broken", report.broken_count]]),
          )
        end
        unless changes.empty?
          diagnostics << GraphDiagnostic.error(
            "page inventory changed: #{PageInventory.format_changes(changes)}",
            code: "mxg:delivery/page-inventory-drift",
            channel: "delivery",
          )
        end
        diagnostics
      end

      # The outcome of one verification: the VerifyReport, the manifest
      # violation lines, the inventory drift and the typed diagnostics.
      class Outcome
        attr_reader :report, :violations, :inventory_changes, :diagnostics

        def initialize(report:, violations: [], inventory_changes: {},
                       diagnostics: [], expectations: false)
          @report = report
          @violations = violations
          @inventory_changes = inventory_changes
          @diagnostics = diagnostics
          @expectations = expectations
        end

        def expectations?
          @expectations == true
        end

        def passed?
          diagnostics.none?(&:error?)
        end

        def broken_count
          report.broken_count
        end

        # the one-line summary of the verify walk (the same census Suma's
        # `delivery verify` logs)
        def summary
          r = report
          "Links: #{r.total_links} total, #{Array(r.broken_links).size} " \
            "broken; fragments: #{r.total_fragments} total, " \
            "#{Array(r.broken_fragments).size} broken; " \
            "#{r.cross_document_links} cross-document; " \
            "hotspots=#{r.hotspots} broken=#{Array(r.hotspots_broken).size}; " \
            "keyed=#{r.keyed_remark_occurrences}; " \
            "#{inventory_summary}; #{diagnostics_summary}"
        end

        # the gate failure message: manifest violations, else the broken
        # link contract, plus the inventory drift
        def failure_message
          failures = []
          if expectations?
            failures.concat(violations.map { |line| "expectations violated: #{line}" })
          elsif broken_count.positive?
            failures << "broken links found (#{broken_count})"
          end
          unless inventory_changes.empty?
            failures << "page inventory changed: " \
                        "#{PageInventory.format_changes(inventory_changes)}"
          end
          failures.join("; ")
        end

        private

        def inventory_summary
          inv = report.inventory || Inventory.new
          "site: sections=#{inv.sections} indexes=#{inv.index_pages} " \
            "attachments=#{inv.schema_attachments} " \
            "schema_docs=#{inv.schema_docs}; " \
            "missing-express pages=#{Array(report.missing_express_pages).size}; " \
            "build-dir=#{report.build_dir_occurrences} " \
            "listings=#{Array(report.incomplete_listings).size} " \
            "remarks=#{Array(report.missing_schema_remarks).size} " \
            "leaks=#{report.asciidoc_leak_occurrences}"
        end

        def diagnostics_summary
          census = report.diagnostics || {}
          "diagnostics: #{census.sum { |_, rules| rules.values.sum }} rows " \
            "over #{census.size} categories"
        end
      end
    end
  end
end
