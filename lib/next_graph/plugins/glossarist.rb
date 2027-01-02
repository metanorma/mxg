# frozen_string_literal: true

module NextGraph
  module Plugins
    # The glossarist plugin family: the Glossarist concept-model directives
    # (`:glossarist-dataset:`, `glossarist::render[]`,
    # `glossarist::import[]`, `glossarist::import_sections[]`,
    # `glossarist::render_bibliography[]`, `glossarist::render_*[]` and
    # `[glossarist,...]` blocks) expanded to AsciiDoc before ceradoc parses
    # the source, plus the programmatic concept-set loading and rendering
    # API for the `glossarist.concepts` action.
    #
    # Public API (on the plugin instance from
    # `NextGraph::Plugins.plugin("glossarist")`):
    #
    #   load_concepts(path)   — the Array of Glossarist concepts of a
    #                           dataset directory or single concept file
    #                           (the Glossarist library's GlossaryStore,
    #                           plus the legacy multi-document concept
    #                           stream layout, and the flat V1 concept
    #                           layout through GlossaristModelProvider)
    #   concept_set(path)     — a Glossarist::ConceptSet over those concepts
    #   render_concept(concept, **options)  — one concept rendered to
    #                           AsciiDoc through the concept template
    #   render_concepts(concepts, **options) — a concept tree rendered to
    #                           AsciiDoc
    #
    # Rendering options: `depth:` (default 2, the base heading depth),
    # `lang:` (default "eng"), `anchor_prefix:`, `file_system:` (directory
    # Liquid include templates resolve against, default "."),
    # `document_citations:` (a DocumentCitations for parent-document
    # citations) and `non_verbal:` (a NonVerbalRenderer for concept-attached
    # figures/tables/formulas).
    class Glossarist < Plugin
      plugin_name "glossarist"
      processor_names "glossarist"

      TEMPLATES_DIR = File.expand_path("glossarist/liquid_templates", __dir__)
        .freeze

      # A source line that opens one of the plugin's directives.
      DIRECTIVE_REGEXP = /^(?::glossarist-dataset:|glossarist::|\[glossarist,)/

      # One-time runtime bootstrap lock, shared by the memoized family
      # instance; per-document state lives on the Context, never here.
      READY_LOCK = Mutex.new

      # The plugin family loads the Glossarist and Liquid runtimes lazily,
      # only when a directive is present or the public API is called, so a
      # document without glossarist content pays no load cost.
      class << self
        def ensure_ready!
          return if @ready

          READY_LOCK.synchronize do
            return if @ready

            require "glossarist"
            Liquid::PolyfillIndexedAccess.apply!
            Liquid::WithGlossaristContext
            Liquid::CustomFilters::Filters
            Liquid::PluginEnvironment
            Liquid::ManagedConceptDrop
            Liquid::ManagedConceptDataDrop
            Liquid::LocalizationCollectionDrop
            @ready = true
          end
        end
      end

      autoload :BibliographyRenderer,
               "next_graph/plugins/glossarist/bibliography_renderer"
      autoload :ConceptFilter, "next_graph/plugins/glossarist/concept_filter"
      autoload :ConceptPathResolver,
               "next_graph/plugins/glossarist/concept_path_resolver"
      autoload :DatasetRegistry,
               "next_graph/plugins/glossarist/dataset_registry"
      autoload :Document, "next_graph/plugins/glossarist/document"
      autoload :DocumentCitations,
               "next_graph/plugins/glossarist/document_citations"
      autoload :FieldFilter, "next_graph/plugins/glossarist/field_filter"
      autoload :LegacyConceptStreams,
               "next_graph/plugins/glossarist/legacy_concept_streams"
      autoload :Liquid, "next_graph/plugins/glossarist/liquid"
      autoload :LiquidRendering,
               "next_graph/plugins/glossarist/liquid_rendering"
      autoload :MentionExtractor,
               "next_graph/plugins/glossarist/mention_extractor"
      autoload :Model, "next_graph/plugins/glossarist/model"
      autoload :NonVerbalFormatters,
               "next_graph/plugins/glossarist/non_verbal_formatters"
      autoload :NonVerbalRenderer,
               "next_graph/plugins/glossarist/non_verbal_renderer"
      autoload :PubidNormalization,
               "next_graph/plugins/glossarist/pubid_normalization"
      autoload :Sanitize, "next_graph/plugins/glossarist/sanitize"
      autoload :SectionCascade,
               "next_graph/plugins/glossarist/section_cascade"
      autoload :SectionFilter, "next_graph/plugins/glossarist/section_filter"
      autoload :SectionMembership,
               "next_graph/plugins/glossarist/section_membership"
      autoload :SectionRenderer,
               "next_graph/plugins/glossarist/section_renderer"
      autoload :SourceProcessor,
               "next_graph/plugins/glossarist/source_processor"
      autoload :TemplateRenderer,
               "next_graph/plugins/glossarist/template_renderer"

      # Expand the Glossarist directives of +text+ into AsciiDoc. One
      # Source instance is kept in the context's plugin state per source
      # parse, so datasets registered in the document are visible to its
      # includes (and vice versa).
      def preprocess_source(text, context)
        return text unless directive?(text)

        self.class.ensure_ready!
        source_for(context).process(text)
      end

      # Load the concepts of a Glossarist dataset directory or single
      # concept file. Datasets the Glossarist library reads directly load
      # through DatasetRegistry (which also covers the legacy
      # multi-document concept-stream layout); the flat legacy V1 concept
      # layout falls back to GlossaristModelProvider.
      #
      # @param path [String] dataset directory or concept YAML file
      # @return [Array<Glossarist::ManagedConcept>]
      def load_concepts(path)
        self.class.ensure_ready!
        absolute = File.expand_path(path.to_s)
        return legacy_concepts(absolute) unless File.directory?(absolute)

        concepts = DatasetRegistry.new.concepts_at(absolute)
        concepts.nil? || concepts.empty? ? legacy_concepts(absolute) : concepts
      end

      # Build a Glossarist::ConceptSet over the dataset's concepts.
      #
      # @param path [String] dataset directory or concept YAML file
      # @param assets [Array] assets for the concept set
      # @return [Glossarist::ConceptSet]
      def concept_set(path, assets: [])
        self.class.ensure_ready!
        ::Glossarist::ConceptSet.new(load_concepts(path), assets)
      end

      # Render one concept to AsciiDoc through the plugin's concept
      # template. Options are documented on the family class.
      def render_concept(concept, depth: 2, lang: "eng", anchor_prefix: nil,
                         file_system: nil, document_citations: nil,
                         non_verbal: nil)
        self.class.ensure_ready!
        template_renderer(file_system: file_system, lang: lang,
                          document_citations: document_citations)
          .render_concept(concept, depth: depth, anchor_prefix: anchor_prefix,
                                   non_verbal: non_verbal)
      end

      # Render a concept collection (with broader/narrower nesting) to
      # AsciiDoc through the plugin's concept template.
      def render_concepts(concepts, depth: 2, lang: "eng",
                          anchor_prefix: nil, file_system: nil,
                          document_citations: nil, non_verbal: nil)
        self.class.ensure_ready!
        template_renderer(file_system: file_system, lang: lang,
                          document_citations: document_citations)
          .render_concepts(concepts, depth: depth, anchor_prefix: anchor_prefix,
                                    non_verbal: non_verbal)
      end

      private

      def directive?(text)
        text.match?(DIRECTIVE_REGEXP)
      end

      def source_for(context)
        state = context.state(name)
        state[:source] ||= Model::Source.new(Model::Document.new(context))
      end

      def legacy_concepts(absolute)
        NextGraph::GlossaristModelProvider.load_concept_set(absolute)
          .concepts.to_a
      end

      def template_renderer(file_system:, lang:, document_citations:)
        TemplateRenderer.new(file_system: file_system || ".",
                             lang: lang,
                             document_citations: document_citations)
      end
    end
  end
end
