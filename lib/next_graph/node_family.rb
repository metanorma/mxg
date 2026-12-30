# frozen_string_literal: true

module NextGraph
  # A node family — one model family behind the node contract (#14): the
  # namespace prefixes its kinds come from, its name and its description.
  # The family adapter reads a model node into the node contract (identity,
  # address, variants, attributes, relations, payload, validation,
  # provenance) and expands/collapses its typed model tree (zip/unzip).
  class NodeFamily
    attr_reader :name, :namespaces, :description, :category

    def initialize(name:, namespaces:, description: nil, category: nil,
                   adapter: nil)
      @name = name.to_s
      @namespaces = Array(namespaces).map(&:to_s)
      @description = description
      @category = category
      @adapter = adapter
    end

    # the family's primary node adapter (registered in NodeAdapters)
    def adapter
      @adapter ||= NodeAdapters.for_family(@name)
    end

    # every adapter registered for this family (a family may carry several,
    # e.g. math: Plurimath and UnitsML)
    def adapters
      registered = NodeAdapters.adapters_for_family(@name)
      registered.empty? && @adapter ? [@adapter] : registered
    end

    def explicit_adapter
      @adapter
    end

    # the adapter of this family that handles a model or kind (a family may
    # carry several, e.g. math: Plurimath and UnitsML)
    def adapter_for(model = nil, kind: nil)
      return NodeAdapters.for_kind(kind) if model.nil? && !kind.to_s.empty?

      NodeAdapters.for_model(model, kind: kind) || adapter
    end

    # the adapter surface through the family: build a contract or
    # expand/collapse a model tree through the family's adapter
    def kind_for(model, hint: nil)
      adapter_for(model).kind_for(model, hint: hint)
    end

    def contract(model, **options)
      adapter_for(model, kind: options[:kind]).contract(model, family: self, **options)
    end

    def identity(model, **options)
      adapter_for(model, kind: options[:kind]).identity(model, **options)
    end

    def expand(model, **options)
      NodeAdapters::NodeTree.unzip(model, adapter: adapter_for(model), **options)
    end
    alias unzip expand

    def collapse(nodes, **options)
      NodeAdapters::NodeTree.zip(nodes, **options)
    end
    alias zip collapse

    def namespace_of(kind_ref)
      kind_ref.to_s.split(":", 2).first.to_s
    end

    def accepts_kind?(kind_ref)
      @namespaces.include?(namespace_of(kind_ref))
    end

    def report
      {
        "name" => @name,
        "namespaces" => @namespaces,
        "category" => @category,
      }.compact
    end
  end

  # The node-family registry: the registered node families and the lookup
  # from a kind reference (namespace:type@version) to its family. A kind in
  # models.yml must resolve to a registered family; unknown kinds are
  # diagnostics.
  class NodeFamilies
    CLASSES = {
      "document" => {
        namespaces: %w[ceradoc standoc metanorma edoxen],
        description: "Document components — the ceradoc / Metanorma::Document model tree " \
                     "(clause, paragraph, term, table, figure, formula, note, example, …) " \
                     "and the collection / Edoxen document models",
      },
      "bibliography" => {
        namespaces: %w[relaton],
        description: "Bibliography — Relaton bibliography models (bibdata, bibitem, citations)",
      },
      "identifier" => {
        namespaces: %w[pubid],
        description: "Identifiers — Pubid identifier models and PubID Format Schemas",
      },
      "concept" => {
        namespaces: %w[glossarist],
        description: "Concepts / terms — Glossarist concept models",
      },
      "schema" => {
        namespaces: %w[express xsd jsonschema metaschema genericode gml uml xmi lml],
        description: "Schemas — Expressir / lutaml-express entities, types, functions, rules " \
                     "and the schema model families",
      },
      "plugin" => {
        namespaces: %w[openapi asyncapi],
        description: "Plugin API document models (OpenAPI, AsyncAPI)",
      },
      "data" => {
        namespaces: %w[file datastruct modspec revix],
        description: "Data — file models, LutaML-model / lml adhoc data, suites, revisions",
      },
      "math" => {
        namespaces: %w[plurimath unitsml],
        description: "Math and units — Plurimath presentation/semantic trees and UnitsML units",
      },
      "diagram" => {
        namespaces: %w[plantuml mermaid],
        description: "Diagram source models",
      },
      "profile" => {
        namespaces: %w[ladl],
        description: "Profiles — the LADL label style profile",
      },
      "custom" => {
        namespaces: %w[acme iho],
        description: "User-defined LML schemas bound through namespaces",
      },
    }.freeze

    # collection graph nodes carry bare kinds (publication, edition,
    # section, schema-entity, …) — the family of a bare collection kind
    COLLECTION_KIND_FAMILIES = {
      "schema" => "schema",
      "schema-entity" => "schema",
      "concept" => "concept",
      "formula" => "math",
      "resource" => "data",
      "attachment" => "data",
    }.freeze

    class << self
      # the registered node families (the declarative table above plus any
      # families registered by extensions)
      def registry
        ensure_default_families!
        registered_families.values
      end

      # the families registered so far, keyed by name
      def registered_families
        @registered_families ||= {}
      end

      # register one node family (extension point)
      def register(family)
        ensure_default_families!
        registered_families[family.name] = family
        if family.explicit_adapter
          NodeAdapters.register(family.explicit_adapter)
        end
        family
      end

      # register one node-family adapter (extension point, OCP): the adapter
      # joins the adapter registry and its family is created (or its
      # namespaces extended) in the family registry
      def register_adapter(adapter)
        instance = NodeAdapters.register(adapter)
        register(adapter_family(instance))
        instance
      end

      def lookup(name)
        ensure_default_families!
        registered_families[name.to_s]
      end

      # the node family of a kind reference, nil when the namespace is not
      # registered. A registered adhoc family takes precedence over a
      # built-in family sharing its namespace (e.g. an adhoc acme schema
      # over the built-in custom family)
      def for_kind(kind_ref)
        namespace = kind_ref.to_s.split(":", 2).first.to_s
        matches = registry.select { |family| family.namespaces.include?(namespace) }
        matches.find { |family| family.category.to_s == "adhoc" } || matches.first
      end

      def family_for_kind?(kind_ref)
        !for_kind(kind_ref).nil?
      end

      # the node family of a model node kind: namespaced kind references
      # resolve by namespace; bare collection-node kinds resolve to the
      # collection family map (document by default)
      def family_for_node_kind(kind_ref)
        value = kind_ref.to_s
        return for_kind(value) if value.include?(":")

        lookup(COLLECTION_KIND_FAMILIES[value] || "document")
      end

      # the node adapter of a kind reference (the family's registered
      # adapter; nil for an unknown namespace)
      def adapter_for_kind(kind_ref)
        family = for_kind(kind_ref)
        return nil unless family

        NodeAdapters.for_kind(kind_ref) || family.adapter
      end

      # the node adapter that handles a typed model instance
      def adapter_for_model(model, kind: nil)
        NodeAdapters.for_model(model, kind: kind)
      end

      def names
        registry.map(&:name)
      end

      private

      def adapter_family(adapter)
        name = adapter.family_name.to_s
        namespaces = Array(adapter.namespaces).map(&:to_s)
        family = lookup(name)
        return NodeFamily.new(
          name: name, namespaces: namespaces,
          description: adapter.description,
          category: adapter.category || name,
          adapter: adapter,
        ) if family.nil?

        merged = (family.namespaces + namespaces).uniq
        if merged == family.namespaces
          family
        else
          NodeFamily.new(
            name: family.name, namespaces: merged,
            description: family.description, category: family.category,
            adapter: family.explicit_adapter,
          )
        end
      end

      def ensure_default_families!
        @registered_families ||= {}
        CLASSES.each do |name, definition|
          next if @registered_families.key?(name)

          @registered_families[name] = NodeFamily.new(
            name: name,
            namespaces: definition[:namespaces],
            description: definition[:description],
            category: name,
          )
        end
      end
    end
  end
end
