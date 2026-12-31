# frozen_string_literal: true

module NextGraph
  # The anchor gate for schema documents: every Expressir cross-reference
  # in the AsciiDoc source (`<<target,text>>`) must hit an anchor the
  # document emits, and every in-page `href="#id"` in the rendered HTML
  # must hit an id. The rendered-doc anchor validation of #73 uses the
  # same rule over a compiled schema-docs tree; the schema-documents action
  # runs the adoc-level check before writing a document.
  class SchemaAnchorValidator
    XREF_PATTERN = /<<([^,>]+)(?:,[^>]*)?>>/
    ANCHOR_PATTERN = /\[\[([^\[\]\s,|]+)(?:[|,][^\]]*)?\]\]/
    ID_PATTERN = /id="([^"]+)"/
    FRAGMENT_PATTERN = /href="#([^"]+)"/

    Violation = Struct.new(:file, :link, :reason, keyword_init: true) do
      def to_s
        location = file ? "#{file}: " : ""
        "#{location}#{link}: #{reason}"
      end
    end

    attr_reader :directory

    # @param directory [String] tree of schema documents (doc_*.adoc with
    #   their rendered doc_*.html siblings)
    def initialize(directory)
      @directory = directory
    end

    # Validate every document under the directory tree. Returns the dead
    # links (empty = valid).
    def validate
      Dir.glob(File.join(directory, "**", "doc_*.adoc")).sort
        .flat_map { |adoc| validate_document(adoc) }
    end

    # Validate on-document: the xrefs of the adoc source against the
    # anchors the adoc emits (or the supplied anchor ids) and the in-page
    # fragment hrefs of its rendered HTML.
    def validate_document(adoc)
      html = adoc.sub(/\.adoc\z/, ".html")
      content = File.read(adoc)
      return [missing_html(adoc, html)] unless File.file?(html)

      rendered = File.read(html)
      ids = rendered.scan(ID_PATTERN).flatten.uniq
      fragments = rendered.scan(FRAGMENT_PATTERN).flatten.uniq
      xref_violations(adoc, content, ids, fragments) +
        fragment_violations(html, rendered, ids)
    end

    # The adoc-level gate: the xref targets of an AsciiDoc document must
    # resolve against the anchors the document defines (or the explicit
    # anchor list).
    def self.validate_adoc(adoc, anchors: nil)
      ids = anchors || adoc.scan(ANCHOR_PATTERN).flatten.uniq
      xref_targets(adoc).reject { |target| ids.include?(target) }
        .map do |target|
          Violation.new(
            file: nil, link: target,
            reason: "cross-reference has no anchor in the document anchor block",
          )
        end
    end

    # The HTML-level gate: the xref targets of the adoc source must hit an
    # id or fragment of the rendered HTML, and every in-page fragment href
    # must hit an id.
    def self.validate_html(html, adoc:)
      ids = html.scan(ID_PATTERN).flatten.uniq
      fragments = html.scan(FRAGMENT_PATTERN).flatten.uniq
      xrefs = xref_targets(adoc).reject do |target|
        ids.include?(target) || fragments.include?(target)
      end.map do |target|
        Violation.new(
          file: nil, link: target,
          reason: "cross-reference has no anchor in the rendered document",
        )
      end
      broken = fragments.reject { |fragment| ids.include?(fragment) }
        .map do |fragment|
          Violation.new(
            file: nil, link: "##{fragment}",
            reason: "in-page link points at no anchor in the document",
          )
        end
      xrefs + broken
    end

    # The distinct same-document xref targets of an AsciiDoc source
    # (cross-document targets, carrying `/` or `#`, are out of scope).
    def self.xref_targets(adoc)
      adoc.scan(XREF_PATTERN).flatten.uniq.reject do |target|
        target.include?("/") || target.include?("#")
      end
    end

    private

    def xref_violations(adoc, content, ids, fragments)
      self.class.xref_targets(content).filter_map do |target|
        next if ids.include?(target) || fragments.include?(target)

        Violation.new(
          file: adoc, link: target,
          reason: "cross-reference has no anchor in the rendered document",
        )
      end
    end

    def fragment_violations(html, rendered, ids)
      rendered.scan(FRAGMENT_PATTERN).flatten.uniq.filter_map do |fragment|
        next if ids.include?(fragment)

        Violation.new(
          file: html, link: "##{fragment}",
          reason: "in-page link points at no anchor in the document",
        )
      end
    end

    def missing_html(adoc, html)
      Violation.new(
        file: adoc, link: html,
        reason: "no rendered HTML next to the adoc source",
      )
    end
  end
end
