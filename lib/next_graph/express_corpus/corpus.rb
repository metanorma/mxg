# frozen_string_literal: true

require "pathname"

module NextGraph
  module ExpressCorpus
    # The parsed EXPRESS corpus: the schemas of a schema manifest (or of an
    # Expressir collection repository) paired with the source path they came
    # from. One instance parses the manifest once; the corpus graph, the
    # projections, the query surface and the URN resolver all share it.
    class Corpus
      # One schema of the corpus and the manifest source path it was
      # parsed from (used to classify it into an export category).
      Entry = Struct.new(:schema, :source_path, keyword_init: true)

      attr_reader :manifest_file, :entries

      # Parse the schema manifest at +manifest_file+ into its corpus.
      #
      # @param manifest_file [String] schema manifest path (schemas.yaml)
      # @return [Corpus]
      def self.from_manifest(manifest_file)
        require "expressir"

        path = File.expand_path(manifest_file.to_s)
        manifest = Expressir::SchemaManifest.from_file(path)
        entries = []
        manifest.schemas.each do |manifest_entry|
          source_path = manifest_entry.path.to_s
          repository = Expressir::Express::Parser.from_file(source_path)
          repository.schemas.each do |schema|
            entries << Entry.new(schema: schema, source_path: source_path)
          end
        end
        new(manifest_file: path, entries: entries)
      end

      # Build the corpus from already-parsed Expressir repositories (the
      # content of an `expressir.collection` model).
      #
      # @param repositories [Array<Expressir::Model::Repository>]
      # @param manifest_file [String, nil] optional manifest path
      # @return [Corpus]
      def self.from_repositories(repositories, manifest_file: nil)
        entries = Array(repositories).flat_map do |repository|
          Array(repository.schemas).map do |schema|
            Entry.new(schema: schema, source_path: schema_source_path(schema))
          end
        end
        new(manifest_file: manifest_file, entries: entries)
      end

      def self.schema_source_path(schema)
        file = schema.file
        file.nil? ? "" : file.to_s
      end
      private_class_method :schema_source_path

      def initialize(manifest_file:, entries:)
        @manifest_file = manifest_file
        @entries = entries
        @entries_by_key = entries.to_h do |entry|
          [entry.schema.id.to_s.downcase, entry]
        end
      end

      # Every parsed schema, in manifest order.
      #
      # @return [Array<Expressir::Model::Declarations::Schema>]
      def schemas
        @schemas ||= entries.map(&:schema)
      end

      # The corpus entry of +schema+.
      #
      # @param schema [Expressir::Model::Declarations::Schema]
      # @return [Entry, nil]
      def entry_for(schema)
        @entries_by_key[schema.id.to_s.downcase]
      end

      # The source path +schema+ was parsed from.
      def source_path_for(schema)
        entry_for(schema)&.source_path.to_s
      end

      # The source file path relative to the manifest's directory (the
      # path query payloads report); the raw source path when there is no
      # manifest.
      #
      # @param schema [Expressir::Model::Declarations::Schema]
      # @return [String, nil]
      def relative_source(schema)
        path = schema_path(schema)
        return nil if path.nil? || path.empty?
        return path unless @manifest_file

        Pathname.new(path)
          .relative_path_from(Pathname.new(File.dirname(@manifest_file)))
          .to_s
      rescue ArgumentError
        path
      end

      private

      def schema_path(schema)
        file = schema.file
        file.nil? ? source_path_for(schema) : file.to_s
      end
    end
  end
end
