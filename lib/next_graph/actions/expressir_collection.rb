# frozen_string_literal: true

module NextGraph
  # expressir.collection — parse an EXPRESS schema manifest into the
  # Expressir repository (the collection of schemas the manifest declares).
  #
  # With a content-addressed schema cache (the `cache_dir` arg or
  # SUMA_SCHEMA_CACHE_DIR) the per-schema parsed ExpFiles come from the
  # cache: the first build batch-warps the misses through Expressir's batch
  # parser, and a warm build parses nothing.
  class ExpressirCollection < GraphProcessAction
    method_name "collection"
    ractor_parallel true

    # Resolve Expressir's lazy autoloads and native parser state in the
    # main Ractor before parallel collection workers spawn.
    def self.ractor_prepare!
      require "expressir"
      if defined?(::Expressir) && ::Expressir.respond_to?(:warm_for_ractors!)
        ::Expressir.warm_for_ractors!
      end
      true
    rescue StandardError, ::Ractor::Error
      false
    end

    def call
      require "expressir"

      manifest = inputs.fetch("manifest")
      path = manifest.path or raise GraphActionError, "expressir.collection: manifest has no file"
      schema_manifest = Expressir::SchemaManifest.from_file(path)
      entries = schema_manifest.schemas
      cache = schema_cache
      repository, warmed = repository_for(entries, cache)
      GraphModel.new(id: result_id, kind: result_kind,
                     content: repository, path: path,
                     attributes: cache_attributes(cache, warmed),
                     provenance: provenance)
    end

    private

    def schema_cache
      dir = process.args["cache_dir"]
      dir = File.expand_path(dir, workspace.sample) if dir
      SchemaCache.build(cache_dir: dir)
    end

    # Returns [repository, warmed_count]: the parsed repository and how many
    # schemas the batch warmer had to parse (0 on a warm cache).
    def repository_for(entries, cache)
      return [Expressir::Model::Repository.new, 0] if entries.empty?

      paths = entries.map { |entry| entry.path.to_s }
      unless cache.persistent?
        return [Expressir::Express::Parser.from_files(paths), 0]
      end

      warmed = SchemaBatchLoader.new(entries, cache).warm
      exp_files = entries.map { |entry| parsed_entry(entry, cache) }
      repository = Expressir::Model::Repository.new(files: exp_files)
      Expressir::Express::ResolveReferencesModelVisitor.new.visit(repository)
      [repository, warmed]
    end

    # One schema's parsed ExpFile: from the cache when warm, otherwise
    # parsed and cached (the source text keys the entry).
    def parsed_entry(entry, cache)
      path = entry.path.to_s
      source = File.read(path, encoding: "UTF-8")
      cached = cache.fetch_parsed(source)
      return cached unless cached.nil?

      exp_file = Expressir::Express::Parser.from_file(path)
      cache.store_parsed(source, exp_file)
      exp_file
    end

    def cache_attributes(cache, warmed)
      GraphRecord.new([
                        ["schema_cache_persistent", cache.persistent?],
                        ["schema_cache_warmed", warmed],
                        ["schema_cache_hits", cache.hits],
                        ["schema_cache_misses", cache.misses],
                      ])
    end
  end
end
