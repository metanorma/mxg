# frozen_string_literal: true

require "ceradoc"
require "digest"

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

      # a clause heading's own numbering: a leading number token written
      # into the heading caption (A-101, A-101.1, 7.3, 3.2.1)
      CLAUSE_NUMBER_TOKEN =
        /\A([A-Z]{1,3}-\d+(?:\.\d+)*[A-Za-z]?|\d+(?:\.\d+)*[A-Za-z]?)(?=\s|\z)/

      # a terms-and-definitions container: its nested headings are term
      # entries, not clauses
      TERMS_TITLE = /\Aterms?\b.*\bdefinitions?\b/i

      # a bounded clause id segment (the authored anchor truncated, or the
      # digest of the qualified clause path when the heading has no anchor)
      MAX_CLAUSE_KEY = 64
      CLAUSE_DIGEST_LENGTH = 12

      def initialize(bibdata: nil, parts: nil, documents: [], collection: "",
                     edition: nil, schema_sets: [])
        @bibdata = bibdata
        @parts = Array(parts)
        @documents = Array(documents)
        @collection = collection.to_s
        @edition = edition.to_s
        @schema_sets = Array(schema_sets)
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
        add_schema_sets
        demote_shared_aliases
        COLLECTION::Graph.new(nodes: @nodes, relations: @relations,
                              metadata: graph_metadata)
      end

      private

      # an anchor is an identity alias only when it is unique in the
      # collection: document-local anchors that repeat across documents
      # (scope, introduction, …) stay in metadata.anchor. A document's own
      # identity aliases (declared aliases, header identifiers) are kept on
      # the document node: an alias claimed by two documents stays on both
      # and the graph's validate reports the conflict.
      def demote_shared_aliases
        counts = Hash.new(0)
        @nodes.each do |n|
          next if document_node?(n)

          Array(n.identity.aliases).each { |a| counts[a] += 1 }
        end
        @nodes.each do |n|
          next if document_node?(n)

          n.identity.aliases = Array(n.identity.aliases).reject { |a| counts[a] > 1 }
        end
      end

      def document_node?(node)
        %w[document section].include?(node.kind.to_s)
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

      # the part number of a record's identifier: the identifier is parsed
      # with the PubID grammar its docidentifier type names (an IHO record's
      # `type: iho` identifier "IHO S-4 Part A" parses to part "A")
      def part_number(record)
        return "" unless record

        Array(record.docidentifier).each do |identifier|
          number = pubid_part_number(identifier)
          return number unless number.empty?
        end
        ""
      end

      def pubid_part_number(identifier)
        require "pubid"

        type = identifier.type.to_s
        return "" if type.empty?

        flavor = Pubid::TypeResolver.flavor_module(type)
        return "" unless flavor

        parsed = flavor.parse(identifier.content.to_s)
        parsed.part.to_s
      rescue StandardError
        ""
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
          aliases: document_aliases(child, header),
          metadata: document_metadata(child, header, identifier, order),
          variant: variant_of(language: header["language"].to_s),
        )
      end

      # the document's identity aliases: the declared aliases and the
      # document header's identifiers
      def document_aliases(child, header)
        (Array(child.aliases) + [header["docidentifier"], header["docidentifierx"]])
          .map { |value| value.to_s.strip }.reject(&:empty?).uniq
      end

      # the document header's own attributes (ceradoc CoreModel Metadata)
      def header_attributes(document)
        @header_attributes[document] ||= begin
          attrs = document.attributes
          entries = attrs ? Array(attrs.entries) : []
          entries.each_with_object({}) do |entry, map|
            key = entry.key.to_s
            next if key.empty?

            map[key] = entry.value.nil? ? "" : entry.value.to_s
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
      # identifier being a segment of that descriptor id (a segment match,
      # so part "50" does not claim the descriptor "iso-10303-501")
      def part_key_for(set)
        first = documents_of(set).first
        prefix = first&.attributes&.[]("source_id").to_s.split("/").first.to_s
        key = prefix.empty? ? set.id.to_s.split("/")[1].to_s : prefix
        key.sub(/\Apart-/, "")
      end

      def find_part(set, part_nodes)
        key = part_key_for(set)
        segments = key.split(/[^A-Za-z0-9.]+/)
        part_nodes.find do |node|
          part = node.metadata["part"].to_s
          !part.empty? && (key == part || segments.include?(part))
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
          aliases: document_aliases(child, header_attributes(document)),
          metadata: {
            "role" => "section", "part" => parent.metadata["part"],
            "number" => number.to_s, "heading_level" => 1,
            "manifest_index" => order,
          },
        )
      end

      def add_clauses(section_node, document, path)
        generated = generated_section_ids(document)
        header = header_attributes(document)
        counters = sectnums?(header) ? {} : nil
        walk = lambda do |parent_node, children, depth, ancestor_titles|
          order = 0
          used_keys = {}
          children.each do |child|
            next unless section_element?(child)

            attributes = section_attributes(child)
            next if discrete_section?(attributes)

            anchor = authored_anchor(child, generated)
            titles = ancestor_titles + [child.title.to_s]
            number = clause_number(child, attributes, counters, depth, anchor)
            key = unique_clause_key(clause_key(anchor, section_node, titles),
                                    used_keys)
            clause_id, clause_canonical = clause_ids(section_node, parent_node, key)
            metadata = {
              "anchor" => anchor,
              "heading_level" => depth,
              "source_order" => order + 1,
            }
            # the source document model element's id: the typed presentation
            # model carries the same id for the clause (the fragment locator
            # for clause pages, including headings without an authored anchor)
            model_id = child.id.to_s
            metadata["model_id"] = model_id unless model_id.empty?
            metadata["number"] = number unless number.to_s.empty?
            if section_node.kind.to_s == "section"
              metadata["part"] = section_node.metadata["part"]
              metadata["section"] = section_node.metadata["number"]
            end
            locator = anchor.empty? ? "section:#{slug(child.title)}" : "anchor:#{anchor}"
            clause_node = node(
              id: clause_id, kind: "clause", title: child.title.to_s,
              canonical: clause_canonical,
              aliases: anchor.empty? ? [] : [anchor],
              metadata: metadata,
              bindings: [binding(path: path, locator: locator)],
            )
            order += 1
            contains(parent_node, clause_node, order: order,
                     role: depth >= 4 ? "subclause" : "clause")
            # a terms-and-definitions container's nested headings are term
            # entries, not clauses: do not walk into them
            next if terms_container?(child, attributes)

            walk.call(clause_node, Array(child.children), depth + 1, titles)
          end
        end
        walk.call(section_node, Array(document.children), 2, [])
      end

      def section_element?(child)
        child.is_a?(Ceradoc::CoreModel::SectionElement)
      end

      def section_attributes(child)
        attrs = child.attributes
        return {} unless attrs

        Array(attrs.entries).each_with_object({}) do |entry, map|
          key = entry.key.to_s
          next if key.empty?

          map[key] = entry.value.to_s
        end
      end

      def discrete_section?(attributes)
        %w[discrete float].include?(attributes["style"].to_s)
      end

      def terms_container?(child, attributes)
        heading = attributes["heading"].to_s
        return true if heading.match?(TERMS_TITLE)

        style = attributes["style"].to_s
        return true if %w[terms glossary].include?(style.downcase)

        child.title.to_s.strip.match?(TERMS_TITLE)
      end

      # the section ids ceradoc generated from the headings: only ids the
      # source authored are anchors
      def generated_section_ids(document)
        walk = lambda do |node, parent_id|
          Array(node.children).grep(Ceradoc::CoreModel::SectionElement)
            .each_with_object([]) do |section, ids|
              auto = Ceradoc::CoreModel::IdGenerator.generate_from_title(
                section.title, parent_id: parent_id,
              )
              ids << section.id.to_s if section.id && section.id.to_s == auto
              ids.concat(walk.call(section, section.id))
            end
        end
        walk.call(document, nil).each_with_object({}) { |id, seen| seen[id] = true }
      end

      def authored_anchor(child, generated)
        id = child.id.to_s
        (id.empty? || generated[id]) ? "" : id
      end

      # the clause's number, when the document itself has one: an explicit
      # section number attribute, a number token written into the heading
      # caption (IHO's authored A-101), or the document's own structural
      # numbering when it declares sectnums; otherwise omitted
      def clause_number(child, attributes, counters, depth, anchor)
        explicit = attributes["number"].to_s.strip
        return explicit unless explicit.empty?

        number_anchor = anchor.match?(/\A[A-Z]{1,3}-\d+(?:\.\d+)*[A-Za-z]?\z|\A\d+(?:\.\d+)*[A-Za-z]?\z/)
        return anchor if number_anchor

        token = child.title.to_s.match(CLAUSE_NUMBER_TOKEN)
        return token[1] if token

        return "" if counters.nil?

        level = child.level.to_i
        level = depth if level <= 0
        counters[level] = counters[level].to_i + 1
        counters.delete_if { |key, _| key > level }
        parts = (counters.keys.min..level).filter_map { |key| counters[key] }
        parts.join(".")
      end

      def sectnums?(header)
        value = header["sectnums"]
        !value.nil? && !%w[false 0].include?(value.to_s.downcase)
      end

      # a bounded, stable clause key: the authored anchor when present,
      # otherwise a digest of the qualified clause path
      def clause_key(anchor, section_node, titles)
        unless anchor.empty?
          return bounded_anchor_key(slug(anchor))
        end

        Digest::SHA256.hexdigest(
          [section_node.identity.canonical, titles.join(" / ")].join("\0"),
        )[0, CLAUSE_DIGEST_LENGTH]
      end

      # the anchor's key: the slug when it fits, else a slug prefix plus a
      # digest of the full anchor — two long anchors sharing a prefix
      # (…item_identified_representation vs …item_identified_representation_usage)
      # must not collapse to one truncated key
      def bounded_anchor_key(slug)
        trimmed = slug.gsub(/-+\z/, "")
        return trimmed if trimmed.length <= MAX_CLAUSE_KEY

        digest = Digest::SHA256.hexdigest(slug)[0, CLAUSE_DIGEST_LENGTH]
        prefix = trimmed[0, MAX_CLAUSE_KEY - CLAUSE_DIGEST_LENGTH - 1]
                   .gsub(/-+\z/, "")
        "#{prefix}-#{digest}"
      end

      # a sibling clause key is unique under its parent: a repeated anchor
      # or heading path gets a numbered suffix
      def unique_clause_key(key, used)
        candidate = key
        n = 2
        while used[candidate]
          candidate = "#{key}-#{n}"
          n += 1
        end
        used[candidate] = true
        candidate
      end

      # --- schema sets (#91) -------------------------------------------------

      # Schema sets (parts 44-49 in the SMOL sample) are first-class nodes:
      # a schema-set node per manifest/schema-doc/plain-schema group, with a
      # schema-document node per schema and the schema docs / plain schemas
      # attachment paths recorded on the nodes. The compiled schema documents
      # remain separate HTML payloads keyed by their source_id.
      def add_schema_sets
        return if @schema_sets.empty?

        attachments = NextGraph::SchemaAttachments.new(@schema_sets)
        attachments.groups.sort_by { |key, _| key.to_s }.each do |key, group|
          add_schema_set(attachments, key, group)
        end
      end

      def add_schema_set(attachments, key, group)
        number = key.to_s.scan(/\d+/).last
        title = number ? "ISO 10303-#{number} schema set" : "Schema set #{key}"
        schema_ids = attachments.schema_ids(group)
        metadata = {
          "schema_set" => key.to_s,
          "heading_level" => 1,
          "schema_count" => schema_ids.size.to_s,
          "schema_document_count" => Array(group[:docs]).size.to_s,
          "plain_schema_count" => Array(group[:plain]).size.to_s,
        }
        metadata["number"] = number if number
        metadata["schema_ids"] = schema_ids.join(" ") unless schema_ids.empty?
        metadata["schema_documents"] = Array(group[:docs]).map do |doc|
          {
            "schema_id" => doc[:schema_id].to_s,
            "relative_path" => "schema_docs/#{doc[:relative_path]}",
            "source_id" => doc[:source_id].to_s,
          }
        end
        metadata["plain_schemas"] = Array(group[:plain]).map do |item|
          {
            "schema_id" => item[:schema_id].to_s,
            "relative_path" => "plain_schemas/#{item[:relative_path]}",
          }
        end
        bindings = Array(group[:manifests]).filter_map do |manifest|
          path = manifest["path"].to_s
          next if path.empty?

          binding(path: path, locator: "schema-manifest")
        end
        set_node = node(
          id: node_id("schema-set", key), kind: "schema-set", title: title,
          canonical: canonical("schema-set", key), metadata: metadata,
          bindings: bindings,
        )
        parent = schema_parent(number)
        if parent
          contains(parent, set_node, order: next_child_order(parent),
                   role: "schema-set")
        end
        add_schema_documents(set_node, key, group, schema_ids)
      end

      def add_schema_documents(set_node, key, group, schema_ids)
        docs = Array(group[:docs]).each_with_object({}) do |doc, map|
          map[doc[:schema_id].to_s] ||= doc
        end
        schema_ids.each_with_index do |schema_id, index|
          doc = docs[schema_id]
          plain = Array(group[:plain]).find do |item|
            item[:schema_id].to_s == schema_id
          end
          metadata = {
            "schema_set" => key.to_s,
            "schema_id" => schema_id,
          }
          if doc
            metadata["relative_path"] = "schema_docs/#{doc[:relative_path]}"
            metadata["source_id"] = doc[:source_id].to_s unless doc[:source_id].to_s.empty?
          end
          if plain
            metadata["plain_schema"] = "plain_schemas/#{plain[:relative_path]}"
          end
          payload = if doc && !doc[:source_id].to_s.empty?
                      COLLECTION::PayloadReference.new(
                        family: "document", ref: doc[:source_id].to_s,
                      )
                    end
          doc_node = node(
            id: node_id("schema-document", key, schema_id),
            kind: "schema-document", title: schema_id,
            canonical: canonical("schema-document", key, schema_id),
            metadata: metadata, payload: payload,
          )
          contains(set_node, doc_node, order: index + 1,
                   role: "schema-document")
        end
      end

      # the part node for this part number when the set belongs to a built
      # part, else the edition (schema sets of parts without a document) or
      # publication
      def schema_parent(number)
        if number
          part = @nodes.find do |item|
            item.kind.to_s == "part" &&
              item.metadata["partnumber"].to_s == number.to_s
          end
          return part if part

          part = @nodes.find do |item|
            item.kind.to_s == "part" && item.metadata["part"].to_s == number.to_s
          end
          return part if part
        end
        @nodes.find { |item| item.kind.to_s == "edition" } ||
          @nodes.find { |item| item.kind.to_s == "publication" } ||
          @nodes.find { |item| item.kind.to_s == "document" }
      end

      def next_child_order(parent)
        @relations.select { |relation| relation.from == parent.id }
                  .map { |relation| relation.order.to_i }.max.to_i + 1
      end

      def clause_ids(section_node, parent_node, key)
        if section_node.kind.to_s == "section" && parent_node.kind.to_s == "section"
          [node_id("part", section_node.metadata["part"], "section",
                   section_node.metadata["number"], "clause", key),
           canonical("part", section_node.metadata["part"],
                     section_node.metadata["number"], "clause", key)]
        elsif section_node.kind.to_s == "section"
          ["#{parent_node.id}-#{slug(key)}",
           "#{parent_node.identity.canonical}:#{key}"]
        elsif section_node.kind.to_s == "document"
          ["#{section_node.id}-clause-#{key}",
           "#{section_node.identity.canonical}:clause:#{key}"]
        else
          ["#{parent_node.id}-clause-#{key}",
           "#{parent_node.identity.canonical}:clause:#{key}"]
        end
      end
    end
  end
end
