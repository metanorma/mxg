# frozen_string_literal: true

module NextGraph
  # An artifact kind (#28): a capability package — the OutputModel it
  # renders, the graph model kind it consumes, the profile kind it binds and
  # its serializer (a pure OutputModel → bytes implementation). Adding an
  # artifact kind is registration: no engine change.
  class ArtifactKind
    attr_reader :name, :model_kind, :output_model, :profile_kind,
                :description, :serializer_name, :action_name

    def initialize(name:, output_model:, description: nil, model_kind: nil,
                   profile_kind: nil, serializer_name: nil, action_name: nil,
                   serializer: nil, streaming: false)
      @name = name.to_s
      @output_model = output_model.to_s
      @description = description
      @model_kind = model_kind
      @profile_kind = profile_kind
      @serializer_name = serializer_name
      @action_name = action_name
      @serializer = serializer
      @streaming = streaming == true
    end

    # whether the serializer streams its output straight to the destination
    # (the static site writes each route file to disk instead of
    # materializing the whole emitted file set in memory)
    def streaming?
      @streaming == true
    end

    # the serializer object for an OutputModel (the registered factory, or
    # the OutputModel → serializer registry binding for this kind)
    def build_serializer(model, asset_files: {}, **options)
      if @serializer
        return call_serializer(@serializer, model, asset_files, options)
      end

      registration = OutputModels::SerializerRegistry.for_artifact_kind(@name)
      return nil unless registration

      registration.build(model, asset_files: asset_files, **options)
    end

    # render the OutputModel to emitted bytes/files through the serializer
    def emit(model, asset_files: {}, **options)
      serializer = build_serializer(model, asset_files: asset_files,
                                    **options) or
        raise GraphActionError,
              "artifact kind #{@name.inspect} has no registered serializer"
      serializer.emit
    end

    # write the OutputModel straight to +destination+ through the
    # serializer's streaming write: no whole-site file set in memory,
    # returns the serializer's EmitResult (metadata, diagnostics, paths)
    def stream_write(model, destination, asset_files: {}, **options)
      serializer = build_serializer(model, asset_files: asset_files,
                                    **options) or
        raise GraphActionError,
              "artifact kind #{@name.inspect} has no registered serializer"
      serializer.write(destination)
    end

    # does this artifact kind cover a graph model kind
    def accepts_model_kind?(kind)
      @model_kind.to_s == kind.to_s
    end

    def report
      {
        "name" => @name,
        "model_kind" => @model_kind,
        "output_model" => @output_model,
        "profile_kind" => @profile_kind,
        "serializer" => @serializer_name,
        "action" => @action_name,
        "description" => @description,
      }.compact
    end

    private

    # serializers registered directly on the kind keep the two-argument
    # (model, asset_files) contract; option-carrying factories accept the
    # options hash as a third argument
    def call_serializer(factory, model, asset_files, options)
      return factory.call(model, asset_files) if options.empty?

      arity = factory.parameters.count do |kind, _|
        kind == :req || kind == :opt
      end
      if arity <= 2
        factory.call(model, asset_files.merge(options))
      else
        factory.call(model, asset_files, options)
      end
    end
  end

  # The artifact-kind registry (#28): the registered artifact kinds, looked
  # up by name (the rendering configuration's output kind: site-spa,
  # site-static, pdf, …) or by the graph model kind they consume.
  class ArtifactKinds
    class << self
      # the default kinds: each is a capability package binding an
      # OutputModel, a profile kind and its serializer
      def defaults
        {
          "site-spa" => ArtifactKind.new(
            name: "site-spa",
            model_kind: "metanorma:site-spa@1",
            output_model: "SiteModel",
            profile_kind: "site",
            serializer_name: "Metanorma::Document::SiteModel::SpaSerializer",
            action_name: "NextGraph::MetanormaCollectionSite",
            description: "The SPA site bundle: index shell, routes, data chunks, search, redirects",
          ),
          "site-static" => ArtifactKind.new(
            name: "site-static",
            model_kind: "metanorma:site-static@1",
            output_model: "SiteModel",
            profile_kind: "site",
            serializer_name: "Metanorma::Document::SiteModel::StaticSerializer",
            action_name: "NextGraph::MetanormaCollectionSite",
            description: "The static site: one self-contained HTML page per route",
            streaming: true,
          ),
          "pdf" => ArtifactKind.new(
            name: "pdf",
            model_kind: "file:metanorma+pdf",
            output_model: "PublicationModel",
            profile_kind: "pdf",
            serializer_name: "Metanorma::Document::SiteModel::PdfSerializer",
            action_name: "NextGraph::MetanormaCollectionPdf",
            description: "The complete-edition publication PDF (per-entry or grouped envelope)",
          ),
          "document-html" => ArtifactKind.new(
            name: "document-html",
            model_kind: "file:metanorma+html",
            output_model: "DocumentModel",
            profile_kind: "document",
            serializer_name: "NextGraph::MetanormaHtml",
            action_name: "NextGraph::MetanormaHtml",
            description: "A Metanorma HTML document compiled from the document model",
          ),
          "document-xml" => ArtifactKind.new(
            name: "document-xml",
            model_kind: "file:metanorma+xml",
            output_model: "DocumentModel",
            profile_kind: "document",
            serializer_name: "NextGraph::MetanormaCompileDocuments",
            action_name: "NextGraph::MetanormaCompileDocuments",
            description: "A Metanorma XML presentation document",
          ),
          "document-set" => ArtifactKind.new(
            name: "document-set",
            model_kind: "metanorma:document-set@1",
            output_model: "DocumentModel",
            serializer_name: "NextGraph::MetanormaCompileDocuments",
            action_name: "NextGraph::MetanormaCompileDocuments",
            description: "A document set (compiled HTML/XML presentation documents)",
          ),
          "collection-graph" => ArtifactKind.new(
            name: "collection-graph",
            model_kind: "metanorma:collection-graph@1",
            output_model: "CollectionGraphModel",
            serializer_name: "NextGraph::MetanormaCollectionGraph",
            action_name: "NextGraph::MetanormaCollectionGraph",
            description: "The collection graph (the semantic model projections read)",
          ),
          "schema-payloads" => ArtifactKind.new(
            name: "schema-payloads",
            model_kind: "express:plain-schema-set@1",
            output_model: "SchemaPayloadModel",
            profile_kind: "schema",
            serializer_name: "NextGraph::ExpressirExport",
            action_name: "NextGraph::ExpressirExport",
            description: "EXPRESS schema payloads (plain schema sets)",
          ),
          "vocabulary" => ArtifactKind.new(
            name: "vocabulary",
            model_kind: "glossarist:managed-concept@3",
            output_model: "VocabularyModel",
            profile_kind: "vocabulary",
            serializer_name: "NextGraph::GlossaristConcepts",
            action_name: "NextGraph::GlossaristConcepts",
            description: "Glossarist concept vocabulary payloads",
          ),
          "diagnostics" => ArtifactKind.new(
            name: "diagnostics",
            output_model: "DiagnosticsModel",
            serializer_name: "NextGraph::GraphDiagnosticReport",
            description: "The aggregated diagnostics report (text/JSON/SARIF/HTML)",
          ),
          "projection" => ArtifactKind.new(
            name: "projection",
            output_model: "ProjectionOutputModel",
            description: "The projection evaluator's OutputModel",
          ),
        }
      end

      def registry
        @registry ||= defaults.dup
      end

      def all
        registry.values
      end

      def names
        registry.keys.sort
      end

      # look up by artifact-kind name or by the graph model kind
      def lookup(name_or_kind)
        key = name_or_kind.to_s
        registry[key] || registry.values.find do |kind|
          kind.model_kind.to_s == key
        end
      end

      def lookup_by_model_kind(model_kind)
        registry.values.find { |kind| kind.model_kind.to_s == model_kind.to_s }
      end

      # register one artifact kind (extension point — adding a kind is
      # registration; the engine never switches on kind names)
      def register(kind)
        registry[kind.name] = kind
      end

      # replace the registry with the defaults (tests / reset); the artifact
      # kinds of the content-extensible output models (AdhocLmlModel,
      # InteropModel) stay registered when their definitions are in the
      # catalogue
      def reset!
        @registry = defaults.dup
        if NextGraph::OutputModels.lookup("InteropModel")
          NextGraph::Interop::Registration.register_artifact_kinds!
        end
        if NextGraph::OutputModels.lookup("AdhocLmlModel")
          NextGraph::AdhocLml::Registration.register_artifact_kinds!
        end
        @registry
      end
    end
  end
end
