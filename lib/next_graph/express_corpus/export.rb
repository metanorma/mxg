# frozen_string_literal: true

require "fileutils"

module NextGraph
  module ExpressCorpus
    # A projection problem that made a generated document invalid.
    class InvalidProjectionError < Error; end

    # Writes the OWL/Turtle and JSON Schema 2020-12 projections of a corpus
    # into an output directory: one file per schema under its category
    # directory, or (with `--corpus`) the combined corpus document/ontology
    # (plus, for OWL, the per-schema ontologies the corpus ontology imports).
    class Export
      # One projection file written to disk.
      WrittenFile = Struct.new(:relative_path, :path, :content, :kind,
                               keyword_init: true)

      attr_reader :output_dir

      # @param corpus [Corpus]
      # @param output_dir [String] output root
      # @param profile [String, Symbol, SchemaProfile] schema profile
      def initialize(corpus:, output_dir:, profile: "iso10303")
        @corpus = corpus
        @output_dir = File.expand_path(output_dir.to_s)
        @profile = SchemaProfile.fetch(profile)
      end

      # Write the OWL/Turtle projection.
      #
      # @param urn [String] corpus URN base
      # @param corpus [Boolean] also emit corpus.ttl
      # @return [Array<WrittenFile>]
      def write_owl(urn:, corpus: false)
        raise InvalidProjectionError, "--format owl requires --urn BASE_URN" if
          urn.to_s.empty?

        projection = OwlProjection.new(@corpus, urn: urn)
        files = schema_entries.map do |schema_id, entry|
          write_owl_schema(projection, schema_id, entry)
        end
        files << write_owl_corpus(projection) if corpus
        files
      end

      # Write the JSON Schema 2020-12 projection.
      #
      # @param urn [String, nil] corpus URN base (defaults to urn:suma)
      # @param corpus [Boolean] emit the combined corpus document instead
      # @return [Array<WrittenFile>]
      def write_jsonschema(urn: nil, corpus: false)
        projection = JsonSchemaProjection.new(@corpus, urn: urn)
        if corpus
          [write_json_schema_corpus(projection)]
        else
          schema_entries.map do |schema_id, entry|
            write_json_schema(projection, schema_id, entry)
          end
        end
      end

      private

      def schema_entries
        @corpus.entries.map do |entry|
          [entry.schema.id, entry]
        end
      end

      def directory_for(schema_id, entry)
        path = entry.source_path.to_s
        if path.empty?
          schema = @corpus.entries.find { |e| e.schema.id == schema_id }&.schema
          file = schema&.file
          path = file.to_s if file
        end
        @profile.directory_for(id: schema_id, path: path)
      end

      def target_path(schema_id, entry, extension)
        File.join(@output_dir, directory_for(schema_id, entry),
                  "#{schema_id}.#{extension}")
      end

      def write_file(target, content, kind)
        FileUtils.mkdir_p(File.dirname(target))
        File.write(target, content)
        WrittenFile.new(
          relative_path: target.delete_prefix("#{@output_dir}#{File::SEPARATOR}"),
          path: target, content: content, kind: kind
        )
      end

      def write_owl_schema(projection, schema_id, entry)
        target = target_path(schema_id, entry, "ttl")
        problems = projection.validate(schema_id: schema_id)
        raise_invalid("OWL projection", target, problems) unless problems.empty?

        write_file(target, projection.to_turtle(schema_id: schema_id),
                   "file:turtle")
      end

      def write_owl_corpus(projection)
        target = File.join(@output_dir, "corpus.ttl")
        problems = projection.validate
        raise_invalid("OWL projection", target, problems) unless problems.empty?

        write_file(target, projection.to_turtle, "file:turtle")
      end

      def write_json_schema(projection, schema_id, entry)
        target = target_path(schema_id, entry, "jsonschema.json")
        document = projection.document(schema_id)
        problems = projection.validate_document(document, schema_id: schema_id)
        raise_invalid("JSON Schema projection", target, problems) unless
          problems.empty?

        write_file(target, CanonicalJson.dump(document), "file:json")
      end

      def write_json_schema_corpus(projection)
        target = File.join(@output_dir, "corpus.jsonschema.json")
        document = projection.corpus_document
        problems = projection.validate_document(document)
        raise_invalid("JSON Schema projection", target, problems) unless
          problems.empty?

        write_file(target, CanonicalJson.dump(document), "file:json")
      end

      def raise_invalid(label, target, problems)
        raise InvalidProjectionError,
              "#{label} of #{target} is invalid: #{problems.join('; ')}"
      end
    end
  end
end
