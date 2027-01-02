# frozen_string_literal: true

module NextGraph
  module Validation
    # Pre-built index over a parsed Expressir repository for O(1) schema and
    # element lookup. Element lookup is interface-scoped: an element is
    # visible in a schema when that schema declares it or when its
    # USE/REFERENCE interfaces make it visible (ISO 10303-11 §13.3) — not
    # by scanning sibling schemas of the manifest.
    class SchemaIndex
      # declarations that are not citable schema-level elements
      EXCLUDED_KINDS = %w[remark-item enumeration-item].freeze

      def initialize(repository)
        @graph = CorpusGraph.new([repository])
      end

      def find_schema(name)
        return nil if name.to_s.empty?

        @graph.schema_model(name)
      end

      def find_element(schema_name, element_name)
        return nil if schema_name.to_s.empty? || element_name.to_s.empty?

        record = @graph.element_record(schema_name, element_name)
        return nil if record.nil? || EXCLUDED_KINDS.include?(record.kind)

        record.element
      end

      # whether the schema declares or imports the named element
      def element_visible?(schema_name, element_name)
        !find_element(schema_name, element_name).nil?
      end
    end
  end
end
