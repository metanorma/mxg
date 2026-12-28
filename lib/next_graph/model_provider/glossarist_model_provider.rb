# frozen_string_literal: true

require "glossarist"

module NextGraph
  # GlossaristModelProvider — thin binding over the real Glossarist
  # library. The sample datasets are Glossarist V1 concept files; the
  # library's V1::Concept loader classifies each file (returning nil for
  # non-concept files such as the bibliography).
  class GlossaristModelProvider < ModelProvider
    class << self
      def provider_name
        "glossarist"
      end

      def kinds
        [
          "glossarist:managed-concept@3",
          "glossarist:managed-concept@2",
          "glossarist:concept-set@1"
        ]
      end

      def model_class(kind)
        case kind
        when "glossarist:managed-concept@3", "glossarist:managed-concept@2"
          Glossarist::V1::Concept
        when "glossarist:concept-set@1"
          Lutaml::Model::Collection
        else
          raise GraphResolutionError, "glossarist provider has no model for kind #{kind}"
        end
      end

      def load_concept(path)
        concept = Glossarist::V1::Concept.from_yaml(File.read(path))
        concept if concept.is_a?(Glossarist::V1::Concept) && concept.termid? && !concept.termid.empty?
      rescue Psych::SyntaxError, Lutaml::Model::InvalidFormatError
        nil
      end

      def load_concepts(root)
        paths = Dir.children(root).map { |entry| File.join(root, entry) }
        paths.select! { |path| File.file?(path) }
        paths.sort.filter_map { |path| load_concept(path) }
      end

      def load_root(_kind, root)
        load_concepts(root)
      end
    end
  end
end
