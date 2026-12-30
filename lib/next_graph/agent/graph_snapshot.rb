# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Agent
    # A typed node variant record (edition, locale, script, language, stage,
    # amendment, direction) — the variant axes of a snapshot node, mapped
    # through lutaml-model key_value mapping.
    class VariantRecord < Lutaml::Model::Serializable
      FIELDS = %w[edition locale script language stage amendment direction].freeze

      FIELDS.each { |field| attribute field.to_sym, :string }

      key_value do
        FIELDS.each { |field| map field, to: field.to_sym }
      end

      # build the record from a variant hash (string or symbol keys) or from
      # a variant object exposing the variant axes; nil when absent
      def self.from_values(values)
        case values
        when nil then nil
        when Hash
          new(**FIELDS.each_with_object({}) do |field, map|
            raw = values.key?(field) ? values[field] : values[field.to_sym]
            text = raw.to_s
            map[field.to_sym] = text unless text.empty?
          end)
        else
          new(**FIELDS.each_with_object({}) do |field, map|
            text = values.public_send(field).to_s
            map[field.to_sym] = text unless text.empty?
          end)
        end
      end

      def empty?
        FIELDS.all? { |field| public_send(field).to_s.empty? }
      end

      def key
        FIELDS.map { |field| public_send(field).to_s }
      end
    end

    # The payload reference of a snapshot node (the content-addressed body
    # the node points to, when the source model carries one).
    class PayloadRecord < Lutaml::Model::Serializable
      attribute :family, :string
      attribute :ref, :string
      attribute :media_type, :string
      attribute :digest, :string
      attribute :metadata, :hash

      key_value do
        map "family", to: :family
        map "ref", to: :ref
        map "media_type", to: :media_type
        map "digest", to: :digest
        map "metadata", to: :metadata
      end

      def self.from_reference(reference)
        return nil if reference.nil?

        new(
          family: reference.family,
          ref: reference.ref,
          media_type: reference.media_type,
          digest: reference.digest,
          metadata: GraphCanonical.value(reference.metadata || {}),
        )
      end
    end

    # One directed relation of a graph snapshot: the raw edge between node
    # ids (contains / spine / cites / resolves / derived-from / attaches).
    class RelationRecord < Lutaml::Model::Serializable
      attribute :type, :string
      attribute :from, :string
      attribute :to, :string
      attribute :order, :integer
      attribute :role, :string

      key_value do
        map "type", to: :type
        map "from", to: :from
        map "to", to: :to
        map "order", to: :order
        map "role", to: :role
      end

      def self.from_relation(relation)
        new(type: relation.type.to_s, from: relation.from.to_s,
            to: relation.to.to_s, order: relation.order, role: relation.role)
      end
    end

    # One node of a graph snapshot: its stable address, identity fields
    # (canonical, aliases, content hash), variant, title, attributes and
    # payload reference — the lossless contract fields a node retrieval and
    # a projection need.
    class NodeRecord < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :kind, :string
      attribute :title, :string
      attribute :address, :string
      attribute :canonical, :string
      attribute :aliases, :string, collection: true, default: -> { [] }
      attribute :variant, VariantRecord
      attribute :content_hash, :string
      attribute :attributes, :hash
      attribute :payload, PayloadRecord

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "title", to: :title
        map "address", to: :address
        map "canonical", to: :canonical
        map "aliases", to: :aliases
        map "variant", to: :variant
        map "content_hash", to: :content_hash
        map "attributes", to: :attributes
        map "payload", to: :payload
      end

      def variant_value(field)
        record = variant
        record.nil? ? "" : record.public_send(field).to_s
      end

      def variant_key
        VariantRecord::FIELDS.map { |field| variant_value(field) }
      end

      # rebuild the collection information node the record snapshots
      def to_collection_node(collection)
        collection::InformationNode.new(
          id: id, kind: kind, title: title,
          identity: collection::Identity.new(
            canonical: canonical, aliases: Array(aliases),
            content_hash: content_hash,
          ),
          variant: collection_variant(collection),
          payload: collection_payload(collection),
          metadata: attributes || {},
        )
      end

      private

      def collection_variant(collection)
        record = variant
        fields = VariantRecord::FIELDS.each_with_object({}) do |field, map|
          text = record.nil? ? "" : record.public_send(field).to_s
          map[field.to_sym] = text unless text.empty?
        end
        collection::Variant.new(**fields)
      end

      def collection_payload(collection)
        return nil if payload.nil?

        collection::PayloadReference.new(
          family: payload.family, ref: payload.ref,
          media_type: payload.media_type, digest: payload.digest,
          metadata: payload.metadata || {},
        )
      end
    end

    # A typed graph snapshot — the node set and typed relations an agent
    # operation reads: built from any Collection::Graph, or from a list of
    # GraphObject / Collection InformationNode model instances, and
    # round-tripped through its lutaml-model key_value mapping. The snapshot
    # has no logic of its own beyond converting to/from the model graph the
    # projection evaluator, query and revision-pin resolver consume.
    class GraphSnapshot < Lutaml::Model::Serializable
      SCHEMA_VERSION = "1"

      attribute :schema_version, :string, default: SCHEMA_VERSION
      attribute :name, :string
      attribute :metadata, :hash
      attribute :nodes, NodeRecord, collection: true, default: -> { [] }
      attribute :relations, RelationRecord, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "name", to: :name
        map "metadata", to: :metadata
        map "nodes", to: :nodes
        map "relations", to: :relations
      end

      # snapshot a real model graph (Collection::Graph, or an array of
      # GraphObject / Collection InformationNode nodes with an optional
      # graph for ancestors and relations)
      def self.from_graph(graph, name: nil)
        from_nodes(Array(graph.nodes), graph: graph, name: name)
      end

      def self.from_nodes(nodes, graph: nil, name: nil, relations: nil)
        rows = Array(nodes)
        records = rows.map { |node| node_record(node) }
        collection_graph = collection_graph?(graph)
        metadata = collection_graph ? GraphCanonical.value(graph.metadata || {}) : {}
        relation_records = if relations
                             Array(relations)
                           elsif collection_graph
                             relations_of(graph, records)
                           else
                             []
                           end
        new(
          schema_version: SCHEMA_VERSION,
          name: name || metadata["collection"],
          metadata: metadata,
          nodes: records,
          relations: relation_records,
        )
      end

      def self.node_record(node)
        if information_node?(node)
          node_record_from_collection_node(node)
        elsif node.is_a?(GraphObject)
          node_record_from_graph_object(node)
        else
          raise ArgumentError, "cannot snapshot #{node.class}"
        end
      end

      def self.node_record_from_collection_node(node)
        metadata = GraphCanonical.value(node.metadata || {})
        identity = node.identity
        canonical = identity&.canonical
        NodeRecord.new(
          id: node.id.to_s,
          kind: node.kind.to_s,
          title: node.title.to_s,
          address: NodeContract.address_for(
            kind: node.kind.to_s, id: node.id.to_s,
            canonical: canonical, anchor: metadata["anchor"],
          ),
          canonical: canonical,
          aliases: Array(identity&.aliases).map(&:to_s),
          variant: VariantRecord.from_values(node.variant),
          content_hash: identity&.content_hash,
          attributes: metadata,
          payload: PayloadRecord.from_reference(node.payload),
        )
      end

      def self.node_record_from_graph_object(node)
        attributes = GraphCanonical.value(node.attributes || {})
        canonical = attributes["canonical"]
        NodeRecord.new(
          id: node.id.to_s,
          kind: node.kind.to_s,
          title: attributes["title"].to_s,
          address: NodeContract.address_for(
            kind: node.kind.to_s, id: node.id.to_s,
            canonical: canonical, anchor: attributes["anchor"],
          ),
          canonical: canonical,
          aliases: Array(node.aliases).map(&:to_s),
          variant: VariantRecord.from_values(attributes["variant"]),
          content_hash: attributes["content_hash"],
          attributes: attributes,
        )
      end

      def self.relations_of(graph, records)
        ids = records.map(&:id)
        Array(graph.relations).filter_map do |relation|
          next unless ids.include?(relation.from.to_s) &&
                      ids.include?(relation.to.to_s)

          RelationRecord.from_relation(relation)
        end
      end

      def self.information_node?(node)
        defined?(Metanorma::Document::Collection::InformationNode) &&
          node.is_a?(Metanorma::Document::Collection::InformationNode)
      end

      def self.collection_graph?(graph)
        defined?(Metanorma::Document::Collection::Graph) &&
          graph.is_a?(Metanorma::Document::Collection::Graph)
      end

      private_class_method :node_record, :node_record_from_collection_node,
                           :node_record_from_graph_object, :relations_of,
                           :information_node?, :collection_graph?

      def node_record(id)
        Array(nodes).find { |record| record.id.to_s == id.to_s }
      end

      # rebuild the collection graph: the typed model the projection
      # evaluator, projection query and revision-pin resolver read (with
      # ancestors, structural context and relations computed natively).
      def to_collection_graph
        require "metanorma/document" unless defined?(Metanorma::Document::Collection::Graph)

        collection = Metanorma::Document::Collection
        collection::Graph.new(
          schema_version: schema_version.to_s.empty? ? SCHEMA_VERSION : schema_version.to_s,
          nodes: Array(nodes).map { |record| record.to_collection_node(collection) },
          relations: Array(relations).map do |relation|
            collection::Relation.new(
              type: relation.type, from: relation.from, to: relation.to,
              order: relation.order, role: relation.role,
            )
          end,
          metadata: metadata || {},
        )
      end
    end
  end
end
