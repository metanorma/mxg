# frozen_string_literal: true

module NextGraph
  # The node-family adapters (#14/#27): one adapter per model library adapts
  # its native models to the node contract — identity, attributes, typed
  # relations, variants, payload, validation hooks and provenance — and
  # knows the typed model tree for expand/collapse (zip/unzip).
  #
  # Adding a model family is a registration, not a switch: register an
  # adapter class (NodeAdapters.register) and its family/namespaces are
  # available to NodeFamilies. The default adapters are the registered
  # default set below; the generic LutaML data adapter is the fallback for
  # any typed LutaML model without a dedicated adapter.
  module NodeAdapters
    autoload :Base, "next_graph/node_adapters/base"
    autoload :Identity, "next_graph/node_adapters/base"
    autoload :Document, "next_graph/node_adapters/document"
    autoload :Relaton, "next_graph/node_adapters/relaton"
    autoload :Pubid, "next_graph/node_adapters/pubid"
    autoload :Glossarist, "next_graph/node_adapters/glossarist"
    autoload :Expressir, "next_graph/node_adapters/expressir"
    autoload :Plurimath, "next_graph/node_adapters/plurimath"
    autoload :Unitsml, "next_graph/node_adapters/unitsml"
    autoload :LutamlData, "next_graph/node_adapters/lutaml_data"
    autoload :NodeTree, "next_graph/node_tree"

    # The default adapters, in lookup order (the generic last fallback).
    DEFAULT_ADAPTERS = %w[
      Document
      Relaton
      Pubid
      Glossarist
      Expressir
      Plurimath
      Unitsml
      LutamlData
    ].freeze

    class << self
      # the registered adapters (instances), in registration order
      def registry
        @registry ||= []
      end

      # register one adapter (an instance or a class); idempotent by class
      def register(adapter)
        instance = adapter.is_a?(Class) ? adapter.new : adapter
        existing = registry.find do |item|
          item.class == instance.class && item.family_name == instance.family_name
        end
        return existing if existing

        registry << instance
        instance
      end

      def adapters
        ensure_defaults!
        registry
      end

      def names
        adapters.map(&:adapter_name)
      end

      # the adapter for a typed model instance (specific adapters first, the
      # generic LutaML fallback last); a kind hint selects the adapter of its
      # namespace directly
      def for_model(model, kind: nil)
        return for_kind(kind) unless kind.to_s.empty?
        return nil if model.nil?

        specific = adapters.reject(&:generic?)
        match = specific.find { |adapter| adapter.handles_model?(model) }
        return match if match

        adapters.find { |adapter| adapter.generic? && adapter.handles_model?(model) }
      end
      alias adapter_for_model for_model

      # the adapter for a kind CURIE (namespace:type@version): the adapter
      # whose namespaces include the kind's namespace, else the generic
      # adapter (the contract still resolves the family by namespace)
      def for_kind(kind_ref)
        adapters.find { |adapter| adapter.handles_kind?(kind_ref) } ||
          adapters.find(&:generic?)
      end
      alias adapter_for_kind for_kind

      # every registered adapter of a node family (the math family carries
      # both Plurimath and UnitsML, for example)
      def adapters_for_family(name)
        adapters.select { |adapter| adapter.family_name.to_s == name.to_s }
      end

      # the primary adapter of a node family, else the generic adapter
      def for_family(name)
        adapters_for_family(name).first || adapters.find(&:generic?)
      end

      def generic
        adapters.find(&:generic?)
      end

      private

      def ensure_defaults!
        return if @defaults_loaded

        @defaults_loaded = true
        DEFAULT_ADAPTERS.each do |name|
          register(const_get(name))
        end
      end
    end
  end
end
