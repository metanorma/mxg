# frozen_string_literal: true

require "digest"

module NextGraph
  class OutputModels
    # Serializes an EXPRESS schema payload OutputModel (an Expressir
    # repository, schema manifest, schema list or single schema) into plain
    # schema-set files. The schema text comes from the Expressir model's own
    # formatter; the serializer never reads the graph.
    class SchemaPayloadSerializer
      MEDIA_TYPE = "application/vnd.metanorma.express"

      attr_reader :model, :asset_files, :source_root

      def initialize(model, asset_files: {}, source_root: nil, **_options)
        @model = model
        @asset_files = asset_files || {}
        @source_root = source_root
      end

      def emit
        files = schemas.map { |schema| emitted_file(schema) }
        EmitResult.new(files: files)
      end

      private

      def schemas
        return [] if @model.nil?
        return @model if @model.is_a?(Array)

        require "expressir"
        if @model.is_a?(::Expressir::Model::Repository)
          @model.schemas
        elsif @model.is_a?(::Expressir::SchemaManifest)
          manifest_paths(@model)
        else
          [@model]
        end
      end

      def manifest_paths(manifest)
        paths = manifest.schemas.map { |entry| entry.path.to_s }.reject(&:empty?)
        return [] if paths.empty?

        ::Expressir::Express::Parser.from_files(paths).schemas
      end

      def emitted_file(schema)
        content = "#{schema.format(no_remarks: true, keep_untagged_remarks: true)}\n"
        EmittedFile.new(
          path: schema_path(schema),
          media_type: MEDIA_TYPE,
          content: content,
        )
      end

      def schema_path(schema)
        file = schema.file.to_s
        if file.empty?
          "#{schema.id}/#{schema.id}.exp"
        else
          relative_schema_path(schema, file)
        end
      end

      def relative_schema_path(schema, file)
        return File.basename(file) if @source_root.nil? || @source_root.to_s.empty?

        absolute = File.expand_path(file)
        root = File.expand_path(@source_root.to_s)
        return absolute.delete_prefix("#{root}#{File::SEPARATOR}") if absolute.start_with?("#{root}#{File::SEPARATOR}")

        "#{schema.id}/#{schema.id}.exp"
      end
    end

    # Serializes a projection OutputModel into the portable, deterministic
    # payload set (output-model.json, routes.jsonl and the site pages) using
    # the runtime-neutral ProjectionContract serializer. Pure OutputModel →
    # bytes: the graph is never consulted.
    class ProjectionPayloadSerializer
      MEDIA_TYPES = {
        ".json" => "application/json",
        ".jsonl" => "application/x-ndjson",
        ".html" => "text/html",
      }.freeze

      attr_reader :model, :asset_files

      def initialize(model, asset_files: {}, **_options)
        @model = model
        @asset_files = asset_files || {}
      end

      def emit
        serializer = ProjectionContract::Serializer.new(output_model_report)
        files = serializer.files.map do |file|
          EmittedFile.new(
            path: file.path,
            media_type: media_type(file.path),
            content: file.content,
            checksum: file.sha256,
          )
        end
        EmitResult.new(files: files, manifest: serializer.manifest)
      end

      private

      def output_model_report
        case @model
        when Projection::OutputModel then @model.report
        when Hash then @model
        else
          raise ArgumentError,
                "projection payload serializer expects a Projection::OutputModel or its report, got #{@model.class}"
        end
      end

      def media_type(path)
        extension = File.extname(path.to_s)
        MEDIA_TYPES.fetch(extension, "application/octet-stream")
      end
    end

    # Serializes a diagnostics OutputModel (a GraphDiagnosticReport or a
    # diagnostic list) to the selected diagnostic channel (json, text,
    # sarif or html). The report model owns every channel's rendering.
    class DiagnosticsSerializer
      FORMATS = %w[json text sarif html].freeze
      MEDIA_TYPES = {
        "json" => "application/json",
        "text" => "text/plain",
        "sarif" => "application/sarif+json",
        "html" => "text/html",
      }.freeze

      attr_reader :model, :asset_files, :format

      def initialize(model, asset_files: {}, format: "json", **_options)
        @model = model
        @asset_files = asset_files || {}
        @format = format.to_s.empty? ? "json" : format.to_s
      end

      def emit
        unless FORMATS.include?(@format)
          raise ArgumentError,
                "unsupported diagnostics format #{@format.inspect} " \
                "(supported: #{FORMATS.join(', ')})"
        end

        content = rendered_report
        file = EmittedFile.new(
          path: "diagnostics.#{@format}",
          media_type: MEDIA_TYPES[@format],
          content: content,
        )
        EmitResult.new(files: [file])
      end

      private

      def report
        if @model.is_a?(GraphDiagnosticReport)
          @model
        elsif @model.is_a?(Array)
          GraphDiagnosticReport.new(diagnostics: @model)
        else
          GraphDiagnosticReport.new(diagnostics: Array(@model))
        end
      end

      def rendered_report
        case @format
        when "text" then report.render_text
        when "sarif" then report.render_sarif
        when "html" then report.render_html
        else report.render_json
        end
      end
    end

    # Serializes a Glossarist concept vocabulary OutputModel (a ConceptSet,
    # a concept list or one managed concept) to one YAML file per concept.
    # The YAML bytes come from each concept's own lutaml-model mappings.
    class VocabularySerializer
      MEDIA_TYPE = "application/yaml"

      attr_reader :model, :asset_files

      def initialize(model, asset_files: {}, **_options)
        @model = model
        @asset_files = asset_files || {}
      end

      def emit
        files = concepts.each_with_index.map do |concept, index|
          EmittedFile.new(
            path: concept_path(concept, index),
            media_type: MEDIA_TYPE,
            content: serialized_concept(concept),
          )
        end
        EmitResult.new(files: files)
      end

      private

      def concepts
        return [] if @model.nil?
        return @model if @model.is_a?(Array)

        require "glossarist"
        return @model.concepts.to_a if @model.is_a?(::Glossarist::ConceptSet)

        [@model]
      end

      def serialized_concept(concept)
        unless concept.is_a?(Lutaml::Model::Serializable)
          raise ArgumentError,
                "vocabulary serializer expects Glossarist/Lutaml concepts, " \
                "got #{concept.class}"
        end

        text = concept.to_yaml
        text.end_with?("\n") ? text : "#{text}\n"
      end

      def concept_path(concept, index)
        id = concept.uuid.to_s
        id = "concept-#{index + 1}" if id.empty?
        "concepts/#{id}.yaml"
      end
    end

    # Serializes a collection graph OutputModel (the typed
    # Metanorma::Document::Collection::Graph) to canonical JSON. The bytes
    # come from the model's own lutaml-model JSON serialization (or the
    # canonical graph serializer for a plain graph object).
    class CollectionGraphSerializer
      MEDIA_TYPE = "application/json"

      attr_reader :model, :asset_files

      def initialize(model, asset_files: {}, **_options)
        @model = model
        @asset_files = asset_files || {}
      end

      def emit
        content = serialized_graph
        file = EmittedFile.new(
          path: "collection-graph.json",
          media_type: MEDIA_TYPE,
          content: content.end_with?("\n") ? content : "#{content}\n",
        )
        EmitResult.new(files: [file])
      end

      private

      def serialized_graph
        return "{}" if @model.nil?
        return @model.to_json if @model.is_a?(Lutaml::Model::Serializable)

        GraphCanonical.json(@model)
      end
    end
  end
end
