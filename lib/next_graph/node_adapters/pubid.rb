# frozen_string_literal: true

module NextGraph
  module NodeAdapters
    # Identifiers (#27): adapts Pubid identifier models (parsed identifiers
    # and their typed components) to node contracts. Identity is the
    # rendered identifier; the Pubid `_type` is the kind CURIE base.
    class Pubid < Base
      def family_name = "identifier"
      def description = "Identifiers — Pubid identifier models and PubID Format Schemas"
      def category = "identifier"
      def namespaces = %w[pubid]

      def handles_model?(model)
        model.class.name.to_s.start_with?("Pubid::") &&
          model.is_a?(Lutaml::Model::Serializable)
      end

      def kind_for(model, hint: nil)
        return hint.to_s unless hint.to_s.empty?

        type = field_value(model, :_type).to_s
        return "#{type}@1" unless type.empty?

        "pubid:#{kebab(short_class_name(model))}@1"
      end

      def model_id(model, path: nil)
        text = rendered(model)
        return text unless text.empty?

        super
      end

      def title(model)
        text = rendered(model)
        return text unless text.empty?

        super
      end

      def attributes(model)
        attrs = super
        text = rendered(model)
        attrs["rendered"] = text unless text.empty?
        attrs
      end

      def variants(model)
        result = super
        edition = field_value(model, :edition)
        text = edition.is_a?(String) ? edition : text_of(edition)
        result["edition"] ||= text unless text.empty?
        result
      rescue StandardError
        result || {}
      end

      def validate(model, kind: nil)
        list = super
        if model.class.method_defined?(:render) && rendered(model).empty?
          list << validation_entry(
            "mxg:node/empty-identifier", "warning",
            "Pubid identifier renders an empty string",
          )
        end
        list
      end

      private

      def rendered(model)
        return "" unless model.class.method_defined?(:render)

        model.render.to_s
      rescue StandardError
        ""
      end
    end
  end
end
