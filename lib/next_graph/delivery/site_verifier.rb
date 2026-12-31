# frozen_string_literal: true

require "leptris"
require "pathname"

module NextGraph
  module Delivery
    # Site-wide link verification: every cross-file href in the stitched
    # site must resolve to a file, and every fragment must resolve to an
    # anchor in its target file. Intra-file fragment hrefs are reported but
    # never fail — metanorma emits some whose target is never defined.
    #
    # Alongside the link census the walk censuses the site's shape: the
    # inventory (section/index pages, schema attachments and docs),
    # build-directory leakage, incomplete listings, unpublished schema
    # remarks, asciidoc leaks, keyed description blocks inside listings,
    # svgmap hotspots and the per-page img/link inventory.
    class SiteVerifier
      SCHEME_PATTERN = /\A(?:https?:|mailto:|javascript:|data:)/

      # Metanorma's unresolved-citation rendering prefix; a page carrying
      # it cites an express reference the corpus never resolved.
      MISSING_EXPRESS_MARKER = "Missing:express"

      # Build-environment paths a published page must never name. The path
      # prefixes scanned for build-directory leakage; overridable per
      # expectations through +forbidden_path_prefixes+.
      DEFAULT_FORBIDDEN_PATH_PREFIXES =
        %w[/home/ /Users/ /private/var/ /tmp/].freeze

      # The whitespace-normalized fragment of a schema's first own remark
      # that its schema-doc page must carry.
      REMARK_EXCERPT_LENGTH = 40

      # Express listings end with the schema-close token; a schema-doc page
      # whose last token renders outside a listing element closed its
      # <pre> early and leaked the tail as normal HTML.
      END_SCHEMA_TOKEN = "END_SCHEMA;"

      # Asciidoc block macros that must never render as page text
      # (source-authoring residuals).
      ASCIIDOC_MACROS_PATTERN = /\b(?:image|link|include)::[^ \t\r\n]*\[\]/
      LISTING_TAGS = %w[pre code].freeze
      # A keyed description block rides its declaration only on the
      # annotated face; a listing face that prints one is the expressir
      # plain-form regression. Both spellings: the `(*"path.__note"`
      # blocks and the `--"path.__note"` where-rule tails.
      KEYED_REMARK_PATTERN =
        /(?:\(\*|--)"[^"]*\.(?:__note|__remark|__example)/

      def initialize(site_dir, check_fragments: true,
                     forbidden_path_prefixes: nil)
        @site_dir = Pathname.new(site_dir)
        @check_fragments = check_fragments
        prefixes = Array(forbidden_path_prefixes)
        @forbidden_path_prefixes =
          prefixes.empty? ? DEFAULT_FORBIDDEN_PATH_PREFIXES : prefixes
        @forbidden_path_pattern =
          /#{Regexp.union(@forbidden_path_prefixes)}[\w.\/+-]*/
      end

      # Walk the site and return the VerifyReport.
      def verify
        reset_census
        anchor_index = build_anchor_index
        html_files.each do |html_file|
          rel_path = relative(html_file)
          content = html_file.read
          if content.include?(MISSING_EXPRESS_MARKER)
            @missing_express_pages << rel_path
          end
          doc = Leptris::XML.parse_html(content)
          own_anchors = anchor_index.fetch(rel_path, [])
          verify_intra_fragments(doc, rel_path, own_anchors)
          verify_links(doc, rel_path, html_file, anchor_index)
          check_hotspots(doc, rel_path, html_file, own_anchors, anchor_index)
          check_keyed_remarks(doc, rel_path)
          check_build_dir_references(content, rel_path)
          check_asciidoc_leakage(doc, rel_path)
          check_page_inventory(doc, rel_path)
          next unless schema_doc_page?(rel_path)

          check_listing_completeness(doc, rel_path)
          check_own_remark(doc, rel_path)
        end
        build_report
      end

      private

      def reset_census
        @total_links = 0
        @resolved_links = 0
        @broken_links = []
        @total_fragments = 0
        @resolved_fragments = 0
        @broken_fragments = []
        @cross_document_links = 0
        @total_intra_fragments = 0
        @resolved_intra_fragments = 0
        @broken_intra_fragments = []
        @hotspots = 0
        @hotspots_broken = []
        @missing_express_pages = []
        @build_dir_pages = []
        @build_dir_occurrences = 0
        @incomplete_listings = []
        @missing_schema_remarks = []
        @asciidoc_leak_pages = []
        @asciidoc_leak_occurrences = 0
        @keyed_remark_pages = []
        @keyed_remark_occurrences = 0
        @page_inventory = {}
      end

      def build_report
        census = DiagnosticCensus.count_site(@site_dir)
        VerifyReport.new(
          total_links: @total_links,
          resolved_links: @resolved_links,
          broken_links: @broken_links.map { |item| BrokenLink.new(**item) },
          total_fragments: @total_fragments,
          resolved_fragments: @resolved_fragments,
          broken_fragments: @broken_fragments.map do |item|
            BrokenFragment.new(**item)
          end,
          cross_document_links: @cross_document_links,
          total_intra_fragments: @total_intra_fragments,
          resolved_intra_fragments: @resolved_intra_fragments,
          broken_intra_fragments: @broken_intra_fragments.map do |item|
            BrokenIntraFragment.new(**item)
          end,
          hotspots: @hotspots,
          hotspots_broken: @hotspots_broken.map do |item|
            BrokenHotspot.new(**item)
          end,
          missing_express_pages: @missing_express_pages,
          build_dir_pages: @build_dir_pages,
          build_dir_occurrences: @build_dir_occurrences,
          incomplete_listings: @incomplete_listings,
          missing_schema_remarks: @missing_schema_remarks,
          asciidoc_leak_pages: @asciidoc_leak_pages,
          asciidoc_leak_occurrences: @asciidoc_leak_occurrences,
          keyed_remark_pages: @keyed_remark_pages,
          keyed_remark_occurrences: @keyed_remark_occurrences,
          page_inventory: @page_inventory,
          inventory: site_inventory,
          diagnostics: census.census,
        )
      end

      # The stitched site's shape: the counts the delivery contract is
      # stated against (section pages, index pages, schema attachments,
      # schema doc pages).
      def site_inventory
        dir = @site_dir.to_s
        Inventory.new(
          sections: Dir.glob("#{dir}/**/member_*.xml.*.html")
                       .count { |path| !path.end_with?(".err.html") },
          index_pages: Dir.glob("#{dir}/**/*_index.html").size,
          schema_attachments:
            Dir.glob("#{dir}/plain_schemas/**/*.exp").size,
          schema_docs: if Dir.exist?("#{dir}/schema_docs")
                         Dir.children("#{dir}/schema_docs").size
                       else
                         0
                       end,
        )
      end

      # Build-directory leakage: every occurrence of a path under a
      # forbidden prefix, page-level and occurrence-level.
      def check_build_dir_references(content, rel_path)
        hits = content.scan(@forbidden_path_pattern)
        return if hits.empty?

        @build_dir_pages << rel_path
        @build_dir_occurrences += hits.size
      end

      # Asciidoc source constructs leaked as rendered page text, counted
      # over text nodes only (markup-inside-attributes is not leakage). Only
      # block macros count; the annotated-EXPRESS source listing shows the
      # macros as written by design (the source-fidelity listing), so only
      # macros rendered outside listings are leakage.
      def check_asciidoc_leakage(doc, rel_path)
        leaks = doc.xpath("//text()").sum do |node|
          next 0 if inside_listing?(node)

          node.text.to_s.scan(ASCIIDOC_MACROS_PATTERN).size
        end
        return if leaks.zero?

        @asciidoc_leak_pages << rel_path
        @asciidoc_leak_occurrences += leaks
      end

      # Keyed description blocks inside a listing: the plain-form listing
      # faces never print them.
      def check_keyed_remarks(doc, rel_path)
        count = doc.xpath("//text()").sum do |node|
          next 0 unless inside_listing?(node)

          node.text.to_s.scan(KEYED_REMARK_PATTERN).size
        end
        return if count.zero?

        @keyed_remark_pages << rel_path
        @keyed_remark_occurrences += count
      end

      # The per-page inventory ratchet: image and link counts per page.
      def check_page_inventory(doc, rel_path)
        @page_inventory[rel_path] = {
          "imgs" => doc.css("img").size,
          "links" => doc.css("a[href]").size,
        }
      end

      # Schema-doc pages only: a schema listing that closed early renders
      # its tail as normal HTML, so the final END_SCHEMA; token no longer
      # sits inside a listing element.
      def check_listing_completeness(doc, rel_path)
        return if listing_closes?(doc)

        @incomplete_listings << rel_path
      end

      def listing_closes?(doc)
        tokens = doc.xpath("//text()")
        last = tokens.select do |node|
          node.text&.include?(END_SCHEMA_TOKEN)
        end.last
        last && inside_listing?(last)
      end

      def inside_listing?(node)
        current = node.parent
        while current
          return true if LISTING_TAGS.include?(current.name)

          current = current.parent
        end
        false
      end

      # Schema-doc pages must publish their schema's own remark: the page
      # text contains the whitespace-normalized head of the first remark.
      # Schemas without an attachment on the site cannot be judged and are
      # skipped.
      def check_own_remark(doc, rel_path)
        schema_id = File.basename(rel_path, ".html").delete_prefix("doc_")
        remarks = schema_remarks[schema_id]
        return if Array(remarks).empty?

        excerpt = whitespace_norm(remarks.first)[0, REMARK_EXCERPT_LENGTH]
        return if whitespace_norm(page_text(doc)).include?(excerpt)

        @missing_schema_remarks << schema_id
      end

      # The page's whole text content (Leptris documents expose no #text of
      # their own).
      def page_text(doc)
        doc.xpath("//text()").map { |node| node.text.to_s }.join(" ")
      end

      def whitespace_norm(text)
        text.to_s.gsub(/\s+/, " ").strip
      end

      # One Expressir parse per schema attachment, reused across every
      # schema-doc page of the site.
      def schema_remarks
        @schema_remarks ||= begin
          require "expressir"
          Dir.glob("#{@site_dir}/plain_schemas/**/*.exp")
             .filter_map { |exp| remarks_of(exp) }.to_h
        end
      end

      def remarks_of(exp)
        schema = Expressir::Express::Parser.from_file(exp).schemas.first
        return nil unless schema

        remarks = Array(schema.remarks) +
          Array(schema.untagged_remarks).map(&:text)
        [File.basename(exp, ".exp"), remarks]
      rescue Expressir::Express::Error::SchemaParseFailure => e
        warn "[mxg] unparseable schema attachment: #{exp} " \
             "(#{e.message.lines.first.to_s.strip})"
        nil
      end

      def schema_doc_page?(rel_path)
        File.basename(rel_path).start_with?("doc_")
      end

      def html_files
        Dir.glob("#{@site_dir}/**/*.html")
           .reject { |path| path.end_with?(".err.html") }
           .sort.map { |path| Pathname.new(path) }
      end

      def relative(path)
        path.relative_path_from(@site_dir).to_s
      end

      def anchors_of(path)
        Leptris::XML.parse_html(path.read).css("[id]")
               .map { |node| node["id"] }.uniq
      end

      def build_anchor_index
        html_files.to_h { |html_file| [relative(html_file), anchors_of(html_file)] }
      end

      def verify_intra_fragments(doc, rel_path, own_anchors)
        doc.css("a[href]").each do |anchor|
          href = anchor["href"].to_s.strip
          next unless href.start_with?("#") && href.length > 1

          fragment = href[1..]
          @total_intra_fragments += 1
          if own_anchors.include?(fragment)
            @resolved_intra_fragments += 1
          else
            @broken_intra_fragments << { source: rel_path,
                                         fragment: fragment }
          end
        end
      end

      # The svgmap hotspots: anchor elements inside SVG figures. A dead
      # hotspot carries live hover styling and a fragment pointing at an
      # anchor that no longer exists, and it sits in svg-internal <a>
      # elements the plain link and intra-fragment gates do not fail on.
      # Same resolution rules as verify_links for page-relative hrefs;
      # fragments must hit the page's own anchors.
      def check_hotspots(doc, rel_path, html_file, own_anchors, anchor_index)
        doc.xpath("//*[local-name() = 'svg']" \
                  "//*[local-name() = 'a'][@href]").each do |anchor|
          href = anchor["href"].to_s.strip
          next if href.empty?

          @hotspots += 1
          broken = if href.start_with?("#")
                     href.length > 1 && !own_anchors.include?(href[1..])
                   else
                     hotspot_page_broken?(html_file, href, anchor_index)
                   end
          if broken
            @hotspots_broken << { source: rel_path, href: href }
          end
        end
      end

      def hotspot_page_broken?(html_file, href, anchor_index)
        file_part, fragment = href.split("#", 2)
        target = if file_part.start_with?("/")
                   @site_dir / file_part.delete_prefix("/")
                 else
                   html_file.parent / file_part.delete_prefix("./")
                 end
        return true unless target.exist?

        return true if fragment && !Array(anchor_index[relative(target)]).include?(fragment)

        false
      end

      def verify_links(doc, rel_path, html_file, anchor_index)
        source_dir = Pathname.new(rel_path).parent
        doc.css("a[href]").each do |anchor|
          href = anchor["href"].to_s.strip
          next if href.empty? || href.start_with?("#")
          next if href.match?(SCHEME_PATTERN)

          # Bare integers are counted, not skipped: an unbound svgmap
          # hotspot emits its ordinal as the href, and a link to a
          # nonexistent file "12" is dead whatever the key form.
          file_part, fragment = href.split("#", 2)
          root_absolute = file_part.start_with?("/")
          display_part = root_absolute ? file_part : file_part.delete_prefix("./")
          local_part = root_absolute ? file_part.delete_prefix("/") : display_part

          @total_links += 1
          target = root_absolute ? @site_dir / local_part : html_file.parent / local_part
          unless target.exist?
            @broken_links << {
              source: rel_path,
              href: fragment ? "#{display_part}##{fragment}" : display_part,
            }
            next
          end
          @resolved_links += 1
          count_cross_document(source_dir, target)
          verify_fragment(fragment, target, rel_path, anchor_index)
        end
      end

      def count_cross_document(source_dir, target)
        target_rel = target.relative_path_from(@site_dir)
        return unless source_dir != target_rel.parent && source_dir.to_s != "."

        @cross_document_links += 1
      rescue ArgumentError
        nil
      end

      def verify_fragment(fragment, target, rel_path, anchor_index)
        return unless fragment && @check_fragments

        @total_fragments += 1
        target_rel = target.relative_path_from(@site_dir).to_s
        if Array(anchor_index[target_rel]).include?(fragment)
          @resolved_fragments += 1
        else
          @broken_fragments << {
            source: rel_path,
            href: "#{target.basename}##{fragment}",
            fragment: fragment,
            target_file: target_rel,
          }
        end
      end
    end
  end
end
