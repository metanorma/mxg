# frozen_string_literal: true

module NextGraph
  module NodeAdapters
    # Data (#27): the generic LutaML-model adapter — LML documents and
    # instances, adhoc typed data, datastruct/modspec/revix models, the
    # schema model families (xsd, jsonschema, uml, xmi, gml, …) and the
    # plugin/diagram/profile/custom model families. It is the fallback
    # adapter for any typed LutaML model without a dedicated adapter.
    class LutamlData < Base
      NAMESPACE_PREFIXES = {
        "Lutaml::Lml::" => "lml",
        "Lutaml::Openapi::" => "openapi",
        "Lutaml::Asyncapi::" => "asyncapi",
        "Lutaml::Xml::Schema::" => "xsd",
        "Lutaml::Jsonschema::" => "jsonschema",
        "Lutaml::UmlRepository::" => "uml",
        "Lutaml::Uml::" => "uml",
        "Ogc::Gml::" => "gml",
        "Ea::Xmi::" => "xmi",
        "Datastruct::" => "datastruct",
        "Modspec::" => "modspec",
        "Revix::" => "revix",
      }.freeze

      VERSION_BY_KIND = {
        "lml:document" => "2",
        "openapi:document" => "3.1",
        "asyncapi:document" => "3",
      }.freeze

      def family_name = "data"
      def description = "Data — LutaML-model / lml adhoc data and generic typed models"
      def category = "data"
      def namespaces = %w[
        file datastruct modspec revix lml xsd jsonschema metaschema genericode
        gml uml xmi openapi asyncapi plantuml mermaid ladl acme iho
      ]
      def generic? = true

      def handles_model?(model)
        model.is_a?(Lutaml::Model::Serializable)
      end

      def kind_for(model, hint: nil)
        return hint.to_s unless hint.to_s.empty?

        name = model.class.name.to_s
        namespace = namespace_for(name)
        short = kebab(name.split("::").last)
        key = "#{namespace}:#{short}"
        version = specific_version(model, namespace, short) ||
                  VERSION_BY_KIND[key] || "1"
        "#{key}@#{version}"
      end

      private

      def namespace_for(class_name)
        match = NAMESPACE_PREFIXES.find do |prefix, _|
          class_name.start_with?(prefix)
        end
        return match.last if match

        module_name = class_name.split("::").first.to_s
        candidate = kebab(module_name)
        if !candidate.empty? && NodeFamilies.for_kind("#{candidate}:probe@1")
          return candidate
        end

        "datastruct"
      end

      def specific_version(model, namespace, short)
        case [namespace, short]
        when ["openapi", "document"]
          version = field_value(model, :openapi).to_s
          return "3.0" if version.start_with?("3.0")
          return "3.1" if version.start_with?("3.1")
        when ["asyncapi", "document"]
          version = field_value(model, :asyncapi).to_s
          return "2" if version.start_with?("2")
          return "3" if version.start_with?("3")
        end
        nil
      end
    end
  end
end
