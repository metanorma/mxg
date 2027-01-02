# frozen_string_literal: true

require "leptris"
require "lutaml/model"

module NextGraph
  module Validation
    # The rendered schema-doc anchor gate report: the number of schema
    # document sources checked and the dead links found.
    class AnchorReport < Lutaml::Model::Serializable
      include PrettyJson

      attribute :documents, :integer
      attribute :issues, LinkIssue, collection: true

      key_value do
        map "documents", to: :documents
        map "issues", to: :issues, value_map: EMPTY
      end
    end

    # Validates that every cross-reference a rendered schema document emits
    # resolves inside it (#94). The Expressir hyperlinked source emits xref
    # macros (`<<schema.entity,...>>`, `<<entity.attribute,...>>`); when a
    # target is missing, the renderer silently drops the link, so the check
    # is done on the source macros against the anchors present in the
    # rendered HTML — plus the reverse check that every in-page href hits
    # an existing id.
    class AnchorValidator
      XREF_PATTERN = /<<([^,>]+)(?:,[^>]*)?>>/

      # @param directory [String] tree of compiled schema docs
      #   (doc_*.adoc with their rendered doc_*.html)
      def initialize(directory)
        @directory = directory
      end

      # @return [Array<LinkIssue>] dead links (empty = valid)
      def validate
        Dir.glob(File.join(@directory.to_s, "**", "doc_*.adoc")).sort
           .flat_map { |adoc| validate_document(adoc) }
      end

      private

      def validate_document(adoc)
        html = adoc.sub(/\.adoc\z/, ".html")
        return [missing_html(adoc, html)] unless File.file?(html)

        content = File.read(adoc)
        ids, fragments = rendered_digests(html)

        xref_violations(adoc, content, ids, fragments) +
          fragment_violations(html, ids, fragments)
      end

      # Ids and in-page link targets, read off the parsed document: a page's
      # inline script builds link-shaped strings (the footnote component
      # writes `'#' + t.id`), and a markup regex over the raw source reports
      # them as dead links.
      def rendered_digests(html)
        doc = Leptris::XML.parse_html(File.read(html))
        ids = doc.xpath("//*[@id]").map { |node| node["id"] }.uniq
        fragments = doc.xpath("//*[local-name() = 'a']")
                       .map { |node| node["href"] }
                       .compact
                       .select { |href| href.start_with?("#") }
                       .map { |href| href.delete_prefix("#") }
                       .uniq
        [member_set(ids), member_set(fragments)]
      end

      def member_set(values)
        values.to_h { |value| [value, true] }
      end

      def xref_violations(adoc, content, ids, fragments)
        content.scan(XREF_PATTERN).flatten.uniq.filter_map do |target|
          next if cross_document?(target) || resolved?(target, ids, fragments)

          LinkIssue.new(
            file: adoc,
            line: nil,
            link: target,
            reason: "cross-reference has no anchor in the rendered document",
          )
        end
      end

      def fragment_violations(html, ids, fragments)
        fragments.each_key.filter_map do |fragment|
          next if ids.include?(fragment)

          LinkIssue.new(
            file: html,
            line: nil,
            link: "##{fragment}",
            reason: "in-page link points at no anchor in the document",
          )
        end
      end

      # Xrefs that cross documents (Asciidoctor `path.adoc#anchor` syntax)
      # resolve against other pages and are out of scope here.
      def cross_document?(target)
        target.include?("/") || target.include?("#")
      end

      def resolved?(target, ids, fragments)
        ids.include?(target) || fragments.include?(target)
      end

      def missing_html(adoc, html)
        LinkIssue.new(
          file: adoc,
          line: nil,
          link: html,
          reason: "no rendered HTML next to the adoc source",
        )
      end
    end

    # The rendered-doc anchor gate (`validate anchors`): every schema
    # cross-reference has an anchor in its HTML and every in-page
    # `href="#..."` hits an id; exit 1 on dead links.
    class AnchorValidation
      attr_reader :schema_docs

      def initialize(schema_docs:)
        @schema_docs = File.expand_path(schema_docs.to_s)
      end

      def call
        unless File.directory?(schema_docs)
          raise Error, "schema docs path not found: #{schema_docs}"
        end

        issues = AnchorValidator.new(schema_docs).validate
        documents = Dir.glob(File.join(schema_docs, "**", "doc_*.adoc")).size
        report = AnchorReport.new(documents: documents, issues: issues)
        Outcome.new(
          report: report,
          diagnostics: issues.map { |issue| diagnostic_for(issue) },
          summary: summary_for(issues),
          details: issues.map { |issue| "#{issue.file}: #{issue.link} — #{issue.reason}" },
          failure_message: "Anchor validation failed: #{issues.size} dead link(s)",
        )
      end

      private

      def summary_for(issues)
        issues.empty? ? "All anchors resolve: no dead links." : nil
      end

      def diagnostic_for(issue)
        GraphDiagnostic.error(
          "#{issue.file}: #{issue.link} — #{issue.reason}",
          code: "mxg:anchors/dead-link",
          channel: "anchors",
          origin: GraphOrigin.new(path: issue.file.to_s, line: issue.line),
          params: GraphRecord.from(
            "link" => issue.link,
            "reason" => issue.reason,
          ),
        )
      end
    end
  end
end
