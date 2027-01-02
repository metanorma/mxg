# frozen_string_literal: true

module NextGraph
  # Pure renderers for the AsciiDoc source of one EXPRESS schema document.
  #
  # Each template knows how to produce the adoc body for one compilation
  # flavour: Plain renders HTML + XML for top-level schema documents,
  # Document renders XML only (the anchors only resolve against the XML
  # output) for schemas-only entries. Templates have no I/O and no
  # knowledge of the Expressir repository: the caller passes the schema id,
  # the hyperlinked source listing (expressir's formatted_hyperlinked_adoc
  # with graph-resolved links), the anchor block ids and the tagged
  # remarks. The rendered document carries one [[id]] per element an
  # Expressir cross-reference may target, in both xref forms
  # (schema-qualified and bare entity.attribute), so every xref resolves.
  module SchemaTemplate
    # The shared rendering: title, output extensions, section head with
    # anchors, tagged remarks and the hyperlinked source listing inside a
    # source block whose fence cannot be closed early by remark prose.
    class Base
      SOURCE_BLOCK_HEADING = '[source%unnumbered,subs="+macros"]'
      DASH_RUN = /\A(-{2,})/
      MIN_FENCE_LENGTH = 4

      attr_reader :schema_id

      def initialize(schema_id)
        @schema_id = schema_id
      end

      def extensions
        self.class::EXTENSIONS
      end

      # Render the schema document. The listing is the complete hyperlinked
      # EXPRESS source (no fence), anchors is the anchor block id list,
      # remarks is the schema's tagged remarks text.
      def render(listing:, anchors: [], remarks: [])
        body = listing_text(listing)
        lines = [
          "= #{schema_id}",
          ":bare: true",
          ":mn-document-class: iso",
          ":mn-output-extensions: #{extensions}",
          "",
          "[[#{schema_id}]]",
          "[%unnumbered,type=express]",
          "== #{schema_id} [[#{schema_id}_funds]]#{anchor_markup(anchors)}",
          "",
        ]
        remarks.each do |remark|
          next if remark.to_s.strip.empty?

          lines.concat([remark.to_s.strip, ""])
        end
        fence = fence_for(body)
        lines.push(SOURCE_BLOCK_HEADING, fence, body, fence, "")
        lines.join("\n")
      end

      # The fence length: one longer than the longest dash run at line
      # start in the listing, at least four dashes (Asciidoctor's shortest
      # valid listing fence).
      def fence_for(content)
        longest = content.each_line
          .filter_map { |line| line[DASH_RUN, 1]&.length }
          .max || 2
        "-" * [longest + 1, MIN_FENCE_LENGTH].max
      end

      private

      def anchor_markup(anchors)
        Array(anchors).map { |anchor| "[[#{anchor}]]" }.join
      end

      def listing_text(listing)
        listing.to_s.sub(/\n\z/, "")
      end
    end

    # Plain template: the top-level schema document, compiled to both HTML
    # and XML.
    class Plain < Base
      EXTENSIONS = "xml,html"
    end

    # Document template: schemas-only entries, compiled to XML only.
    class Document < Base
      EXTENSIONS = "xml"
    end

    # Resolve a built-in template by its name (`plain`, `document`) or
    # extensions string (`xml,html`, `xml`).
    def self.for(name)
      case name.to_s
      when "plain", "xml,html" then Plain
      when "document", "xml" then Document
      else
        raise GraphConfigError,
              "[mxg] unknown schema template #{name.inspect} " \
              "(known: plain, document)"
      end
    end
  end
end
