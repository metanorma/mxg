# frozen_string_literal: true

require_relative "../output_models"
require_relative "emitted_file"
require_relative "serializers"

module NextGraph
  class OutputModels
    # One registered OutputModel → serializer binding: the OutputModel it
    # renders, the formats/artifact kinds it serves, its media type and the
    # serializer factory. Adding a serializer is registration — no engine
    # change.
    class SerializerRegistration
      attr_reader :name, :output_model, :format, :aliases, :artifact_kinds,
                  :media_type, :description

      def initialize(name:, output_model:, format:, aliases: [],
                     artifact_kinds: [], media_type: nil, description: nil,
                     serializer: nil, &block)
        @name = name.to_s
        @output_model = output_model.to_s
        @format = format.to_s
        @aliases = Array(aliases).map(&:to_s)
        @artifact_kinds = Array(artifact_kinds).map(&:to_s)
        @media_type = media_type
        @description = description
        @serializer = serializer || block
        raise ArgumentError, "serializer #{@name.inspect} needs a factory" if @serializer.nil?
      end

      # build the serializer for an OutputModel; options are passed to the
      # registered factory (asset_files, profile/stylesheet options, …).
      # Keyword factories (`|model, **options|`) receive keywords; positional
      # factories (`|model|`, `|model, asset_files|`) keep their contract.
      def build(model, **options)
        if @serializer.is_a?(Class)
          @serializer.new(model, **options)
        elsif keyword_factory?
          @serializer.call(model, **options)
        else
          positional_build(model, options)
        end
      end

      def matches_format?(token)
        value = token.to_s
        return false if value.empty?

        format == value || aliases.include?(value) ||
          artifact_kinds.include?(value)
      end

      def matches_output_model?(name)
        output_model == name.to_s
      end

      def report
        {
          "name" => @name,
          "output_model" => @output_model,
          "format" => @format,
          "aliases" => @aliases,
          "artifact_kinds" => @artifact_kinds,
          "media_type" => @media_type,
          "description" => @description,
        }.compact
      end

      private

      def keyword_factory?
        @serializer.parameters.any? do |kind, _|
          kind == :keyrest || kind == :key || kind == :keyreq
        end
      end

      def positional_build(model, options)
        count = @serializer.parameters.count do |kind, _|
          kind == :req || kind == :opt
        end
        return @serializer.call(model) if count <= 1

        asset_files = options[:asset_files]
        asset_files = options if asset_files.nil?
        @serializer.call(model, asset_files)
      end
    end

    # The OutputModel → serializer registry (#28): every serializer is bound
    # to its OutputModel and the artifact kinds/formats it renders. Lookups
    # resolve by serializer name, OutputModel name (or a model instance),
    # format alias and artifact kind.
    class SerializerRegistry
      MODEL_OUTPUT_MODELS = {
        "Metanorma::Document::SiteModel" => "SiteModel",
        "Metanorma::Document::Collection::Graph" => "CollectionGraphModel",
        "NextGraph::Projection::OutputModel" => "ProjectionOutputModel",
        "NextGraph::GraphDiagnosticReport" => "DiagnosticsModel",
        "Expressir::Model::Repository" => "SchemaPayloadModel",
        "Expressir::Model::Declarations::Schema" => "SchemaPayloadModel",
        "Expressir::SchemaManifest" => "SchemaPayloadModel",
        "Glossarist::ConceptSet" => "VocabularyModel",
        "Glossarist::ManagedConcept" => "VocabularyModel",
        "Glossarist::V3::ManagedConcept" => "VocabularyModel",
      }.freeze

      class << self
        # the built-in OutputModel → serializer bindings: SiteModel (SPA
        # data and static), publication PDF, EXPRESS schema payloads, the
        # portable projection/site payloads, diagnostics and document models
        def defaults
          [
            SerializerRegistration.new(
              name: "Metanorma::Document::SiteModel::SpaSerializer",
              output_model: "SiteModel",
              format: "site-spa",
              aliases: %w[spa site-data site-spa-data],
              artifact_kinds: %w[site-spa],
              media_type: "application/vnd.metanorma.site-spa+json",
              description: "The SPA site bundle: site bundle, route data chunks and runtime assets",
              serializer: lambda do |model, **options|
                require "metanorma/document"
                opts = options.dup
                asset_files = opts.delete(:asset_files) || {}
                Metanorma::Document::SiteModel::SpaSerializer.new(
                  model, asset_files: asset_files, **opts
                )
              end,
            ),
            SerializerRegistration.new(
              name: "Metanorma::Document::SiteModel::StaticSerializer",
              output_model: "SiteModel",
              format: "site-static",
              aliases: %w[static site-html site-static-html],
              artifact_kinds: %w[site-static],
              media_type: "text/html",
              description: "The static site: one self-contained HTML page per route",
              serializer: lambda do |model, **options|
                require "metanorma/document"
                opts = options.dup
                asset_files = opts.delete(:asset_files) || {}
                Metanorma::Document::SiteModel::StaticSerializer.new(
                  model, asset_files: asset_files, **opts
                )
              end,
            ),
            SerializerRegistration.new(
              name: "Metanorma::Document::SiteModel::PdfSerializer",
              output_model: "PublicationModel",
              format: "pdf",
              aliases: %w[
                publication publication-pdf complete-edition-pdf
                NextGraph::MetanormaCollectionPdf
                NextGraph::MetanormaProcessor::EditionEnvelope
                NextGraph::MetanormaProcessor::DocumentPdf
              ],
              artifact_kinds: %w[pdf],
              media_type: "application/pdf",
              description: "The complete-edition publication PDF (per-entry or grouped envelope)",
              serializer: lambda do |model, **options|
                require "metanorma/document"
                opts = options.dup
                opts.delete(:asset_files)
                Metanorma::Document::SiteModel::PdfSerializer.new(model, **opts)
              end,
            ),
            SerializerRegistration.new(
              name: "NextGraph::OutputModels::SchemaPayloadSerializer",
              output_model: "SchemaPayloadModel",
              format: "schema-payloads",
              aliases: %w[
                schema schema-payload plain-schema-set plain-schema-sets express
                NextGraph::ExpressirExport
              ],
              artifact_kinds: %w[schema-payloads],
              media_type: SchemaPayloadSerializer::MEDIA_TYPE,
              description: "EXPRESS schema payloads rendered as plain schema-set files",
              serializer: lambda do |model, **options|
                SchemaPayloadSerializer.new(model, **options)
              end,
            ),
            SerializerRegistration.new(
              name: "NextGraph::OutputModels::ProjectionPayloadSerializer",
              output_model: "ProjectionOutputModel",
              format: "projection",
              aliases: %w[projection-payload site-payloads site-pages portable-output],
              artifact_kinds: %w[projection],
              media_type: "application/json",
              description: "The portable projection OutputModel payloads: output model, routes and site pages",
              serializer: lambda do |model, **options|
                ProjectionPayloadSerializer.new(model, **options)
              end,
            ),
            SerializerRegistration.new(
              name: "NextGraph::OutputModels::DiagnosticsSerializer",
              output_model: "DiagnosticsModel",
              format: "diagnostics",
              aliases: %w[
                diagnostic-report diagnostics-report NextGraph::GraphDiagnosticReport
              ],
              artifact_kinds: %w[diagnostics],
              media_type: "application/json",
              description: "The diagnostics report rendered as JSON, text, SARIF or HTML",
              serializer: lambda do |model, **options|
                DiagnosticsSerializer.new(model, **options)
              end,
            ),
            SerializerRegistration.new(
              name: "NextGraph::OutputModels::VocabularySerializer",
              output_model: "VocabularyModel",
              format: "vocabulary",
              aliases: %w[
                concepts glossarist vocabulary-payloads NextGraph::GlossaristConcepts
              ],
              artifact_kinds: %w[vocabulary],
              media_type: VocabularySerializer::MEDIA_TYPE,
              description: "Glossarist concept vocabulary payloads (one YAML file per concept)",
              serializer: lambda do |model, **options|
                VocabularySerializer.new(model, **options)
              end,
            ),
            SerializerRegistration.new(
              name: "NextGraph::OutputModels::CollectionGraphSerializer",
              output_model: "CollectionGraphModel",
              format: "collection-graph",
              aliases: %w[
                graph collection-graph-json NextGraph::MetanormaCollectionGraph
              ],
              artifact_kinds: %w[collection-graph],
              media_type: CollectionGraphSerializer::MEDIA_TYPE,
              description: "The collection graph as canonical JSON",
              serializer: lambda do |model, **options|
                CollectionGraphSerializer.new(model, **options)
              end,
            ),
            SerializerRegistration.new(
              name: "Metanorma::Document::SiteModel::DocumentSerializer",
              output_model: "DocumentModel",
              format: "document-xml",
              aliases: %w[
                document document-model presentation-xml
                NextGraph::MetanormaHtml NextGraph::MetanormaCompileDocuments
              ],
              artifact_kinds: %w[document-xml],
              media_type: "application/xml",
              description: "Per-document presentation XML from the site/document model",
              serializer: lambda do |model, **options|
                require "metanorma/document"
                opts = options.dup
                opts.delete(:asset_files)
                Metanorma::Document::SiteModel::DocumentSerializer.new(model, **opts)
              end,
            ),
          ]
        end

        def registry
          @registry ||= defaults.each_with_object({}) do |registration, map|
            map[registration.name] = registration
          end
        end

        def all
          registry.values
        end

        def names
          registry.keys.sort
        end

        # register one serializer binding (or build one from keywords/block)
        def register(registration = nil, **attributes, &block)
          reg = if registration.is_a?(SerializerRegistration)
                  registration
                else
                  attributes[:name] = registration if registration && !attributes.key?(:name)
                  attributes[:serializer] ||= block if block
                  SerializerRegistration.new(**attributes)
                end
          registry[reg.name] = reg
        end

        # substitute the registry with the defaults (tests / reset); an
        # AdhocLmlModel or InteropModel definition already in the catalogue
        # keeps its registered serializer bindings
        def reset!
          @registry = nil
          registry
          if OutputModels.lookup("AdhocLmlModel")
            NextGraph::AdhocLml::Registration.register_serializer_bindings!
          end
          if OutputModels.lookup("InteropModel")
            NextGraph::Interop::Registration.register_serializer_bindings!
          end
          registry
        end

        # Look up a serializer binding by output model plus format/kind, or
        # by any serializer name/format alias/artifact kind.
        def lookup(output_model_or_key, positional_format = nil, **options)
          format = options[:format] || positional_format
          key = output_model_or_key.to_s
          return registry[key] if format.nil? && registry.key?(key)

          output_model = output_model_key(output_model_or_key)
          candidates = for_output_model(output_model)
          unless candidates.empty?
            unless format.nil? || format.to_s.empty?
              matched = candidates.find { |item| item.matches_format?(format) }
              return matched if matched
            else
              return candidates.first
            end
          end

          token = format.to_s.empty? ? key : format.to_s
          by_format = all.find { |item| item.matches_format?(token) }
          return by_format if by_format

          by_name = all.find do |item|
            item.name == token || item.name.split("::").last == token
          end
          return by_name if by_name

          nil
        end

        # all serializer bindings for an OutputModel (optionally filtered by
        # format/artifact kind), e.g. SiteModel → SPA + static
        def for_output_model(output_model, positional_format = nil,
                             **options)
          format = options[:format] || positional_format
          name = output_model_key(output_model) || output_model.to_s
          matches = all.select { |item| item.matches_output_model?(name) }
          return matches if format.nil? || format.to_s.empty?

          matches.select { |item| item.matches_format?(format) }
        end

        # the serializer binding serving an artifact kind/format (or an
        # artifact kind's OutputModel + kind)
        def for_artifact_kind(kind)
          token = kind.to_s
          return nil if token.empty?

          exact = all.find { |item| item.artifact_kinds.include?(token) }
          return exact if exact

          all.find { |item| item.matches_format?(token) }
        end

        # build the serializer for an OutputModel and format; returns nil
        # when nothing is registered
        def build(output_model, positional_format = nil, model: nil, **options)
          format = options.delete(:format) || positional_format
          if model.nil? && model_instance?(output_model)
            model = output_model
            output_model = output_model_name_for(model)
          end
          registration = lookup(output_model, format)
          return nil unless registration

          registration.build(model, **options)
        end

        # build and run the serializer, returning its emitted result
        def emit(output_model, positional_format = nil, model: nil, **options)
          format = options.delete(:format) || positional_format
          serializer = build(output_model, format, model: model, **options)
          unless serializer
            raise GraphActionError,
                  "no serializer registered for OutputModel #{output_model.inspect}" \
                  "#{format ? " format #{format.inspect}" : ''}"
          end

          serializer.emit
        end

        def build_for_artifact_kind(kind, model:, **options)
          registration = for_artifact_kind(kind)
          return nil unless registration

          registration.build(model, **options)
        end

        def emit_for_artifact_kind(kind, model:, **options)
          serializer = build_for_artifact_kind(kind, model: model, **options)
          unless serializer
            raise GraphActionError,
                  "artifact kind #{kind.inspect} has no registered serializer"
          end

          serializer.emit
        end

        # the OutputModel name of a model instance/class or symbolic name
        def output_model_name_for(value)
          return nil if value.nil?
          if value.is_a?(Class) || value.is_a?(Module)
            class_name = value.name.to_s
            return MODEL_OUTPUT_MODELS[class_name] || class_name.split("::").last
          end
          return nil if value.is_a?(String) || value.is_a?(Symbol)

          class_name = value.class.name.to_s
          MODEL_OUTPUT_MODELS[class_name] || class_name.split("::").last
        end

        # resolve an OutputModel reference: a model instance/class, a known
        # OutputModel name, or its fully qualified class name
        def output_model_key(value)
          unless value.is_a?(String) || value.is_a?(Symbol)
            return output_model_name_for(value)
          end

          name = value.to_s
          return name if OutputModels.lookup(name)
          return MODEL_OUTPUT_MODELS[name] if MODEL_OUTPUT_MODELS.key?(name)
          return name if all.any? { |item| item.matches_output_model?(name) }

          nil
        end

        private

        def model_instance?(value)
          return false if value.nil?
          return false if value.is_a?(String) || value.is_a?(Symbol)
          return false if value.is_a?(Class) || value.is_a?(Module)

          true
        end
      end
    end

    # convenience alias for the OutputModel → serializer registry
    Serializers = SerializerRegistry

    class << self
      # the OutputModel → serializer registry (#28)
      def serializer_registry
        SerializerRegistry
      end

      def serializers
        SerializerRegistry.all
      end

      # look up one serializer binding by OutputModel and format/artifact kind
      # (or by serializer name / format alias / artifact kind)
      def serializer_for(output_model, format = nil, **options)
        format ||= options[:format] || options[:kind] || options[:artifact_kind]
        SerializerRegistry.lookup(output_model, format)
      end

      # all serializer bindings registered for an OutputModel
      def serializers_for(output_model, format = nil)
        SerializerRegistry.for_output_model(output_model, format)
      end

      def register_serializer(registration = nil, **attributes, &block)
        SerializerRegistry.register(registration, **attributes, &block)
      end

      # build the serializer for an OutputModel/format (or a model instance
      # and its inferred OutputModel) and options
      def build_serializer(output_model, format = nil, model: nil, **options)
        SerializerRegistry.build(output_model, format, model: model,
                                 **options)
      end

      # build and run the serializer for an OutputModel/format
      def emit(output_model, format = nil, model: nil, **options)
        SerializerRegistry.emit(output_model, format, model: model,
                                **options)
      end
    end
  end
end
