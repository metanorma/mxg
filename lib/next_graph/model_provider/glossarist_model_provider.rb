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

      # Load a concept-set model from a dataset directory (root) or one
      # concept file (path). Dataset layouts the Glossarist library reads
      # directly (V2/V3 concept documents, split concept/ datasets) load
      # through GlossaryStore; the flat legacy V1 layout (concept files
      # beside bib.yaml) loads file by file and converts each concept to a
      # managed concept.
      def load_concept_set(path)
        concepts = if File.directory?(path)
                     directory_concepts(path)
                   else
                     concept_file_concepts(path)
                   end
        Glossarist::ConceptSet.new(concepts, [])
      end

      def load_root(_kind, root)
        load_concepts(root)
      end

      def directory_concepts(root)
        store = Glossarist::GlossaryStore.new
        store.load_directory(root)
        concepts = store.concepts
        return concepts if concepts.any?

        load_concepts(root).map { |concept| managed_concept(concept) }
      end

      def concept_file_concepts(path)
        concept = load_concept(path)
        concept ? [managed_concept(concept)] : []
      end

      def managed_concept(concept)
        return concept if concept.is_a?(Glossarist::ManagedConcept)
        return concept unless concept.is_a?(Glossarist::V1::Concept)

        normalize_legacy_sources(concept).to_managed_concept
      rescue Psych::SyntaxError, Lutaml::Model::InvalidFormatError
        # Legacy concept files whose citation shape the library's V1
        # conversion cannot parse stay as the V1 concept model.
        concept
      end

      # Legacy V1 concept files write a citation ref as a scalar string
      # (`origin.ref: "ISO ..."`). The V1 conversion parses language blocks
      # through the base Citation model, whose Ref mapping expects the
      # structured `{source:, id:, version:}` form, while the V3 citation
      # mapping accepts either. Normalize the scalar to the structured form
      # in the model's language-block hashes before conversion.
      def normalize_legacy_sources(concept)
        blocks = concept.language_blocks
        return concept unless blocks.is_a?(Hash)

        concept.language_blocks = blocks.transform_values do |block|
          normalize_citation_values(block)
        end
        concept
      end

      def normalize_citation_values(value)
        case value
        when Hash
          value.each_with_object({}) do |(key, item), normalized|
            normalized[key] =
              if citation_key?(key) && item.is_a?(Hash)
                normalize_citation(item)
              else
                normalize_citation_values(item)
              end
          end
        when Array
          value.map { |item| normalize_citation_values(item) }
        else
          value
        end
      end

      def citation_key?(key)
        key == "origin" || key == "sourced_from"
      end

      def normalize_citation(citation)
        ref = citation["ref"]
        return citation unless ref.is_a?(String)

        citation.merge("ref" => { "source" => ref })
      end
    end
  end
end
