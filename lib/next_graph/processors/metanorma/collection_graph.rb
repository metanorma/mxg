# frozen_string_literal: true

require "ceradoc"

module NextGraph
  class MetanormaProcessor < Processor
    # Builds the collection graph (Metanorma::Document::Collection::Graph)
    # of a collection from its descriptor tree: the collection's Relaton
    # record, its parts' records and each part's parsed documents (the
    # ceradoc document models). When parts are declared the spine follows
    # the collection model — publication → edition → part → section →
    # clause — as `contains` relations with order and role. With no parts
    # declared the collection is flat: an optional publication node and one
    # `document` node per document in declaration order, the documents'
    # titles and identifiers read from their own headers. A leaf document's
    # payload reference is the leaf's target id; its anchored headings are
    # clause nodes (the anchor as an identity alias and metadata.anchor).
    # Numbers and titles come from the records and the documents' own
    # headers and headings, never from position; node ids carry the locale.
    class CollectionGraph
      COLLECTION = Metanorma::Document::Collection

      # the document header attributes carried on a document node (the
      # ceradoc CoreModel document attributes), queryable by views and nav
      # groups
      DOCUMENT_ATTRIBUTE_KEYS = %w[
        doctype docnumber docnumberx docidentifier docidentifierx status
        edition revdate published-date language title-intro title-main
        title-part committee committee-type mn-document-class
      ].freeze

      def initialize(bibdata: nil, parts: nil, documents: [], collection: "",
                     edition: nil)
        @bibdata = bibdata
        @parts = Array(parts)
        @documents = Array(documents)
        @collection = collection.to_s
        @edition = edition.to_s
        @nodes = []
        @relations = []
        @header_attributes = {}.compare_by_identity
      end

      attr_reader :nodes, :relations

      def build
        if @parts.any?
          build_spine
        else
          build_flat
        end
        demote_shared_aliases
        COLLECTION::Graph.new(nodes: @nodes, relations: @relations,
                              metadata: graph_metadata)
      end

      private

      # an anchor is an identity alias only when it is unique in the
      # collection: document-local anchors that repeat across documents
      # (scope, introduction, …) stay in metadata.anchor
      def demote_shared_aliases
        counts = Hash.new(0)
        @nodes.each { |n| Array(n.identity.aliases).each { |a| counts[a] += 1 } }
        @nodes.each do |n|
          n.identity.aliases = Array(n.identity.aliases).reject { |a| counts[a] > 1 }
        end
      end

      # --- records ---------------------------------------------------------

      def locale
        @locale ||= begin
          value = @bibdata ? Array(@bibdata.language).first.to_s : ""
          value = first_document_attribute("language") if value.empty?
          value.empty? ? "en" : value
        end
      end

      def first_document_attribute(key)
        @documents.each do |set|
          documents_of(set).each do |child|
            next unless document_model?(child)

            value = header_attributes(child.content)[key].to_s
            return value unless value.empty?
          end
        end
        ""
      end

      def edition_value
        @edition_value ||= begin
          value = @edition
          value = @bibdata.edition&.content.to_s if value.empty? && @bibdata
          value.to_s
        end
      end

      def title_of(record, type)
        return "" unless record

        Array(record.title).find { |t| t.type.to_s == type }&.content.to_s
      end

      def main_title(record)
        return "" unless record

        value = title_of(record, "title-main")
        value.empty? ? Array(record.title).first&.content.to_s.to_s : value
      end

      def intro_title(record)
        return "" unless record

        title_of(record, "title-intro")
      end

      def identifier_of(record)
        return "" unless record

        list = Array(record.docidentifier)
        (list.find(&:primary) || list.first)&.content.to_s.to_s
      end

      def part_number(record)
        identifier_of(record)[/Part\s+([A-Z0-9]+)\z/i, 1].to_s
      end

      def published_date(record)
        return "" unless record

        Array(record.date).find { |d| d.type.to_s == "published" }&.text.to_s.to_s
      end

      def language_of(record)
        return "" unless record

        Array(record.language).first.to_s
      end

      def organization_name
        return "" unless @bibdata

        owner = Array(Array(@bibdata.copyright).first&.owner).first
        org = owner&.organization
        org = Array(org).first if org.is_a?(Array)
        return "" unless org

        abbreviation = org.abbreviation&.content.to_s
        abbreviation.empty? ? Array(org.name).first&.content.to_s.to_s : abbreviation
      end

      def graph_metadata
        {
          "collection" => @collection,
          "edition" => edition_value,
          "title" => main_title(@bibdata),
          "document_title" => intro_title(@bibdata),
          "docidentifier" => identifier_of(@bibdata),
          "locales" => [locale],
          "organization" => organization_name,
        }
      end

      def canonical(*keys)
        (["urn:collection:#{@collection}"] + keys).compact.join(":")
      end

      # a stable node id segment: letters, digits and dots kept, the rest
      # collapsed to single dashes
      def slug(text)
        text.to_s.gsub(/[^A-Za-z0-9.]+/, "-").gsub(/\A-+|-+\z/, "")
      end

      def node_id(*segments)
        (segments.flatten.compact.map { |s| slug(s) } + [locale]).join("-")
      end

      # --- model construction ----------------------------------------------

      def node(id:, kind:, title:, canonical:, metadata:, bindings: [],
               payload: nil, aliases: [], variant: nil)
        COLLECTION::InformationNode.new(
          id: id, kind: kind, title: title,
          identity: COLLECTION::Identity.new(canonical: canonical, aliases: aliases),
          variant: variant || variant_of,
          source_bindings: bindings,
          payload: payload,
          metadata: metadata.merge("collection" => @collection),
        ).tap { |built| @nodes << built }
      end

      def variant_of(edition: edition_value, language: locale, stage: "in-force")
        lang = language.to_s.empty? ? locale : language
        COLLECTION::Variant.new(edition: edition, locale: lang, language: lang,
                                script: "Latn", stage: stage, direction: "ltr")
      end

      def binding(path:, locator:, line: nil)
        COLLECTION::SourceBinding.new(adapter: "descriptor", root: ".",
                                      path: path.to_s, locator: locator, line: line)
      end

      def contains(from, to, order:, role:)
        @relations << COLLECTION::Relation.new(
          type: "contains", from: from.id, to: to.id, order: order, role: role,
        )
      end

      # --- spine ------------------------------------------------------------

      def build_spine
        raise ArgumentError,
              "collection-graph: parts require a bibdata collection record" unless @bibdata

        publication = build_publication
        edition_node = build_edition(publication)
        part_nodes = @parts.each_with_index.map do |record, index|
          build_part(record, edition_node, index + 1)
        end
        @documents.each do |set|
          attach_documents(set, find_part(set, part_nodes) || edition_node)
        end
      end

      def build_publication
        node(id: node_id(@collection), kind: "publication",
             title: main_title(@bibdata), canonical: canonical,
             metadata: {
               "docidentifier" => identifier_of(@bibdata),
               "document_title" => intro_title(@bibdata),
               "edition" => edition_value,
               "published_date" => published_date(@bibdata),
               "organization" => organization_name,
             })
      end

      # the edition tier carries the edition, not the publication's long
      # title again (the publication node already holds it)
      def build_edition(publication)
        edition_node = node(
          id: node_id("edition", edition_value), kind: "edition",
          title: "Edition #{edition_value}",
          canonical: canonical("edition", edition_value),
          metadata: {
            "collection_identifier" => main_title(@bibdata),
            "document_title" => intro_title(@bibdata),
            "docidentifier" => identifier_of(@bibdata),
            "edition" => edition_value,
            "published_date" => published_date(@bibdata),
          },
        )
        contains(publication, edition_node, order: 1, role: "edition")
        edition_node
      end

      def build_part(record, edition_node, order)
        number = part_number(record)
        key = number.empty? ? slug(identifier_of(record)) : number.downcase
        title = main_title(record)
        title = "Part #{number}: #{title}" unless number.empty? || title.start_with?("Part ")
        part_node = node(
          id: node_id("part", key), kind: "part", title: title,
          canonical: canonical("part", key),
          metadata: {
            "part" => key, "partnumber" => number,
            "collection_identifier" => identifier_of(record),
            "docidentifier" => identifier_of(record),
            "document_title" => intro_title(record),
            "edition" => record.edition&.content.to_s,
            "published_date" => published_date(record),
          },
          # the variant's edition is the collection edition (the part
          # record's own edition stays in metadata: it is the part's
          # standard edition, not the collection's scope)
          variant: variant_of(edition: edition_value,
                              language: language_of(record)),
        )
        contains(edition_node, part_node, order: order, role: "part")
        part_node
      end

      # --- flat collection ---------------------------------------------------

      # a flat collection has no spine: each document is a `document` node
      # in declaration order, under the publication node when a collection
      # record was supplied, otherwise at the root
      def build_flat
        publication = @bibdata ? build_publication : nil
        order = 0
        @documents.each do |set|
          documents_of(set).each do |child|
            next unless document_model?(child)

            order += 1
            document_node = build_document_node(child, order)
            contains(publication, document_node, order: order,
                     role: "document") if publication
            attach_document(document_node, child)
          end
        end
      end

      def build_document_node(child, order)
        document = child.content
        header = header_attributes(document)
        identifier = document_identifier(header)
        key = document_key(child, header)
        node(
          id: node_id("document", key), kind: "document",
          title: document_title(document, header),
          canonical: canonical("document", key),
          metadata: document_metadata(child, header, identifier, order),
          variant: variant_of(language: header["language"].to_s),
        )
      end

      # the document header's own attributes (ceradoc CoreModel Metadata)
      def header_attributes(document)
        @header_attributes[document] ||= begin
          attrs = document.attributes
          entries = attrs ? Array(attrs.entries) : []
          entries.each_with_object({}) do |entry, map|
            key = entry.key.to_s
            next if key.empty? || entry.value.nil?

            map[key] = entry.value.to_s
          end
        end
      end

      def document_title(document, header)
        title = document.title.to_s.strip
        return title unless title.empty?

        language = header["language"].to_s
        candidates = []
        candidates << header["title-main-#{language}"] unless language.empty?
        candidates << header["title-main"]
        candidates << header["title"]
        candidates.find { |value| !value.to_s.strip.empty? }.to_s
      end

      # the document's identifying attributes: docidentifier first, then
      # docidentifierx, then the docnumber
      def document_identifier(header)
        %w[docidentifier docidentifierx docnumber].map { |key| header[key].to_s }
          .find { |value| !value.empty? }.to_s
      end

      # the document node's identity key: from the header identifier, else
      # the source target's own leaf segment
      def document_key(child, header)
        identifier = %w[docnumber docnumberx docidentifier docidentifierx]
                     .map { |key| header[key].to_s }
                     .find { |value| !value.empty? }.to_s
        key = slug(identifier).downcase
        key = slug(leaf_ref(child).to_s.split("/").last.to_s).downcase if key.empty?
        key = slug(child.id.to_s.split("/").last.to_s).downcase if key.empty?
        key
      end

      def document_metadata(child, header, identifier, order)
        metadata = {}
        DOCUMENT_ATTRIBUTE_KEYS.each do |key|
          value = header[key].to_s
          metadata[key] = value unless value.empty?
        end
        metadata["docidentifier"] = identifier unless identifier.empty?
        metadata["published_date"] ||= metadata["published-date"] if metadata["published-date"]
        metadata["manifest_index"] = order
        source_id = child.attributes["source_id"].to_s
        metadata["source_id"] = source_id unless source_id.empty?
        child.attributes.each do |key, value|
          name = key.to_s
          next if %w[source_id relative_path flavor].include?(name)
          next if metadata.key?(name)
          next unless value.is_a?(String) || value.is_a?(Numeric) ||
                      value == true || value == false

          metadata[name] = value.to_s
        end
        metadata
      end

      # --- documents ---------------------------------------------------------

      # the part a document set belongs to: the descriptor id prefixing its
      # documents' target ids (part-a/a-100 → part-a), else the expansion
      # instance's member segment; a part matches by its key or by its
      # identifier being a segment of that descriptor id
      def part_key_for(set)
        first = documents_of(set).first
        prefix = first&.attributes&.[]("source_id").to_s.split("/").first.to_s
        key = prefix.empty? ? set.id.to_s.split("/")[1].to_s : prefix
        key.sub(/\Apart-/, "")
      end

      def find_part(set, part_nodes)
        key = part_key_for(set)
        part_nodes.find do |node|
          part = node.metadata["part"].to_s
          !part.empty? && (key == part || key.include?(part))
        end
      end

      # the documents of a document set, or the single document model itself
      # (a ceradoc document's children are its attachments, not documents)
      def documents_of(set)
        set.kind.to_s == "metanorma:document-set@1" && set.children.any? ? set.children : [set]
      end

      def document_model?(child)
        child.content.is_a?(Ceradoc::CoreModel::DocumentElement)
      end

      # a part with a single document is that document: the part node carries
      # the payload and the document's clauses; otherwise every document is
      # a section node under the part (or under the edition when no part
      # matches), in descriptor order
      def attach_documents(set, parent)
        documents = documents_of(set)
        if documents.size == 1 && parent.kind.to_s == "part"
          attach_document(parent, documents.first)
          return [parent]
        end

        documents.each_with_index.map do |child, index|
          next nil unless document_model?(child)

          section_node = build_section(child.content, child, parent, index + 1)
          contains(parent, section_node, order: index + 1, role: "section")
          attach_document(section_node, child)
          section_node
        end.compact
      end

      def attach_document(node, child)
        document = child.content
        path = child.attributes["relative_path"].to_s
        node.payload = COLLECTION::PayloadReference.new(family: "document", ref: leaf_ref(child))
        node.source_bindings = [binding(path: path, locator: "document")]
        add_clauses(node, document, path)
      end

      # the leaf's target id: its data source id, or the document model's
      # own target name
      def leaf_ref(child)
        source = child.attributes["source_id"].to_s
        source.empty? ? child.id.to_s : source
      end

      def build_section(document, child, parent, order)
        leaf_id = child.attributes["source_id"].to_s
        number = document.title.to_s[/Section\s+(\d+[A-Z]?)\b/i, 1] ||
                 leaf_id.split("/").last.to_s
        key = slug(number).downcase
        key = slug(document.title.to_s.split(/\s+/, 2).first).downcase if key.empty?
        node(
          id: node_id("part", parent.metadata["part"], "section", key), kind: "section",
          title: document.title.to_s,
          canonical: canonical("part", parent.metadata["part"], "section", key),
          metadata: {
            "role" => "section", "part" => parent.metadata["part"],
            "number" => number.to_s, "heading_level" => 1,
            "manifest_index" => order,
          },
        )
      end

      def add_clauses(section_node, document, path)
        walk = lambda do |parent_node, children, depth|
          order = 0
          children.each do |child|
            next unless child.class.name.end_with?("SectionElement")

            anchor = child.id.to_s
            number = child.title.to_s.split(/\s+/, 2).first.to_s
            key = anchor.empty? ? child.title.to_s : anchor
            # clause ids and identities are qualified by their part and
            # section (and parent clause): clause titles repeat across parts
            clause_id, clause_canonical =
              if parent_node.kind.to_s == "section"
                [node_id("part", section_node.metadata["part"], "section",
                         section_node.metadata["number"], "clause", key),
                 canonical("part", section_node.metadata["part"],
                           section_node.metadata["number"], "clause", key)]
              else
                ["#{parent_node.id}-#{slug(key)}",
                 "#{parent_node.identity.canonical}:#{key}"]
              end
            metadata = {
              "anchor" => anchor, "number" => number,
              "heading_level" => depth,
              "source_order" => order + 1,
            }
            if section_node.kind.to_s == "section"
              metadata["part"] = section_node.metadata["part"]
              metadata["section"] = section_node.metadata["number"]
            end
            clause_node = node(
              id: clause_id, kind: "clause", title: child.title.to_s,
              canonical: clause_canonical,
              aliases: anchor.empty? ? [] : [anchor],
              metadata: metadata,
              bindings: [binding(path: path, locator: "anchor:#{anchor}")],
            )
            order += 1
            contains(parent_node, clause_node, order: order,
                     role: depth >= 4 ? "subclause" : "clause")
            walk.call(clause_node, Array(child.children), depth + 1)
          end
        end
        walk.call(section_node, Array(document.children), 2)
      end
    end
  end
end
