# frozen_string_literal: true

module NextGraph
  # Adhoc LML typed extensibility and governance (#45): users define new
  # typed node families as content (a lutaml-model declaration in
  # YAML/JSON, or an LML model source) with typed fields and governance
  # metadata. The declaration is validated (authority, namespace binding,
  # reserved namespaces, field types, version conflict/compatibility),
  # compiled into a Lutaml::Model::Serializable class that serializes to
  # every output serialization (JSON/YAML/XML/key_value), and registered
  # into the node-family registry (NodeFamilies) so graph nodes of the new
  # kind flow into the node contract and views without an engine release.
  module AdhocLml
    autoload :Governance,        "next_graph/adhoc_lml/declaration"
    autoload :Field,             "next_graph/adhoc_lml/declaration"
    autoload :Declaration,       "next_graph/adhoc_lml/declaration"
    autoload :Versioning,        "next_graph/adhoc_lml/validator"
    autoload :Validator,         "next_graph/adhoc_lml/validator"
    autoload :Compiler,          "next_graph/adhoc_lml/compiler"
    autoload :RegistrationResult, "next_graph/adhoc_lml/registry"
    autoload :HydrationResult,   "next_graph/adhoc_lml/registry"
    autoload :NodeResult,        "next_graph/adhoc_lml/registry"
    autoload :Registry,          "next_graph/adhoc_lml/registry"
    autoload :Document,          "next_graph/adhoc_lml/serializer"
    autoload :Serializer,        "next_graph/adhoc_lml/serializer"
    autoload :JsonSerializer,    "next_graph/adhoc_lml/serializer"
    autoload :YamlSerializer,    "next_graph/adhoc_lml/serializer"
    autoload :XmlSerializer,     "next_graph/adhoc_lml/serializer"
    autoload :Registration,      "next_graph/adhoc_lml/registration"

    class << self
      # the global adhoc declaration registry (declarations registered by
      # content are accepted by the graph)
      def registry
        @registry ||= Registry.new
      end

      def reset_registry!(node_families: NodeFamilies)
        @registry = Registry.new(node_families: node_families)
      end

      def register(value, namespaces: nil)
        registry.register(value, namespaces: namespaces)
      end

      def register_content(content, format: nil, namespaces: nil)
        register(Declaration.parse(content, format: format),
                 namespaces: namespaces)
      end

      # the declaration for a registered adhoc kind reference (nil when the
      # kind is not an adhoc-registered one) — the lookup GraphValidator and
      # the node contract consult for kinds minted from content
      def declaration_for(kind)
        registry.declaration_for(kind)
      end

      def registered_kind?(kind)
        !declaration_for(kind).nil?
      end

      def class_for(kind)
        registry.class_for(kind)
      end

      def register_file(path, namespaces: nil)
        register(Declaration.load(path), namespaces: namespaces)
      end

      def register_lml(source, namespaces: nil, **options)
        register(Declaration.from_lml(source, **options),
                 namespaces: namespaces)
      end

      # register the adhoc output model and artifact kinds with the
      # existing serializer registries
      def register!
        Registration.register!
      end
    end

    # register on load so adhoc-json/yaml/xml artifact kinds exist in the
    # projection/artifact registries without extra setup
    Registration.register!
  end
end
