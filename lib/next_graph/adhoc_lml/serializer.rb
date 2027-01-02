# frozen_string_literal: true

require "json"

module NextGraph
  module AdhocLml
    # A serializable container of adhoc instances of one declaration: the
    # artifact model the adhoc output serializers (JSON/YAML/XML) render.
    class Document
      attr_reader :declaration, :instances

      def initialize(declaration:, instances: [])
        @declaration = declaration.is_a?(Declaration) ? declaration : Declaration.coerce(declaration)
        @instances = Array(instances).map { |instance| coerce_instance(instance) }
      end

      def kind
        @declaration.kind.to_s
      end

      def render(format = "json")
        Serializer.render(self, format: format)
      end

      def report
        {
          "kind" => kind,
          "instances" => @instances.size,
        }
      end

      private

      def coerce_instance(instance)
        return instance if instance.is_a?(Lutaml::Model::Serializable)

        klass = AdhocLml.registry.class_for(@declaration.kind) ||
                Compiler.compile(@declaration)
        data = instance.is_a?(Hash) || instance.is_a?(GraphRecord) ? GraphCanonical.value(instance) : instance
        klass.from_hash(data)
      end
    end

    # Renders adhoc instances (Lutaml::Model::Serializable classes compiled
    # from declarations) through the model's own serializations: JSON
    # (to_json/from_json), YAML (to_yaml/from_yaml), XML (to_xml/from_xml)
    # and key-value (to_hash/from_hash). No hand-written serialization:
    # every format is produced by the lutaml-model mappings generated from
    # the declaration.
    class Serializer
      FORMATS = %w[json yaml xml key_value].freeze

      attr_reader :document, :asset_files

      def initialize(document, asset_files: {})
        @document = document
        @asset_files = asset_files || {}
      end

      def self.render(document, format:)
        instances = document.instances
        case format.to_s.downcase
        when "json" then render_json(instances)
        when "yaml", "yml" then render_yaml(instances)
        when "xml" then render_xml(instances)
        when "key_value", "hash" then render_key_value(instances)
        else
          raise ArgumentError,
                "unsupported adhoc serialization #{format.inspect} " \
                "(supported: #{FORMATS.join(', ')})"
        end
      end

      def self.render_json(instances)
        return "{}\n" if instances.empty?

        payload = if instances.size == 1
                    instances.first.to_json
                  else
                    "[#{instances.map(&:to_json).join(',')}]"
                  end
        "#{JSON.pretty_generate(JSON.parse(payload))}\n"
      end

      def self.render_yaml(instances)
        return "--- []\n" if instances.empty?

        instances.map do |instance|
          text = instance.to_yaml
          text.end_with?("\n") ? text : "#{text}\n"
        end.join
      end

      def self.render_xml(instances)
        return "" if instances.empty?

        instances.map do |instance|
          text = instance.to_xml
          text.end_with?("\n") ? text : "#{text}\n"
        end.join
      end

      def self.render_key_value(instances)
        instances.map(&:to_hash)
      end
    end

    # The artifact serializer for the JSON output of an adhoc Document.
    class JsonSerializer
      attr_reader :document, :asset_files

      def initialize(document, asset_files: {})
        @document = document
        @asset_files = asset_files || {}
      end

      def emit
        Serializer.render(@document, format: "json")
      end
    end

    # The artifact serializer for the YAML output of an adhoc Document.
    class YamlSerializer
      attr_reader :document, :asset_files

      def initialize(document, asset_files: {})
        @document = document
        @asset_files = asset_files || {}
      end

      def emit
        Serializer.render(@document, format: "yaml")
      end
    end

    # The artifact serializer for the XML output of an adhoc Document.
    class XmlSerializer
      attr_reader :document, :asset_files

      def initialize(document, asset_files: {})
        @document = document
        @asset_files = asset_files || {}
      end

      def emit
        Serializer.render(@document, format: "xml")
      end
    end
  end
end
