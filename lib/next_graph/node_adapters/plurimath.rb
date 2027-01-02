# frozen_string_literal: true

module NextGraph
  module NodeAdapters
    # Math (#27): adapts Plurimath formula models — the presentation/semantic
    # expression trees — to node contracts. The formula carries its
    # AsciiMath/MathML serializations as attributes and its AST nodes as
    # typed children.
    class Plurimath < Base
      PARAMETER_FIELDS = %i[
        parameter_one parameter_two parameter_three parameter_four
      ].freeze

      def family_name = "math"
      def description = "Math — Plurimath presentation and semantic formula trees"
      def category = "math"
      def namespaces = %w[plurimath]

      def handles_model?(model)
        model.class.name.to_s.start_with?("Plurimath::Math::") &&
          model.is_a?(Lutaml::Model::Serializable)
      end

      def kind_for(model, hint: nil)
        return hint.to_s unless hint.to_s.empty?

        name = model.class.name.to_s
        return "plurimath:formula@1" if name == "Plurimath::Math::Formula"

        "plurimath:#{kebab(name.split('::').last)}@1"
      end

      def title(model)
        if formula?(model)
          input = field_value(model, :input_string).to_s
          return input unless input.empty?

          text = serialize_text(model, :to_asciimath)
          return text unless text.empty?
        else
          text = serialize_text(model, :to_asciimath)
          return text unless text.empty?

          value = field_value(model, :value)
          if value.is_a?(String) || value.is_a?(Numeric)
            return value.to_s
          end
        end
        super
      end

      def attributes(model)
        attrs = super.reject { |key, _| key.start_with?("__") }
        return attrs unless formula?(model)

        asciimath = serialize_text(model, :to_asciimath)
        attrs["asciimath"] = asciimath unless asciimath.empty?
        mathml = serialize_text(model, :to_mathml)
        attrs["mathml"] = mathml unless mathml.empty?
        attrs
      end

      def children(model)
        if formula?(model)
          return Array(field_value(model, :value))
                 .select { |item| child_model?(item) }
        end
        PARAMETER_FIELDS.flat_map do |field|
          next [] unless model.class.method_defined?(field)

          Array(model.public_send(field)).select { |item| child_model?(item) }
        end
      end

      private

      def formula?(model)
        model.class.name.to_s == "Plurimath::Math::Formula"
      end

      def serialize_text(model, method)
        return "" unless model.class.method_defined?(method)

        model.public_send(method).to_s
      rescue StandardError
        ""
      end
    end
  end
end
