# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module AdhocLml
    # Compiles an adhoc Declaration into a real Lutaml::Model::Serializable
    # class: typed attributes from the declared fields, a key_value mapping
    # (JSON/YAML/key-value round-trip) and an XML mapping (root element from
    # the kind type, optional declared XML namespace, element/attribute
    # fields). The class therefore serializes to every output serialization
    # the model framework provides.
    class Compiler
      def self.compile(declaration)
        new(declaration).compile
      end

      attr_reader :declaration

      def initialize(declaration)
        @declaration = declaration
      end

      def compile
        compiled = Class.new(Lutaml::Model::Serializable)
        fields = Array(@declaration.fields)
        define_attributes(compiled, fields)
        define_key_value_mapping(compiled, fields)
        define_xml_mapping(compiled, fields)
        compiled
      end

      private

      def define_attributes(compiled, fields)
        fields.each do |field|
          options = {}
          options[:collection] = true if field.collection?
          options[:default] = field.default unless field.default.nil?
          compiled.attribute field.name.to_sym, field.type_sym, **options
        end
      end

      def define_key_value_mapping(compiled, fields)
        compiled.key_value do |mapping|
          fields.each do |field|
            mapping.map(field.name.to_s, to: field.name.to_sym)
          end
        end
      end

      def define_xml_mapping(compiled, fields)
        root_name = xml_root_name
        namespace_class = build_namespace_class
        compiled.xml do |mapping|
          mapping.element(root_name)
          mapping.namespace(namespace_class) unless namespace_class.nil?
          fields.each do |field|
            if field.xml_role_value == "attribute"
              mapping.map_attribute(field.name.to_s, to: field.name.to_sym)
            else
              mapping.map_element(field.name.to_s, to: field.name.to_sym)
            end
          end
        end
      end

      def xml_root_name
        name = @declaration.effective_name.to_s
        name.empty? ? "node" : name
      end

      def build_namespace_class
        uri = @declaration.xml_namespace.to_s
        return nil if uri.strip.empty?

        prefix = @declaration.xml_prefix.to_s
        namespace = Class.new(::Lutaml::Xml::Namespace)
        namespace.uri(uri)
        namespace.prefix_default(prefix) unless prefix.empty?
        namespace.element_form_default(:qualified)
        namespace
      end
    end
  end
end
