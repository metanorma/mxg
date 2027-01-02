# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Projection
    # A typed predicate over a node field or metadata (`metadata.<key>`,
    # `variant.<field>`, id, kind, title, address, …). No arbitrary
    # expression language: field + operator + value(s).
    class Predicate < Lutaml::Model::Serializable
      OPERATORS = %w[eq ne in exists prefix contains].freeze
      SIMPLE_FIELDS = %w[id kind title anchor canonical identity.canonical
                         address content_hash metadata].freeze
      VARIANT_FIELDS = VariantAxes::FIELDS

      attribute :field, :string
      attribute :operator, :string, default: "eq"
      attribute :value, :string
      attribute :values, :string, collection: true, default: -> { [] }

      key_value do
        map "field", to: :field
        map "operator", to: :operator
        map "value", to: :value
        map "values", to: :values
      end

      def self.supported_field?(field)
        name = field.to_s
        return true if SIMPLE_FIELDS.include?(name)
        return true if name.start_with?("metadata.") && name.length > "metadata.".length
        return true if VariantAxes.known?(name)
        if name.start_with?("variant.")
          return VariantAxes.known?(name.delete_prefix("variant."))
        end

        false
      end

      def operator_valid?
        OPERATORS.include?(operator.to_s)
      end

      def matches?(node)
        actual = field_value(node)
        case operator.to_s
        when "eq" then !actual.nil? && actual.to_s == value.to_s
        when "ne" then actual.nil? ? !value.to_s.empty? : actual.to_s != value.to_s
        when "in" then Array(values).map(&:to_s).include?(actual.to_s)
        when "exists"
          exists?(actual)
        when "prefix"
          !actual.nil? && actual.to_s.start_with?(value.to_s)
        when "contains"
          if actual.is_a?(Array)
            actual.map(&:to_s).include?(value.to_s)
          else
            !actual.nil? && actual.to_s.include?(value.to_s)
          end
        else
          false
        end
      end

      private

      def exists?(actual)
        return false if actual.nil?
        return !actual.empty? if actual.is_a?(String) || actual.is_a?(Array) || actual.is_a?(Hash)

        true
      end

      def field_value(node)
        name = field.to_s
        case name
        when "id" then node.id
        when "kind" then node.kind
        when "title" then node.title
        when "anchor" then node.metadata_value("anchor")
        when "address", "canonical", "identity.canonical"
          node.address
        when "content_hash" then node.contract.content_hash
        when "metadata" then node.attributes
        else
          if name.start_with?("metadata.")
            node.metadata_value(name.delete_prefix("metadata."))
          elsif name.start_with?("variant.")
            field = VariantAxes.canonical_field(name.delete_prefix("variant.")) ||
                    name.delete_prefix("variant.")
            node.variant(field)
          elsif VariantAxes.known?(name)
            node.variant(VariantAxes.canonical_field(name))
          end
        end
      end
    end

    # The typed query model behind select: node kind, identity set,
    # ancestry/depth, metadata, predicates and variant predicates — a
    # readable declarative shorthand with no arbitrary expressions.
    class Query < Lutaml::Model::Serializable
      VARIANT_FIELDS = Predicate::VARIANT_FIELDS

      attribute :kind, :string
      attribute :ids, :string, collection: true, default: -> { [] }
      attribute :ancestor_kinds, :string, collection: true, default: -> { [] }
      attribute :depth, :integer
      attribute :metadata, :hash
      attribute :predicates, Predicate, collection: true, default: -> { [] }
      VARIANT_FIELDS.each { |field| attribute field.to_sym, :string }

      key_value do
        map "kind", to: :kind
        map "ids", to: :ids
        map "ancestor_kinds", to: :ancestor_kinds
        map "depth", to: :depth
        map "metadata", to: :metadata
        map "predicates", to: :predicates
        VARIANT_FIELDS.each { |field| map field, to: field.to_sym }
      end

      def variant_filter
        filter = VARIANT_FIELDS.each_with_object({}) do |field, map|
          value = public_send(field).to_s
          map[field] = value unless value.empty?
        end
        VariantAxes::ALIASES.each_key do |alias_key|
          field = VariantAxes::ALIASES[alias_key]
          next if filter.key?(field)

          value = framework_value(alias_key).to_s
          filter[field] = value unless value.empty?
        end
        filter
      end

      # a query key not declared as an attribute (a variant-axis alias such
      # as amendment_state) survives through the framework serialization;
      # read it through the framework's own to_hash
      def framework_value(key)
        hash = to_hash
        hash[key.to_s]
      end

      def matches?(node, effective_variant: {})
        return false unless kind_value_matches?(node)
        return false unless ids_match?(node)
        return false unless variant_matches?(node, effective_variant)
        return false unless metadata_matches?(node)
        return false unless predicates.all? { |predicate| predicate.matches?(node) }
        return false unless ancestor_kinds_match?(node)
        # depth is the maximum ancestor depth (the number of edges from the
        # root), matching the corpus view-query semantics: depth 3 on the
        # publication -> edition -> part -> clause spine includes the clause
        return false if depth && node.ancestors.size > depth

        true
      end

      private

      def kind_value_matches?(node)
        return true if kind.to_s.empty?

        node.kind == kind.to_s
      end

      def ids_match?(node)
        return true if ids.empty?

        references = [node.id, node.address, *node.aliases].map(&:to_s)
        ids.any? { |id| references.include?(id.to_s) }
      end

      def variant_matches?(node, filter)
        filter.all? do |field, expected|
          canonical = VariantAxes.canonical_field(field) || field.to_s
          node.variant(canonical).to_s == expected.to_s
        end
      end

      def metadata_matches?(node)
        expected = metadata
        return true unless expected.is_a?(Hash)

        expected.all? do |key, value|
          actual = node.metadata_value(key.to_s)
          value.nil? ? actual.nil? : actual.to_s == value.to_s
        end
      end

      def ancestor_kinds_match?(node)
        kinds = Array(ancestor_kinds).map(&:to_s).reject(&:empty?)
        return true if kinds.empty?

        node.ancestors.any? { |ancestor| kinds.include?(ancestor.kind.to_s) }
      end
    end
  end
end
