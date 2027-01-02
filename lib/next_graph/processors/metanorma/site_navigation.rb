# frozen_string_literal: true

module NextGraph
  class MetanormaProcessor < Processor
    # Assembles the site navigation tree from the site method's structured
    # `nav` argument over the built SiteModel: groups render in priority
    # order, an explicit `documents:` list sets the order inside a group and
    # `where:` fills the rest in the group's `order`; a document appears once,
    # in the highest-priority group that selects it, and a document's
    # routable descendants nest under it.
    class SiteNavigation
      def initialize(model:, graph:, nav:)
        @model = model
        @graph = graph
        @nav = nav
      end

      def build
        base = Array(@model.navigation).find { |tree| tree.variant.to_s.empty? } ||
               Array(@model.navigation).first
        id = base&.id.to_s
        id = "navigation" if id.empty?
        title = base&.title.to_s
        title = "Navigation" if title.empty?
        [Metanorma::Document::SiteBundle::NavigationTree.new(
          id: id, title: title, variant: nil, entries: group_entries
        )]
      end

      private

      def group_entries
        entries = Array(@model.view_entries)
        documents = entries.select { |entry| entry.node_type.to_s == "document" }
        candidates = documents.empty? ? entries : documents
        nodes = entries.each_with_object({}) do |entry, map|
          map[entry.id.to_s] = node_for(entry)
        end
        claimed = {}
        groups = nav_groups.each_with_index.sort_by do |group, index|
          [group_priority(group), index]
        end.map(&:first)
        groups.filter_map do |group|
          selected = select_group(group, candidates, nodes, claimed)
          next if selected.empty?

          build_group(group, selected, entries, nodes)
        end
      end

      def nav_groups
        groups = option_value(@nav, "groups")
        Array(groups)
      end

      def select_group(group, candidates, nodes, claimed)
        selected = []
        selected_ids = {}
        explicit = option_value(group, "documents")
        Array(explicit).each do |reference|
          ref = reference.to_s
          next if ref.empty?

          entry = candidates.find do |candidate|
            id = candidate.id.to_s
            !claimed[id] && !selected_ids[id] &&
              matches_document?(candidate, nodes[id], ref)
          end
          next unless entry

          selected << entry
          selected_ids[entry.id.to_s] = true
        end

        where = option_value(group, "where")
        if where
          remaining = candidates.reject do |entry|
            id = entry.id.to_s
            claimed[id] || selected_ids[id]
          end
          matched = remaining.select do |entry|
            matches_where?(entry, nodes[entry.id.to_s], where)
          end
          matched = apply_order(matched, option_value(group, "order"), nodes)
          matched.each do |entry|
            selected << entry
            selected_ids[entry.id.to_s] = true
          end
        end

        selected.each { |entry| claimed[entry.id.to_s] = true }
        selected
      end

      def group_priority(group)
        value = option_value(group, "priority")
        return value if value.is_a?(Integer)
        return value.to_i if value.to_s.match?(/\A-?\d+\z/)

        Float::INFINITY
      end

      def matches_document?(entry, node, reference)
        keys = [entry.id, entry.anchor, entry.route, entry.canonical_identity,
                entry.payload&.ref].compact.map(&:to_s)
        if node
          keys << node.id.to_s
          keys << node.canonical_id.to_s
          keys.concat(Array(node.aliases).map(&:to_s))
          keys << node.payload&.ref.to_s
        end
        keys.include?(reference)
      end

      def matches_where?(entry, node, where)
        pairs = record_pairs(where)
        return true if pairs.empty?

        pairs.all? do |key, expected|
          value_matches?(document_value(entry, node, key), expected)
        end
      end

      def value_matches?(actual, expected)
        return false if actual.nil?

        if expected.is_a?(Array)
          expected.map(&:to_s).include?(actual.to_s)
        else
          actual.to_s == expected.to_s
        end
      end

      def apply_order(entries, order, nodes)
        by = option_value(order, "by").to_s
        return entries if by.empty?

        entries.each_with_index.sort_by do |entry, index|
          value = document_value(entry, nodes[entry.id.to_s], by).to_s
          [value.empty? ? 1 : 0, sort_value(value), index]
        end.map(&:first)
      end

      def sort_value(text)
        if text.match?(/\A-?\d+(?:\.\d+)?\z/)
          [0, text.to_f, ""]
        else
          [1, 0.0, text.downcase]
        end
      end

      def document_value(entry, node, key)
        name = key.to_s
        if node
          value = node.metadata_value(name)
          return value unless value.nil? || value.to_s.strip.empty?

          return node.title.to_s if name == "title"
          return node.id.to_s if name == "id"
          return node.kind.to_s if name == "kind"
        end
        case name
        when "title" then entry.title.to_s
        when "id" then entry.id.to_s
        when "kind" then entry.node_type.to_s
        else ""
        end
      end

      def build_group(group, selected, entries, nodes)
        name = option_value(group, "name").to_s
        name = "Group" if name.empty?
        children = selected.map do |entry|
          node = nodes[entry.id.to_s]
          navigation_entry(entry, node,
                           document_children(entry, entries, nodes))
        end
        Metanorma::Document::SiteBundle::NavigationEntry.new(
          label: name, title: name, kind: "group", children: children,
        )
      end

      def document_children(document_entry, entries, nodes)
        document_id = document_entry.id.to_s
        descendants = entries.select do |entry|
          next false if entry.id.to_s == document_id
          next false if entry.node_type.to_s == "document"

          ancestor_ids = Array(entry.ancestors).map(&:to_s)
          breadcrumb_ids = Array(entry.breadcrumb).map { |crumb| crumb.id.to_s }
          ancestor_ids.include?(document_id) ||
            breadcrumb_ids.include?(document_id)
        end
        return [] if descendants.empty?

        build_descendant_tree(document_id, descendants, nodes)
      end

      def build_descendant_tree(document_id, descendants, nodes)
        roots = []
        built = {}
        ordered = descendants.each_with_index.sort_by do |entry, index|
          [Array(entry.ancestors).length, index]
        end.map(&:first)
        ordered.each do |entry|
          node = navigation_entry(entry, nodes[entry.id.to_s], [])
          parent_id = entry.parent_id.to_s
          target = if parent_id == document_id
                     roots
                   elsif built[parent_id]
                     built[parent_id].children
                   else
                     ancestor = Array(entry.ancestors).map(&:to_s).reverse
                                            .find { |id| built[id] }
                     ancestor ? built[ancestor].children : roots
                   end
          target << node
          built[entry.id.to_s] = node
        end
        roots
      end

      def navigation_entry(entry, node, children)
        Metanorma::Document::SiteBundle::NavigationEntry.new(
          label: entry.title.to_s,
          title: entry.title.to_s,
          route: entry.route.to_s,
          kind: entry.node_type.to_s,
          numbering: blank_to_nil(entry.numbering),
          description: blank_to_nil(entry.description),
          identifier: metadata_text(node, %w[docidentifier docidentifierx]),
          doctype: metadata_text(node, %w[doctype]),
          status: metadata_text(node, %w[status]),
          edition: metadata_text(node, %w[edition]) || blank_to_nil(entry.edition),
          date: metadata_text(node, %w[revdate]),
          children: children,
        )
      end

      def metadata_text(node, keys)
        return nil if node.nil?

        keys.each do |key|
          value = node.metadata_value(key).to_s
          return value unless value.empty?
        end
        nil
      end

      def blank_to_nil(value)
        text = value.to_s
        text.empty? ? nil : text
      end

      def node_for(entry)
        @graph.node_by_id(entry.id.to_s) || @graph.resolve(entry.id.to_s)
      rescue StandardError
        nil
      end

      def record_pairs(value)
        case value
        when GraphRecord
          value.map { |key, item| [key.to_s, item] }
        when Hash
          value.map { |key, item| [key.to_s, item] }
        else
          []
        end
      end

      def option_value(record, key)
        pair = record_pairs(record).find { |name, _| name == key.to_s }
        pair && pair[1]
      end
    end
  end
end
