# frozen_string_literal: true

module NextGraph
  module NodeAdapters
    # Schemas (#27): adapts the Expressir EXPRESS schema model tree — the
    # repository, schemas and their entities, types, functions, rules,
    # procedures, attributes, data types and expressions — to node
    # contracts.
    class Expressir < Base
      EXCLUDED_ATTRIBUTES = %w[source _class untagged_remarks parenthesized].freeze

      # declaration classes that compose into a schema's typed collections
      SCHEMA_COLLECTIONS = {
        "Interface" => :interfaces,
        "Constant" => :constants,
        "Type" => :types,
        "Entity" => :entities,
        "SubtypeConstraint" => :subtype_constraints,
        "Function" => :functions,
        "Rule" => :rules,
        "Procedure" => :procedures,
        "RemarkItem" => :remark_items,
      }.freeze

      # named declarations carry their own stable id; nested parts
      # (attributes, expressions, references, data types) take their
      # position under the nearest declaration so ids never collide
      NAMED_DECLARATIONS = %w[
        Schema Entity Type Function Rule Procedure Constant Interface
        SubtypeConstraint RemarkItem
      ].freeze

      def family_name = "schema"
      def description = "Schemas — Expressir / lutaml-express entities, types, functions, rules"
      def category = "schema"
      def namespaces = %w[express]

      def handles_model?(model)
        model.class.name.to_s.start_with?("Expressir::Model::")
      end

      def kind_for(model, hint: nil)
        return hint.to_s unless hint.to_s.empty?

        name = model.class.name.to_s
        return "express:schema@1" if name.end_with?("::Declarations::Schema")
        return "express:collection@1" if name == "Expressir::Model::Repository"
        return "express:collection@1" if name == "Expressir::Model::ExpFile"

        "express:#{kebab(name.split('::').last)}@1"
      end

      def model_id(model, path: nil)
        return "" unless model.is_a?(Lutaml::Model::Serializable)
        return field_value(model, :id).to_s if NAMED_DECLARATIONS.include?(short_class_name(model))

        ""
      end

      def title(model)
        identifier = field_value(model, :id).to_s
        return identifier unless identifier.empty?

        short_class_name(model)
      end

      def attributes(model)
        super.reject { |key, _| EXCLUDED_ATTRIBUTES.include?(key) }
      end

      def children(model)
        if model.class.name.to_s == "Expressir::Model::Repository"
          schemas = safe_call(model, :schemas)
          return Array(schemas).select { |schema| child_model?(schema) }
        end
        super
      end

      def validate(model, kind: nil)
        list = super
        name = model.class.name.to_s
        if field_value(model, :id).to_s.empty? &&
           kind.to_s != "express:collection@1" &&
           name != "Expressir::Model::Repository"
          list << validation_entry(
            "mxg:node/missing-identity", "warning",
            "express schema node #{model.class} has no id",
          )
        end
        list
      end

      def compose(models)
        list = Array(models)
        return list.first if list.size == 1

        return list unless list.all? { |model| schema_collection?(model) }

        build_schema(list) || list
      end

      private

      def schema_collection?(model)
        name = model.class.name.to_s
        return false unless name.start_with?("Expressir::Model::Declarations::")

        SCHEMA_COLLECTIONS.key?(name.split("::").last)
      end

      def build_schema(models)
        grouped = Hash.new { |hash, key| hash[key] = [] }
        models.each do |model|
          attr = SCHEMA_COLLECTIONS[short_class_name(model)]
          return nil unless attr

          grouped[attr] << model
        end
        require "expressir" unless defined?(::Expressir::Model::Declarations::Schema)
        ::Expressir::Model::Declarations::Schema.new(id: "composed", **grouped)
      rescue StandardError
        nil
      end

      def safe_call(model, method)
        model.public_send(method)
      rescue StandardError
        nil
      end
    end
  end
end
