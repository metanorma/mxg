# frozen_string_literal: true

module NextGraph
  module NodeAdapters
    # Concepts / terms (#27): adapts Glossarist concept models — managed
    # concepts, localized concepts, concept sets, concept systems, concepts
    # and their designations/sources — to node contracts.
    class Glossarist < Base
      def family_name = "concept"
      def description = "Concepts / terms — Glossarist concept models"
      def category = "concept"
      def namespaces = %w[glossarist]

      def handles_model?(model)
        name = model.class.name.to_s
        return false unless name.start_with?("Glossarist::")
        return false if name.include?("::Collections::")

        model.is_a?(Lutaml::Model::Serializable) ||
          name.end_with?("::ConceptSet")
      end

      def kind_for(model, hint: nil)
        return hint.to_s unless hint.to_s.empty?

        name = model.class.name.to_s
        return "glossarist:managed-concept@2" if name.end_with?("::V2::ManagedConcept")
        return "glossarist:managed-concept@3" if name.end_with?("::ManagedConcept")
        return "glossarist:localized-concept@3" if name.end_with?("::LocalizedConcept")
        return "glossarist:concept-system@3" if name.end_with?("::ConceptSystem")
        return "glossarist:concept-set@1" if name.end_with?("::ConceptSet")
        return "glossarist:concept-source@3" if name.end_with?("::ConceptSource")
        return "glossarist:designation@3" if name.include?("Designation")
        return "glossarist:concept@3" if name.end_with?("::Concept")

        "glossarist:#{kebab(name.split('::').last)}@3"
      end

      def model_id(model, path: nil)
        uuid = field_value(model, :uuid).to_s
        return uuid unless uuid.empty?

        termid = field_value(model, :termid).to_s
        return termid unless termid.empty?

        super
      end

      def canonical(model)
        uuid = field_value(model, :uuid).to_s
        uuid.empty? ? nil : uuid
      end

      def aliases(model)
        list = []
        %i[termid id].each do |field|
          value = field_value(model, field).to_s
          list << value unless value.empty?
        end
        list.reject { |item| item == model_id(model) }.uniq
      end

      def title(model)
        name = model.class.name.to_s
        if name.end_with?("::ConceptSet")
          return "#{Array(model.concepts).size} concepts"
        end
        if model.class.method_defined?(:default_designation)
          value = safe_call(model, :default_designation).to_s
          return value unless value.empty?
        end
        if model.class.method_defined?(:preferred_terms)
          terms = Array(safe_call(model, :preferred_terms))
          terms.each do |term|
            text = field_value(term, :designation).to_s
            return text unless text.empty?
          end
        end
        if model.class.method_defined?(:designation)
          text = safe_call(model, :designation).to_s
          return text unless text.empty?
        end
        super
      end

      def variants(model)
        result = super
        if model.class.method_defined?(:language_code)
          value = safe_call(model, :language_code).to_s
          unless value.empty?
            result["language"] ||= value
            result["locale"] ||= value
          end
        end
        result
      end

      def children(model)
        name = model.class.name.to_s
        if name.end_with?("::ConceptSet")
          return Array(model.concepts).select { |item| concept_child?(item) }
        end

        super
      end

      def validate(model, kind: nil)
        list = super
        name = model.class.name.to_s
        if kind.to_s.start_with?("glossarist:") && !name.end_with?("::ConceptSet")
          identifiers = %i[uuid termid id].map { |field| field_value(model, field).to_s }
          if identifiers.all?(&:empty?)
            list << validation_entry(
              "mxg:node/missing-identity", "warning",
              "Glossarist concept has no uuid, termid or id",
            )
          end
        end
        list
      end

      def compose(models)
        list = Array(models)
        return list.first if list.size == 1

        if list.all? { |model| concept_model?(model) }
          require "glossarist" unless defined?(::Glossarist::ConceptSet)
          ::Glossarist::ConceptSet.new(list, [])
        else
          list
        end
      rescue StandardError
        list
      end

      private

      def concept_child?(value)
        value.is_a?(Lutaml::Model::Serializable) ||
          value.class.name.to_s.start_with?("Glossarist::")
      end

      def concept_model?(model)
        name = model.class.name.to_s
        name.end_with?("::ManagedConcept") ||
          name.end_with?("::V3::ManagedConcept") ||
          name.end_with?("::V2::ManagedConcept") ||
          name.end_with?("::Concept")
      end

      def safe_call(model, method)
        model.public_send(method)
      rescue StandardError
        nil
      end
    end
  end
end
