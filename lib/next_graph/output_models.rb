# frozen_string_literal: true

module NextGraph
  # An OutputModel definition (#28): the canonical intermediate
  # representation a projection emits — its name, schema version, the model
  # kinds it covers and the serializers that render it to bytes.
  class OutputModelDefinition
    attr_reader :name, :schema_version, :description, :model_kinds, :serializers

    def initialize(name:, schema_version: "1", description: nil,
                   model_kinds: [], serializers: [])
      @name = name.to_s
      @schema_version = schema_version.to_s
      @description = description
      @model_kinds = Array(model_kinds).map(&:to_s)
      @serializers = Array(serializers).map(&:to_s)
    end

    def covers_model_kind?(kind)
      @model_kinds.include?(kind.to_s)
    end

    # the OutputModel → serializer registry bindings for this OutputModel
    def serializer_registrations
      OutputModels.serializers_for(name)
    end

    def serializer_for(format = nil)
      OutputModels.serializer_for(name, format)
    end

    def build_serializer(format = nil, model: nil, **options)
      OutputModels.build_serializer(name, format, model: model, **options)
    end

    def report
      {
        "name" => @name,
        "schema_version" => @schema_version,
        "description" => @description,
        "model_kinds" => @model_kinds,
        "serializers" => @serializers,
      }.compact
    end
  end

  # The OutputModel catalogue (#28): the canonical output models the
  # runner and the document-collection pipeline emit. An OutputModel is the
  # intermediate representation; serializers are pure OutputModel → bytes
  # and never read the graph.
  class OutputModels
    class << self
      def defaults
        {
          "SiteModel" => OutputModelDefinition.new(
            name: "SiteModel",
            description: "Target-independent site model: routes, view entries, navigation, " \
                         "search index, redirects, sitemap/robots (SPA + static serializers)",
            model_kinds: %w[metanorma:site-spa@1 metanorma:site-static@1],
            serializers: %w[
              Metanorma::Document::SiteModel::SpaSerializer
              Metanorma::Document::SiteModel::StaticSerializer
            ],
          ),
          "PublicationModel" => OutputModelDefinition.new(
            name: "PublicationModel",
            description: "Complete-edition publication model — the grouped/single-publication " \
                         "envelope rendered through the profile's XSL",
            model_kinds: %w[file:metanorma+pdf],
            serializers: %w[
              Metanorma::Document::SiteModel::PdfSerializer
              NextGraph::MetanormaCollectionPdf
              NextGraph::MetanormaProcessor::EditionEnvelope
              NextGraph::MetanormaProcessor::DocumentPdf
            ],
          ),
          "DocumentModel" => OutputModelDefinition.new(
            name: "DocumentModel",
            description: "Document emissions — HTML/XML presentation documents and document sets",
            model_kinds: %w[file:metanorma+html file:metanorma+xml
                            metanorma:document-set@1 metanorma:html-set@1],
            serializers: %w[
              Metanorma::Document::SiteModel::DocumentSerializer
              NextGraph::MetanormaHtml
              NextGraph::MetanormaCompileDocuments
            ],
          ),
          "CollectionGraphModel" => OutputModelDefinition.new(
            name: "CollectionGraphModel",
            description: "The collection graph — the semantic model the projections read",
            model_kinds: %w[metanorma:collection-graph@1],
            serializers: %w[NextGraph::OutputModels::CollectionGraphSerializer],
          ),
          "SchemaPayloadModel" => OutputModelDefinition.new(
            name: "SchemaPayloadModel",
            description: "EXPRESS schema schema/site payloads",
            model_kinds: %w[express:plain-schema-set@1 express:schema-manifest@1],
            serializers: %w[
              NextGraph::OutputModels::SchemaPayloadSerializer
              NextGraph::ExpressirExport
            ],
          ),
          "VocabularyModel" => OutputModelDefinition.new(
            name: "VocabularyModel",
            description: "Glossarist concept / vocabulary payloads",
            model_kinds: %w[glossarist:managed-concept@3 glossarist:concept@3],
            serializers: %w[
              NextGraph::OutputModels::VocabularySerializer
              NextGraph::GlossaristConcepts
            ],
          ),
          "DiagnosticsModel" => OutputModelDefinition.new(
            name: "DiagnosticsModel",
            description: "Typed diagnostics rendered as text, JSON, SARIF or HTML",
            serializers: %w[
              NextGraph::OutputModels::DiagnosticsSerializer
              NextGraph::GraphDiagnosticReport
            ],
          ),
          "ProjectionOutputModel" => OutputModelDefinition.new(
            name: "ProjectionOutputModel",
            description: "The projection evaluator's OutputModel: selected entries, emitted " \
                         "artifact kinds, label/presentation bindings and fidelity contract",
            serializers: %w[NextGraph::OutputModels::ProjectionPayloadSerializer],
          ),
        }
      end

      def registry
        @registry ||= defaults.dup
      end

      def lookup(name)
        registry[name.to_s]
      end

      def register(definition)
        registry[definition.name] = definition
      end

      def names
        registry.keys.sort
      end

      def all
        registry.values
      end
    end
  end
end

require_relative "output_models/serializer_registry"
