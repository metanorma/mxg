# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # ModelProvider — the consistent interface between the graph and the
  # domain model libraries (Glossarist, Relaton, Edoxen, ...). A provider
  # maps graph model kinds to LutaML model classes and loads instances
  # through lutaml-model; graph models carry those LutaML models as content.
  class ModelProvider
    class << self
      def provider_name
        raise NotImplementedError, "#{name} must declare a provider_name"
      end

      def kinds
        []
      end

      def model_class(_kind)
        raise NotImplementedError, "#{name} must map kinds to model classes"
      end

      def load(kind, path)
        model_class(kind).from_yaml(File.read(path))
      end

      # Load a graph model's content through its provider: a file model
      # reads one file, a root model reads the directory of same-kind
      # models. Providers without root support reject a root explicitly.
      def load_model(kind, path: nil, root: nil)
        provider = for_kind(kind)
        raise GraphResolutionError, "no model provider for kind #{kind}" unless provider

        root ? provider.load_root(kind, root) : provider.load(kind, path)
      end

      def load_root(kind, root)
        raise NotImplementedError, "#{name} cannot load a root for #{kind}"
      end

      def for_kind(kind)
        implementations.find { |provider| provider.kinds.include?(kind) }
      end

      def model_class_for(kind)
        provider = for_kind(kind)
        raise GraphResolutionError, "no model provider for kind #{kind}" unless provider

        provider.model_class(kind)
      end

      def implementations
        [GlossaristModelProvider, RelatonModelProvider, EdoxenModelProvider]
      end
    end
  end
end
