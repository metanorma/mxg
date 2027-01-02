# frozen_string_literal: true

require "pathname"
require "psych"
require "date"
require "fileutils"
require "lutaml/model"

module NextGraph
  # Generates an EXPRESS schema manifest (`schemas.yaml`) from a Metanorma
  # site manifest (metanorma/mxg#109, Suma SchemaManifestGenerator parity):
  # walk the site manifest's collection files to every collection manifest,
  # read the sibling `schemas.yaml` of each, merge the schemas with paths
  # rebased onto the output manifest's directory, apply the path exclusion
  # filter (e.g. `*_lf.exp`) and write the sorted schema manifest.
  class SchemaManifestGenerator
    YAML_FILE_EXTENSIONS = %w[.yaml .yml].freeze

    # The generated manifest document (a schema id → {path} map), serialized
    # through lutaml-model's own YAML mapping rather than hand-written code.
    class Document < Lutaml::Model::Serializable
      attribute :schemas, :hash

      key_value do
        map "schemas", to: :schemas
      end
    end

    attr_reader :metanorma_manifest_file, :schema_manifest_file, :exclude_paths

    def initialize(metanorma_manifest_file, schema_manifest_file,
                   exclude_paths: nil)
      @metanorma_manifest_file = File.expand_path(metanorma_manifest_file)
      @schema_manifest_file = File.expand_path(schema_manifest_file)
      @exclude_paths = exclude_paths
    end

    # Generate the schema manifest; returns the written path.
    def generate
      validate_inputs
      metanorma_data = load_yaml(@metanorma_manifest_file)
      collection_files = metanorma_data.dig("metanorma", "source", "files")
      manifest_files = load_manifest_files(Array(collection_files))
      all_schemas = load_project_schemas(manifest_files)
      all_schemas.delete_if { |_id, value| excluded?(value) } if @exclude_paths
      write_output(all_schemas.sort.to_h)
    end

    # Merge several schema manifests into one all-schemas manifest at
    # +output_path+, every path rebased onto the output file's directory
    # (the `build --schemas-all-path` / `-s` output).
    def self.write_merged(output_path, manifest_files)
      require "expressir"

      output = File.expand_path(output_path)
      output_dir = Pathname.new(File.dirname(output))
      schemas = {}
      Array(manifest_files).each do |file|
        manifest = Expressir::SchemaManifest.from_file(File.expand_path(file))
        manifest.schemas.each do |entry|
          path = Pathname.new(File.expand_path(entry.path.to_s))
          schemas[entry.id] = {
            "path" => path.relative_path_from(output_dir).to_s,
          }
        end
      end
      FileUtils.mkdir_p(File.dirname(output))
      File.write(output, Document.new(schemas: schemas.sort.to_h).to_yaml)
      output
    end

    private

    def validate_inputs
      unless File.exist?(@metanorma_manifest_file)
        raise Errno::ENOENT,
              "Specified file `#{@metanorma_manifest_file}` not found."
      end
      unless File.file?(@metanorma_manifest_file)
        raise ArgumentError,
              "Specified path `#{@metanorma_manifest_file}` is not a file."
      end

      [@metanorma_manifest_file, @schema_manifest_file].each do |file|
        next if YAML_FILE_EXTENSIONS.include?(File.extname(file).downcase)

        raise ArgumentError, "Specified file `#{file}` is not a YAML file."
      end
    end

    def load_yaml(file_path)
      data = Psych.safe_load(
        File.read(file_path, encoding: "UTF-8"),
        permitted_classes: [Date, Time], aliases: true,
      )
      data.is_a?(Hash) ? data : {}
    end

    # Resolve a manifest-referenced path: absolute paths stay, relative
    # paths resolve against the declaring file's directory when the file is
    # there, else against the working directory (Suma's convention).
    def resolve_reference(entry, base_dir)
      entry = entry.to_s
      return entry if entry.start_with?(File::SEPARATOR) && File.exist?(entry)

      beside = File.expand_path(entry, base_dir)
      return beside if File.exist?(beside)

      File.expand_path(entry)
    end

    # Collection manifest files referenced by the site manifest. Both
    # manifest shapes are handled: `docref` entries and the nested
    # `documents` entries; only `file` references count (`fileref` entries
    # are attachments, not collection manifests).
    def load_manifest_files(collection_files)
      base = File.dirname(@metanorma_manifest_file)
      collection_files.flat_map do |collection|
        collection_path = resolve_reference(collection, base)
        collection_data = load_yaml(collection_path)
        manifest = collection_data["manifest"] || {}
        entries = Array(manifest["docref"]) + Array(manifest["documents"])
        entries.filter_map do |entry|
          next nil unless entry["file"]

          resolve_reference(entry["file"], File.dirname(collection_path))
        end
      end
    end

    def load_project_schemas(manifest_files)
      all_schemas = {}
      manifest_files.each do |file|
        schemas_file_path = File.expand_path(
          file.sub("collection.yml", "schemas.yaml"),
        )
        next unless File.exist?(schemas_file_path)

        schemas_data = load_yaml(schemas_file_path)
        next unless schemas_data["schemas"].is_a?(Hash)

        all_schemas.merge!(fix_paths(schemas_data["schemas"], schemas_file_path))
      end
      all_schemas
    end

    # Rebase each schema path onto the output manifest's directory.
    def fix_paths(schemas, schemas_file_path)
      output_dir = Pathname.new(File.dirname(@schema_manifest_file))
      schemas.each_with_object({}) do |(key, value), map|
        next unless value.is_a?(Hash) && value["path"]

        path_in_schema = File.expand_path(value["path"],
                                          File.dirname(schemas_file_path))
        fixed = Pathname.new(path_in_schema).relative_path_from(output_dir).to_s
        map[key] = value.merge("path" => fixed)
      end
    end

    def excluded?(value)
      return false unless value.is_a?(Hash) && value["path"]

      pattern = @exclude_paths.gsub("*", "(.*){1,999}")
      value["path"].match?(Regexp.new(pattern))
    end

    def write_output(schemas)
      FileUtils.mkdir_p(File.dirname(@schema_manifest_file))
      File.write(@schema_manifest_file,
                 Document.new(schemas: schemas).to_yaml)
      @schema_manifest_file
    end
  end
end
