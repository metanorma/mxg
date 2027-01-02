# frozen_string_literal: true

module NextGraph
  module Projection
    # A node wrapper for the query evaluator and transforms: the node
    # contract view of one model node (a collection graph InformationNode or
    # a next-graph GraphObject), plus its graph-derived structural context
    # (ancestors, level, raw relations).
    class Node
      Relation = Struct.new(:type, :target, :role, :order, keyword_init: true)

      attr_reader :contract, :node, :level

      def initialize(node, graph: nil)
        @node = node
        @graph = graph
        @contract = NodeContract.build(node, graph: graph)
        @level = ancestors.size + 1
      end

      def id
        @contract.id
      end

      def kind
        @contract.kind
      end

      def title
        @contract.title
      end

      def family
        @contract.family
      end

      def address
        @contract.address
      end

      def aliases
        @contract.aliases
      end

      def variants
        @contract.variants
      end

      def variant(field)
        @contract.variant(field)
      end

      def attributes
        @contract.attributes
      end

      def content_hash
        @contract.content_hash
      end

      def metadata_value(key)
        name = key.to_s
        return @node.metadata_value(name) if collection_node?

        lookup_attribute(name)
      end

      def ancestors
        @ancestors ||= if collection_graph?
                         @graph.ancestors_of(@node)
                       else
                         []
                       end
      end

      def relations
        @relations ||= if collection_graph?
                         @graph.outgoing_relations(@node).map do |relation|
                           Relation.new(
                             type: relation.type.to_s,
                             target: relation.to.to_s,
                             role: relation.role,
                             order: relation.order,
                           )
                         end
                       else
                         []
                       end
      end

      private

      def collection_node?
        defined?(Metanorma::Document::Collection::InformationNode) &&
          @node.is_a?(Metanorma::Document::Collection::InformationNode)
      end

      def collection_graph?
        defined?(Metanorma::Document::Collection::Graph) &&
          @graph.is_a?(Metanorma::Document::Collection::Graph)
      end

      def lookup_attribute(name)
        attributes = @node.is_a?(GraphObject) ? @node.attributes : nil
        return nil unless attributes

        name.split(".").reduce(attributes) do |current, part|
          break nil if current.nil?

          if current.is_a?(GraphRecord)
            current[part]
          elsif current.is_a?(Hash)
            current.key?(part) ? current[part] : current[part.to_sym]
          end
        end
      end
    end
  end
end
