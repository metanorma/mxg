# frozen_string_literal: true

module NextGraph
  # A typed relation of the node contract: contains / spine, resolves,
  # cites, derived-from, attaches.
  class NodeRelation
    TYPES = %w[contains spine resolves cites derived-from attaches].freeze

    attr_reader :type, :target_id, :role, :order

    def initialize(type:, target_id:, role: nil, order: nil)
      unless TYPES.include?(type.to_s)
        raise ArgumentError, "unknown node relation type #{type.inspect}"
      end

      @type = type.to_s
      @target_id = target_id.to_s
      @role = role
      @order = order
    end

    def to_report
      {
        "type" => @type,
        "target" => @target_id,
        "role" => @role,
        "order" => @order,
      }.compact
    end
  end

  # The node contract (#14) — one normalized view of any model node:
  # identity (stable address, aliases, content hash), kind + family, title,
  # variants (edition, locale, script, language, stage, amendment,
  # direction), attributes and typed relations. The address is stable across
  # projections (the collection identity canonical id, an authored anchor,
  # or the node kind/id).
  class NodeContract
    SCHEMA_VERSION = "1"

    ADDRESS_SCHEME = "node"

    attr_reader :id, :kind, :family, :address, :aliases, :variants, :title,
                :content_hash, :attributes, :relations

    def initialize(id:, kind:, family:, address:, aliases: [], variants: {},
                   title: nil, content_hash: nil, attributes: {},
                   relations: [])
      @id = id.to_s
      @kind = kind.to_s
      @family = family.is_a?(NodeFamily) ? family : NodeFamilies.lookup(family)
      @address = address.to_s
      @aliases = Array(aliases).map(&:to_s)
      @variants = variants || {}
      @title = title.to_s
      @content_hash = content_hash
      @attributes = attributes || {}
      @relations = Array(relations)
    end

    # build the node contract of a model node (a collection graph node or a
    # next-graph graph object)
    def self.build(node, graph: nil, families: NodeFamilies)
      family = families.family_for_node_kind(node_kind(node)) or
        raise GraphResolutionError,
              "node kind #{node_kind(node).inspect} has no registered node family"
      collector = Adapter.for(node, graph)
      collector.contract(node, family)
    end

    def self.node_kind(node)
      node.kind
    end

    def variant(field)
      @variants[field.to_s].to_s
    end

    # a stable address: the canonical identity when present, else the
    # authored anchor, else node:<kind>/<id>
    def self.address_for(kind:, id:, canonical: nil, anchor: nil)
      canonical_value = canonical.to_s
      return canonical_value unless canonical_value.empty?

      anchor_value = anchor.to_s
      return "anchor:#{anchor_value}" unless anchor_value.empty?

      "#{ADDRESS_SCHEME}:#{kind}/#{id}"
    end

    def to_report
      {
        "schema_version" => SCHEMA_VERSION,
        "id" => @id,
        "kind" => @kind,
        "family" => @family&.name,
        "address" => @address,
        "aliases" => @aliases,
        "variants" => @variants,
        "title" => @title,
        "content_hash" => @content_hash,
        "attributes" => @attributes,
        "relations" => @relations.map(&:to_report),
      }
    end

    # the adapter that reads one kind of node into the node contract
    class Adapter
      VARIANT_FIELDS = %w[edition locale script language stage amendment
                          direction].freeze

      RELATION_TYPES = {
        "contains" => "contains",
        "spine" => "spine",
        "xref" => "resolves",
        "references-schema-entity" => "resolves",
        "schema-use" => "resolves",
        "schema-reference" => "resolves",
        "uses-concept" => "resolves",
        "cite" => "cites",
        "normative-reference" => "cites",
        "references" => "cites",
        "derived-from" => "derived-from",
        "derivation" => "derived-from",
        "amends" => "derived-from",
        "supersedes" => "derived-from",
        "reaffirms" => "derived-from",
        "attachment-of" => "attaches",
        "attachment" => "attaches",
        "attaches" => "attaches",
      }.freeze

      def self.for(node, graph)
        if defined?(Metanorma::Document::Collection::InformationNode) &&
            node.is_a?(Metanorma::Document::Collection::InformationNode)
          CollectionAdapter.new(graph)
        elsif node.is_a?(GraphObject)
          GraphObjectAdapter.new(graph)
        else
          raise ArgumentError, "cannot build a node contract for #{node.class}"
        end
      end

      def initialize(graph)
        @graph = graph
      end

      def contract(_node, _family)
        raise NotImplementedError
      end

      private

      def variant_hash(variant)
        return {} unless variant

        VARIANT_FIELDS.each_with_object({}) do |field, map|
          value = variant.public_send(field).to_s
          map[field] = value unless value.empty?
        end
      end
    end

    # a collection graph InformationNode
    class CollectionAdapter < Adapter
      def contract(node, family)
        identity = node.identity
        metadata = node.metadata || {}
        address = NodeContract.address_for(
          kind: node.kind, id: node.id,
          canonical: identity&.canonical,
          anchor: metadata["anchor"] || metadata[:anchor],
        )
        NodeContract.new(
          id: node.id, kind: node.kind, family: family, address: address,
          aliases: Array(identity&.aliases),
          variants: variant_hash(node.variant),
          title: node.title,
          content_hash: identity&.content_hash,
          attributes: GraphCanonical.value(metadata),
          relations: relations_of(node),
        )
      end

      private

      def relations_of(node)
        return [] unless collection_graph?

        @graph.outgoing_relations(node).filter_map do |relation|
          type = RELATION_TYPES[relation.type.to_s]
          next unless type

          NodeRelation.new(type: type, target_id: relation.to,
                           role: relation.role, order: relation.order)
        end
      end

      def collection_graph?
        defined?(Metanorma::Document::Collection::Graph) &&
          @graph.is_a?(Metanorma::Document::Collection::Graph)
      end
    end

    # a next-graph GraphModel / GraphObject
    class GraphObjectAdapter < Adapter
      def contract(node, family)
        attributes = node.attributes
        canonical = attributes["canonical"]
        anchor = attributes["anchor"]
        address = NodeContract.address_for(
          kind: node.kind, id: node.id, canonical: canonical, anchor: anchor,
        )
        NodeContract.new(
          id: node.id, kind: node.kind, family: family, address: address,
          aliases: node.aliases,
          variants: variant_hash_from_attributes(attributes),
          title: attributes["title"],
          content_hash: attributes["content_hash"],
          attributes: GraphCanonical.value(attributes),
          relations: [],
        )
      end

      private

      def variant_hash_from_attributes(attributes)
        variant = attributes["variant"]
        return {} unless variant.is_a?(GraphRecord)

        VARIANT_FIELDS.each_with_object({}) do |field, map|
          value = variant[field].to_s
          map[field] = value unless value.empty?
        end
      end
    end
  end
end
