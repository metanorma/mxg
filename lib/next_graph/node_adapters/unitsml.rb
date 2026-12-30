# frozen_string_literal: true

module NextGraph
  module NodeAdapters
    # Units (#27): adapts UnitsML unit models — units, quantities,
    # dimensions and prefixes and their typed parts — to node contracts.
    class Unitsml < Base
      KIND_BY_CLASS = {
        "Unit" => "unitsml:unit@1",
        "Quantity" => "unitsml:quantity@1",
        "Dimension" => "unitsml:dimension@1",
        "Prefix" => "unitsml:prefix@1",
      }.freeze

      def family_name = "math"
      def description = "Units — UnitsML units, dimensions and quantities"
      def category = "math"
      def namespaces = %w[unitsml]

      def handles_model?(model)
        model.class.name.to_s.start_with?("Unitsml::Model::") &&
          model.is_a?(Lutaml::Model::Serializable)
      end

      def kind_for(model, hint: nil)
        return hint.to_s unless hint.to_s.empty?

        short = short_class_name(model)
        return KIND_BY_CLASS[short] if KIND_BY_CLASS.key?(short)

        "unitsml:#{kebab(short)}@1"
      end

      def title(model)
        text = text_of(field_value(model, :name))
        return text unless text.empty?

        identifier = field_value(model, :id).to_s
        return identifier unless identifier.empty?

        super
      end
    end
  end
end
