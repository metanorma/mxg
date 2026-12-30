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
  # identity (stable address, aliases, content hash), kind + schema CURIE,
  # title, variants (edition, locale, script, language, stage, amendment,
  # direction), attributes and typed relations. The address is stable across
  # projections (the collection identity canonical id, an authored anchor,
  # or the node kind/id).
  #
  # The contract also carries the adapter surface (#27): the model-native
  # payload (the typed Lutaml model), validation hook results and
  # provenance. Payload serialization delegates to the model framework
  # (lutaml-model), never to hand-written serializers.
  class NodeContract
    SCHEMA_VERSION = "1"

    ADDRESS_SCHEME = "node"

    attr_reader :id, :kind, :schema, :family, :address, :aliases, :variants,
                :title, :content_hash, :attributes, :relations, :payload,
                :validation, :provenance

    def initialize(id:, kind:, family:, address:, aliases: [], variants: {},
                   title: nil, content_hash: nil, attributes: {},
                   relations: [], schema: nil, payload: nil, validation: [],
                   provenance: nil)
      @id = id.to_s
      @kind = kind.to_s
      @schema = schema.to_s.empty? ? default_schema(@kind) : schema.to_s
      @family = family.is_a?(NodeFamily) ? family : NodeFamilies.lookup(family)
      @address = address.to_s
      @aliases = Array(aliases).map(&:to_s)
      @variants = variants || {}
      @title = title.to_s
      @content_hash = content_hash
      @attributes = attributes || {}
      @relations = Array(relations)
      @payload = payload
      @validation = Array(validation || [])
      @provenance = provenance || {}
    end

    # build the node contract of a model node (a collection graph node, a
    # next-graph graph object, or a typed model adapted by its node-family
    # adapter)
    def self.build(node, graph: nil, families: NodeFamilies, kind: nil,
                   path: nil)
      if information_node?(node) || node.is_a?(GraphObject)
        family = families.family_for_node_kind(node_kind(node)) or
          raise GraphResolutionError,
                "node kind #{node_kind(node).inspect} has no registered node family"
        collector = Adapter.for(node, graph)
        return collector.contract(node, family)
      end

      adapter = NodeAdapters.for_model(node, kind: kind)
      unless adapter && (kind.to_s.empty? ? adapter.handles_model?(node) : true)
        raise ArgumentError, "cannot build a node contract for #{node.class}"
      end

      adapter.contract(node, kind: kind, path: path)
    end

    def self.node_kind(node)
      node.kind
    end

    def self.information_node?(node)
      defined?(Metanorma::Document::Collection::InformationNode) &&
        node.is_a?(Metanorma::Document::Collection::InformationNode)
    end
    private_class_method :information_node?

    # explode a typed model tree into its node contracts (unzip)
    def self.expand(model, **options)
      NodeAdapters::NodeTree.unzip(model, **options)
    end

    class << self
      alias unzip expand

      # combine selected node contracts (or typed models) into a node,
      # preserving typed payloads and contract fields (zip)
      def zip(nodes, **options)
        NodeAdapters::NodeTree.zip(nodes, **options)
      end
      alias collapse zip
    end

    def variant(field)
      @variants[field.to_s].to_s
    end

    # the model-native payload, serialized by its own framework
    def serialize(format = :json)
      return nil if @payload.nil?

      case format.to_sym
      when :json then @payload.to_json
      when :yaml then @payload.to_yaml
      else raise ArgumentError, "unknown payload format #{format.inspect}"
      end
    end
    alias model payload

    # validation hooks report no error
    def valid?
      @validation.none? { |entry| entry.to_h["severity"].to_s == "error" }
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

    # expand this contract's payload model tree
    def expand(**options)
      raise ArgumentError, "node contract has no payload model to expand" if @payload.nil?

      NodeAdapters::NodeTree.unzip(@payload, **options)
    end
    alias unzip expand

    # collapse a selected set of contracts (this contract plus others)
    def zip(nodes = [self], **options)
      NodeAdapters::NodeTree.zip(nodes, **options)
    end
    alias collapse zip

    def to_report
      {
        "schema_version" => SCHEMA_VERSION,
        "id" => @id,
        "kind" => @kind,
        "schema" => @schema,
        "family" => @family&.name,
        "address" => @address,
        "aliases" => @aliases,
        "variants" => @variants,
        "title" => @title,
        "content_hash" => @content_hash,
        "attributes" => @attributes,
        "relations" => @relations.map(&:to_report),
        "payload_type" => @payload&.class&.name,
        "validation" => @validation,
        "provenance" => @provenance,
      }
    end

    private

    def default_schema(kind)
      kind.to_s.include?(":") ? kind.to_s : ""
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
          schema: node.kind.to_s.include?(":") ? node.kind : "metanorma:collection-graph@1",
          aliases: Array(identity&.aliases),
          variants: variant_hash(node.variant),
          title: node.title,
          content_hash: identity&.content_hash,
          attributes: GraphCanonical.value(metadata),
          relations: relations_of(node),
          payload: node.payload,
          validation: [],
          provenance: provenance_of(node),
        )
      end

      private

      def provenance_of(node)
        bindings = Array(node.source_bindings)
        return {} if bindings.empty?

        bindings.map do |binding|
          {
            "adapter" => binding.adapter,
            "root" => binding.root,
            "path" => binding.path,
            "locator" => binding.locator,
            "revision" => binding.revision,
            "line" => binding.line,
          }.compact
        end
      end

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
          schema: node.kind,
          aliases: node.aliases,
          variants: variant_hash_from_attributes(attributes),
          title: attributes["title"],
          content_hash: attributes["content_hash"],
          attributes: GraphCanonical.value(attributes),
          relations: [],
          payload: node.content,
          validation: [],
          provenance: provenance_of(node),
        )
      end

      private

      def provenance_of(node)
        provenance = node.provenance
        return {} if provenance.nil?

        {
          "processor" => provenance.processor,
          "method" => provenance.method,
          "step" => provenance.step,
          "source" => provenance.source,
          "output" => provenance.output,
        }.compact
      end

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
