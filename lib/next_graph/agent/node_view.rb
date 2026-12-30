# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Agent
    # A typed relation view of a node: the node-contract relation type
    # (contains / spine / resolves / cites / derived-from / attaches), its
    # target node reference, role and order.
    class RelationView < Lutaml::Model::Serializable
      attribute :type, :string
      attribute :target, :string
      attribute :role, :string
      attribute :order, :integer

      key_value do
        map "type", to: :type
        map "target", to: :target
        map "role", to: :role
        map "order", to: :order
      end

      def self.from_relation(relation)
        new(type: relation.type.to_s, target: relation.target_id.to_s,
            role: relation.role, order: relation.order)
      end
    end

    # One ancestor in a node's structural context (id, kind, title, stable
    # address).
    class AncestorView < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :title, :string
      attribute :address, :string

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "title", to: :title
        map "address", to: :address
      end
    end

    # The node-level retrieval output: a node's title, stable address,
    # identity fields, variant, attributes, typed relations, structural
    # context (ancestors) and payload reference — built from a projection
    # node (resolve/query) or an OutputModel entry (evaluate).
    class NodeView < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :family, :string
      attribute :address, :string
      attribute :title, :string
      attribute :aliases, :string, collection: true, default: -> { [] }
      attribute :variant, VariantRecord
      attribute :content_hash, :string
      attribute :attributes, :hash
      attribute :relations, RelationView, collection: true, default: -> { [] }
      attribute :ancestors, AncestorView, collection: true, default: -> { [] }
      attribute :payload, PayloadRecord
      attribute :derived, :hash

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "family", to: :family
        map "address", to: :address
        map "title", to: :title
        map "aliases", to: :aliases
        map "variant", to: :variant
        map "content_hash", to: :content_hash
        map "attributes", to: :attributes
        map "relations", to: :relations
        map "ancestors", to: :ancestors
        map "payload", to: :payload
        map "derived", to: :derived
      end

      # build the view of a projection node (Projection::Node); +records+
      # maps node id → snapshot NodeRecord (payload), +nodes+ maps node id →
      # Projection::Node (ancestor addresses and titles)
      def self.from_node(node, records: {}, nodes: {})
        record = records[node.id.to_s]
        new(
          id: node.id,
          kind: node.kind,
          family: node.family&.name,
          address: node.address,
          title: node.title,
          aliases: Array(node.aliases).map(&:to_s),
          variant: VariantRecord.from_values(node.variants),
          content_hash: node.content_hash,
          attributes: node.attributes,
          relations: Array(node.contract.relations).map { |item| RelationView.from_relation(item) },
          ancestors: ancestor_views(node.ancestors, nodes),
          payload: record&.payload,
        )
      end

      # build the view of an OutputModel entry (evaluate)
      def self.from_entry(entry, records: {})
        record = records[entry.id.to_s]
        new(
          id: entry.id,
          kind: entry.kind,
          family: entry.family,
          address: entry.address,
          title: entry.title,
          aliases: Array(entry.aliases),
          variant: VariantRecord.from_values(entry.variant),
          content_hash: entry.content_hash,
          attributes: entry.attributes,
          relations: Array(entry.relations).map { |item| RelationView.from_hash(item) },
          ancestors: Array(entry.ancestors).map { |item| AncestorView.from_hash(item) },
          payload: record&.payload,
          derived: entry.derived.nil? || entry.derived.empty? ? nil : entry.derived,
        )
      end

      # build the view of a snapshot NodeRecord (a node without a projection
      # contract: family via the node-family registry, no context)
      def self.from_record(record)
        family = NodeFamilies.family_for_node_kind(record.kind.to_s)
        new(
          id: record.id,
          kind: record.kind,
          family: family&.name,
          address: record.address,
          title: record.title,
          aliases: Array(record.aliases),
          variant: record.variant,
          content_hash: record.content_hash,
          attributes: record.attributes,
          payload: record.payload,
        )
      end

      def self.ancestor_views(ancestors, nodes)
        Array(ancestors).map do |ancestor|
          wrapped = nodes[ancestor.id.to_s]
          if wrapped
            AncestorView.new(id: wrapped.id, kind: wrapped.kind,
                             title: wrapped.title, address: wrapped.address)
          else
            AncestorView.new(id: ancestor.id.to_s, kind: ancestor.kind.to_s,
                             title: ancestor.title.to_s)
          end
        end
      end
      private_class_method :ancestor_views
    end
  end
end
