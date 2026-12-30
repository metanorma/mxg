# frozen_string_literal: true

module NextGraph
  module NodeAdapters
    # The model tree expanded into node contracts (#14): unzip (expand)
    # explodes a typed model tree into a NodeTree of NodeContract nodes —
    # each carrying the typed model as its payload, its stable identity,
    # attributes, variants, validation and provenance, and typed contains
    # relations to its children — so a view can select at any grain.
    # zip (collapse) recombines selected nodes into a tree, preserving the
    # typed payloads and the node-contract fields; a tree's #model returns
    # the typed model container (or the adapter's composed container).
    class NodeTree
      include Enumerable

      # One node of an expanded model tree: its node contract plus child
      # nodes (and a back-pointer to its parent, used when re-nesting a
      # selected subset).
      class Node
        attr_reader :contract, :children
        attr_accessor :parent

        def initialize(contract:, children: [])
          @contract = contract
          @children = Array(children)
          @children.each { |child| child.parent = self }
          @parent = nil
        end

        def id = contract.id
        def kind = contract.kind
        def address = contract.address
        def payload = contract.payload
        alias model payload

        def each(&block)
          return enum_for(:each) unless block

          yield contract
          children.each { |child| child.each(&block) }
        end

        def to_report
          {
            "contract" => contract.to_report,
            "children" => children.map(&:to_report),
          }
        end
      end

      attr_reader :adapter, :roots

      def initialize(adapter:, roots:)
        @adapter = adapter
        @roots = Array(roots)
      end

      class << self
        # explode a typed model tree into node contracts: the root contract
        # and every typed child model (through its own family adapter)
        def unzip(model, adapter: nil, family: nil, kind: nil, path: nil, **)
          adapter ||= NodeAdapters.for_model(model, kind: kind)
          unless adapter
            raise GraphResolutionError,
                  "cannot unzip #{model.class}: no node adapter is registered"
          end
          contract = adapter.contract(
            model, family: family, kind: kind, path: path,
          )
          base_path = contract.id.to_s
          node = build_node(model, contract, adapter: adapter, path: base_path)
          new(adapter: adapter, roots: [node])
        end
        alias expand unzip

        # combine the selected nodes (NodeContract, Node, or typed models)
        # into one NodeTree, re-nesting selected descendants under their
        # nearest selected ancestor and preserving the typed payloads
        def zip(nodes, adapter: nil, **)
          items = Array(nodes).flat_map { |item| normalize_zip_item(item) }
          return new(adapter: adapter, roots: []) if items.empty?

          contracts = items.map(&:contract)
          selected = {}
          contracts.each { |contract| selected[contract.object_id] = true }
          parent_of = parent_map(items, contracts, selected)
          children_by_parent = Hash.new { |hash, key| hash[key] = [] }
          roots = []
          contracts.each do |contract|
            parent = parent_of[contract.object_id]
            if parent
              children_by_parent[parent.object_id] << contract
            else
              roots << contract
            end
          end
          # a malformed contains cycle has no root: promote every node so
          # nothing is dropped
          roots = contracts if roots.empty?
          seen = {}
          root_nodes = roots.filter_map do |contract|
            build_zip_node(contract, children_by_parent, seen)
          end
          new(adapter: adapter || first_adapter(contracts), roots: root_nodes)
        end
        alias collapse zip

        private

        def normalize_zip_item(item)
          case item
          when Node then [item]
          when NodeContract then [Node.new(contract: item)]
          else unzip(item).roots
          end
        end

        # the nearest selected ancestor: the tree parent when the items
        # came from an expanded tree, else the selected contract whose
        # contains relation targets the node (flat contracts)
        def parent_map(items, contracts, selected)
          parent_of = {}
          items.each do |item|
            ancestor = item.parent
            while ancestor
              if selected[ancestor.contract.object_id]
                parent_of[item.contract.object_id] = ancestor.contract
                break
              end
              ancestor = ancestor.parent
            end
          end
          contracts.each do |contract|
            next if parent_of.key?(contract.object_id)

            parent = contracts.find do |candidate|
              candidate != contract && contains_target?(candidate, contract)
            end
            parent_of[contract.object_id] = parent if parent
          end
          parent_of
        end

        def contains_target?(parent, child)
          Array(parent.relations).any? do |relation|
            relation.type.to_s == "contains" &&
              (relation.target_id.to_s == child.id.to_s ||
               relation.target_id.to_s == child.address.to_s)
          end
        end

        def build_zip_node(contract, children_by_parent, seen)
          return nil if seen[contract.object_id]

          seen[contract.object_id] = true
          children = order_children(
            contract, children_by_parent[contract.object_id],
          )
          built = children.filter_map do |child|
            build_zip_node(child, children_by_parent, seen)
          end
          Node.new(contract: contract, children: built)
        end

        # order a parent's selected children by the contains relation order
        def order_children(parent, children)
          orders = {}
          Array(parent.relations).each do |relation|
            next unless relation.type.to_s == "contains"

            orders[relation.target_id.to_s] ||= relation.order.to_i
          end
          children.each_with_index.sort_by do |child, index|
            order = orders[child.id.to_s]
            [order.nil? ? Float::INFINITY : order, index]
          end.map(&:first)
        end

        def first_adapter(contracts)
          payload = contracts.find { |contract| !contract.payload.nil? }&.payload
          payload ? NodeAdapters.for_model(payload) : nil
        end

        def build_node(model, contract, adapter:, path:)
          children = adapter.children(model).each_with_index.filter_map do |child, index|
            child_adapter = NodeAdapters.for_model(child)
            next unless child_adapter

            hint = adapter.child_kind_hint(child, model)
            child_path = NodeAdapters::Base.child_path_for(path, index)
            child_contract = child_adapter.contract(
              child, kind: hint, path: child_path,
            )
            build_node(child, child_contract, adapter: child_adapter,
                       path: child_contract.id.to_s)
          end
          Node.new(contract: contract, children: children)
        end
      end

      def root
        @roots.first
      end

      def each(&block)
        return enum_for(:each) unless block

        @roots.each { |root_node| root_node.each(&block) }
      end

      # the flattened node contracts in pre-order
      def contracts
        @contracts ||= begin
          list = []
          each { |contract| list << contract }
          list
        end
      end
      alias nodes contracts

      def size
        contracts.size
      end

      # resolve a node by id or stable address; with a block, the
      # Enumerable#find over the node contracts
      def find(reference = nil, &block)
        return contracts.find(&block) if block

        key = reference.to_s
        contracts.find do |contract|
          contract.id.to_s == key || contract.address.to_s == key
        end
      end
      alias [] find

      # the typed payload models in tree order
      def models
        contracts.map(&:payload)
      end

      # the root payload when the tree has one root; multiple selected
      # roots are composed through the adapter's typed container
      def model
        return nil if @roots.empty?
        return @roots.first.payload if @roots.size == 1

        payloads = @roots.map(&:payload)
        @adapter ? @adapter.compose(payloads) : payloads
      end
      alias payload model

      def contract
        root&.contract
      end

      # collapse this tree (or a selected subset) to its typed model
      def zip(selected = nil)
        return model if selected.nil?

        self.class.zip(selected, adapter: adapter).model
      end
      alias collapse zip

      def to_report
        {
          "schema_version" => NodeContract::SCHEMA_VERSION,
          "adapter" => adapter&.adapter_name,
          "count" => size,
          "roots" => @roots.map(&:to_report),
        }
      end
    end
  end

  # the top-level name of the model-tree expand/collapse class
  NodeTree = NodeAdapters::NodeTree
end
