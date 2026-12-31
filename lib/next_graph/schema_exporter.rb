# frozen_string_literal: true

require "etc"
require "fileutils"
require "pathname"

module NextGraph
  # Exports EXPRESS schemas to a directory, with optional ZIP packaging
  # (metanorma/mxg#109, Suma SchemaExporter parity).
  #
  # Pure sink: accepts already-constructed ExpressSchema instances (the
  # CLI/caller decides their output_path from the export profile) and
  # writes their plain or annotated EXPRESS content to disk. The exporter
  # reuses the content-addressed SchemaCache when one is configured
  # (through options[:cache_dir] or SUMA_SCHEMA_CACHE_DIR), so an
  # unchanged schema source skips the parse.
  class SchemaExporter
    attr_reader :schemas, :output_path, :options

    def initialize(schemas:, output_path:, options: {})
      @schemas = Array(schemas)
      @output_path = Pathname.new(output_path.to_s).expand_path
      @options = default_options.merge(options)
      @cache = SchemaCache.build(@options)
    end

    def export
      export_to_directory(schemas)
      create_zip_archive if options[:create_zip]
      self
    end

    private

    def default_options
      {
        annotations: false,
        create_zip: false,
        structure: :preserve,
        # Cold-parse parallelism by default: the parse releases the GVL.
        # Pass jobs: to pin it.
        jobs: Etc.nprocessors,
      }
    end

    def export_to_directory(list)
      WorkerPool.new(size: options[:jobs]).map(list) do |schema|
        export_single_schema(schema)
      end
    rescue SystemStackError
      # One pathological schema (a very deep AST) can overflow the worker
      # threads' ~1 MB stack. The main thread has the full OS stack and
      # every completed export is cached, so the retry only pays for the
      # schemas that did not finish.
      list.each { |schema| export_single_schema(schema) }
    end

    # Reuse cached plain/annotated output when the schema source is
    # unchanged, otherwise generate it via ExpressSchema#save_exp and
    # cache the result. The Expressir parse (the cost) happens only on a
    # cache miss.
    def export_single_schema(schema)
      export_content(schema)
    ensure
      schema.release_parsed
    end

    def export_content(schema)
      source = File.read(schema.path.to_s, encoding: "UTF-8")
      cached = @cache.fetch(source, annotations: annotations?)
      if cached
        write_cached(schema, cached)
      else
        generate_and_cache(schema, source)
      end
    end

    def generate_and_cache(schema, source)
      schema.save_exp(with_annotations: annotations?)
      content = File.read(schema.filename_plain, encoding: "UTF-8")
      @cache.store(source, annotations: annotations?, content: content)
    end

    def write_cached(schema, content)
      path = schema.filename_plain
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
      path
    end

    def annotations?
      options[:annotations] == true
    end

    def create_zip_archive
      require "zip"

      zip_path = "#{output_path}.zip"
      FileUtils.mkdir_p(File.dirname(zip_path))
      File.delete(zip_path) if File.exist?(zip_path)
      Zip::File.open(zip_path, create: true) do |zipfile|
        Dir.glob(File.join(output_path.to_s, "**", "*")).sort.each do |file|
          next if File.directory?(file)

          relative = file.delete_prefix("#{output_path}#{File::SEPARATOR}")
          zipfile.add(relative, file)
        end
      end
      zip_path
    end
  end
end
