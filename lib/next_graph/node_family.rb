# frozen_string_literal: true

module NextGraph
  # A node family — one model family behind the node contract (#14): the
  # namespace prefixes its kinds come from, its name and its description.
  # The family adapter reads a model node into the node contract (identity,
  # address, variants, attributes, relations).
  class NodeFamily
    attr_reader :name, :namespaces, :description, :category

    def initialize(name:, namespaces:, description: nil, category: nil)
      @name = name.to_s
      @namespaces = Array(namespaces).map(&:to_s)
      @description = description
      @category = category
    end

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
      end

      def lookup(name)
        ensure_default_families!
        registered_families[name.to_s]
      end

      # the node family of a kind reference, nil when the namespace is not
      # registered
      def for_kind(kind_ref)
        namespace = kind_ref.to_s.split(":", 2).first.to_s
        registry.find { |family| family.namespaces.include?(namespace) }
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

      def names
        registry.map(&:name)
      end

      private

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
