# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module AdhocLml
    # Who mints an adhoc node kind and under what terms (governance check):
    # the authority that owns the namespace, the maintainer, the license and
    # the source of the declaration.
    class Governance < Lutaml::Model::Serializable
      attribute :authority, :string
      attribute :maintainer, :string
      attribute :license, :string
      attribute :source, :string

      key_value do
        map "authority", to: :authority
        map "maintainer", to: :maintainer
        map "license", to: :license
        map "source", to: :source
      end

      def valid?
        !authority.to_s.strip.empty?
      end

      def report
        {
          "authority" => authority,
          "maintainer" => maintainer,
          "license" => license,
          "source" => source,
        }.compact
      end
    end

    # One field (attribute) of an adhoc node family: its name, scalar type,
    # required flag, collection flag, optional default and allowed values,
    # and whether it renders as an XML element or attribute.
    class Field < Lutaml::Model::Serializable
      TYPES = %w[string integer float boolean date date_time time].freeze
      XML_ROLES = %w[element attribute].freeze
      NAME = /\A[a-z][a-z0-9_]*\z/.freeze

      attribute :name, :string
      attribute :type, :string, default: "string"
      attribute :required, :boolean, default: false
      attribute :collection, :boolean, default: false
      attribute :default, :string
      attribute :values, :string, collection: true, default: -> { [] }
      attribute :xml_role, :string, default: "element"
      attribute :description, :string

      key_value do
        map "name", to: :name
        map "type", to: :type
        map "required", to: :required
        map "collection", to: :collection
        map "default", to: :default
        map "values", to: :values
        map "xml_role", to: :xml_role
        map "description", to: :description
      end

      def required?
        required == true
      end

      def collection?
        collection == true
      end

      def type_value
        type.to_s.empty? ? "string" : type.to_s
      end

      def type_sym
        type_value.to_sym
      end

      def xml_role_value
        xml_role.to_s.empty? ? "element" : xml_role.to_s
      end

      def allowed_values
        Array(values).map(&:to_s)
      end

      def report
        {
          "name" => name,
          "type" => type_value,
          "required" => required?,
          "collection" => collection?,
          "default" => default,
          "values" => allowed_values,
          "xml_role" => xml_role_value,
          "description" => description,
        }.compact
      end
    end

    # An adhoc LML node family declaration: the user-defined kind reference
    # (namespace:type@version), its governance, title/description and typed
    # fields. Declarations are lutaml-model data loaded from YAML/JSON or
    # built from an LML model source; the compiler turns them into
    # Lutaml::Model::Serializable classes that validate and serialize to
    # every output serialization (JSON/YAML/XML/key_value).
    class Declaration < Lutaml::Model::Serializable
      include NextGraph::Config::Originated

      SCHEMA_VERSION = "1"
      KIND_REF = /\A(?<namespace>[a-z][a-z0-9-]*):(?<name>[a-z][a-z0-9-]*)@(?<version>[A-Za-z0-9][A-Za-z0-9._-]*)\z/.freeze

      # namespaces minted by the engine; adhoc declarations may not claim
      # them (governance: built-in authorities mint their own kinds)
      RESERVED_NAMESPACES = %w[
        ceradoc standoc metanorma edoxen relaton pubid glossarist express
        xsd jsonschema metaschema genericode gml uml xmi lml file datastruct
        modspec revix plurimath unitsml plantuml mermaid ladl openapi asyncapi
      ].freeze

      LML_TYPE_MAP = {
        "String" => "string", "string" => "string",
        "Integer" => "integer", "integer" => "integer",
        "Boolean" => "boolean", "boolean" => "boolean",
        "Float" => "float", "float" => "float",
        "Date" => "date", "DateTime" => "date_time",
        "date_time" => "date_time", "Time" => "time",
        "Uri" => "string"
      }.freeze

      attribute :schema_version, :string, default: SCHEMA_VERSION
      attribute :kind, :string
      attribute :namespace, :string
      attribute :name, :string
      attribute :version, :string
      attribute :title, :string
      attribute :description, :string
      attribute :governance, Governance
      attribute :fields, Field, collection: true, default: -> { [] }
      attribute :xml_namespace, :string
      attribute :xml_prefix, :string

      key_value do
        map "schema_version", to: :schema_version
        map "kind", to: :kind
        map "namespace", to: :namespace
        map "name", to: :name
        map "version", to: :version
        map "title", to: :title
        map "description", to: :description
        map "governance", to: :governance
        map "fields", to: :fields
        map "xml_namespace", to: :xml_namespace
        map "xml_prefix", to: :xml_prefix
      end

      def self.load(path)
        case File.extname(path.to_s).downcase
        when ".json" then from_json(File.read(path, encoding: "UTF-8"))
        else from_yaml(File.read(path, encoding: "UTF-8"))
        end
      end

      def self.parse(content, format: nil)
        text = content.to_s
        kind = format.to_s.downcase
        kind = text.lstrip.start_with?("{") ? "json" : "yaml" if kind.empty?
        case kind
        when "json" then from_json(text)
        when "yaml", "yml" then from_yaml(text)
        else raise ArgumentError, "unsupported adhoc declaration format #{format.inspect}"
        end
      end

      def self.coerce(value)
        case value
        when Declaration then value
        when Hash, GraphRecord then from_hash(GraphCanonical.value(value))
        when String
          File.file?(value) ? load(value) : parse(value)
        else
          raise ArgumentError, "cannot read an adhoc declaration from #{value.class}"
        end
      end

      # build a declaration from an LML model source (the `models X { class
      # Y { attribute … } }` syntax) with the kind/governance supplied by
      # the caller. Scalar LML attribute types and cardinalities map onto
      # Field declarations; unknown types are kept so the validator reports
      # them as typed diagnostics.
      def self.from_lml(source, type: nil, kind: nil, namespace: nil,
                        version: nil, title: nil, description: nil,
                        governance: nil, fields: nil, xml_namespace: nil,
                        xml_prefix: nil)
        require "lutaml/lml"
        content = source.is_a?(String) ? source : source.read
        document = ::Lutaml::Lml.parse_document(content)
        klass_def = select_lml_class(document, type)
        derived_fields = fields || Array(klass_def.attributes).map do |attribute|
          field_from_lml_attribute(attribute)
        end
        gov = case governance
              when Governance then governance
              when Hash then Governance.from_hash(GraphCanonical.value(governance))
              else nil
              end
        declared_name = if kind.to_s.empty?
                          type || klass_def.name.to_s
                        end
        new(
          schema_version: SCHEMA_VERSION,
          kind: kind, namespace: namespace, name: declared_name,
          version: version, title: title, description: description,
          governance: gov, fields: derived_fields,
          xml_namespace: xml_namespace, xml_prefix: xml_prefix,
        )
      end

      def self.select_lml_class(document, type)
        classes = Array(document.classes)
        if !type.nil? && !type.to_s.empty?
          selected = classes.find { |klass| klass.name.to_s == type.to_s }
          raise ArgumentError, "LML source declares no class #{type.inspect}" if selected.nil?

          return selected
        end
        return classes.first if classes.size == 1
        if classes.empty?
          raise ArgumentError, "LML source declares no class"
        end

        names = classes.map { |klass| klass.name.to_s }.join(", ")
        raise ArgumentError,
              "LML source declares multiple classes (#{names}); pass type:"
      end

      def self.field_from_lml_attribute(attribute)
        raw_type = attribute.type.to_s
        type = LML_TYPE_MAP[raw_type] || raw_type
        card = attribute.cardinality
        min = card.nil? ? "" : card.min.to_s
        max = card.nil? ? "" : card.max.to_s
        required = !min.nil? && min.match?(/\A\d+\z/) && min.to_i >= 1
        collection = max == "n" || max == "*" ||
                     (max.match?(/\A\d+\z/) && max.to_i > 1) ||
                     (min.match?(/\A\d+\z/) && min.to_i > 1)
        xml_role = attribute.xml_role.to_s
        Field.new(
          name: attribute.name.to_s,
          type: type,
          required: required,
          collection: collection,
          xml_role: xml_role.empty? ? "element" : xml_role,
        )
      end

      private_class_method :select_lml_class, :field_from_lml_attribute

      # --- derived identity ------------------------------------------------

      def kind_match
        KIND_REF.match(kind.to_s)
      end

      def effective_namespace
        match = kind_match
        match ? match[:namespace] : namespace.to_s
      end

      def effective_name
        match = kind_match
        match ? match[:name] : name.to_s
      end

      def effective_version
        match = kind_match
        return match[:version] if match

        version.to_s
      end

      def base_key
        "#{effective_namespace}:#{effective_name}"
      end

      def reserved_namespace?
        RESERVED_NAMESPACES.include?(effective_namespace)
      end

      def field_map
        Array(fields).each_with_object({}) do |field, map|
          map[field.name.to_s] = field
        end
      end

      def field_named(field_name)
        field_map[field_name.to_s]
      end

      # the kind catalogue entry this declaration mints (GraphKind) — so a
      # resolved catalogue can carry adhoc kinds next to models.yml kinds
      def graph_kind
        GraphKind.new(
          kind: kind,
          namespace: effective_namespace,
          name: effective_name,
          version: effective_version,
          category: "adhoc",
          description: description || title,
          defined_in: governance&.source,
        )
      end

      # fill the derived namespace/name/version attributes from the kind
      # reference when they were not stated; mismatching stated values are
      # kept so the validator can report them
      def normalize!
        match = kind_match
        return self if match.nil?

        self.namespace = match[:namespace] if namespace.to_s.empty?
        self.name = match[:name] if name.to_s.empty?
        self.version = match[:version] if version.to_s.empty?
        self
      end

      def report
        {
          "schema_version" => schema_version,
          "kind" => kind,
          "namespace" => namespace,
          "name" => name,
          "version" => version,
          "title" => title,
          "description" => description,
          "governance" => governance&.report,
          "fields" => Array(fields).map(&:report),
          "xml_namespace" => xml_namespace,
          "xml_prefix" => xml_prefix,
        }.compact
      end
    end
  end
end
