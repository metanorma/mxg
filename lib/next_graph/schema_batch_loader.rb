# frozen_string_literal: true

module NextGraph
  # Warms the on-disk parse cache (SchemaCache) through Expressir's native
  # batch lane instead of a per-schema from_file loop: the batch parser is
  # several times faster on the same schemas, and the warm entries let
  # consumers keep their per-schema lazy fetch-from-cache path.
  #
  # Each cache miss is parsed in chunks, its ExpFile stored through
  # SchemaCache#store_parsed keyed by the schema's source bytes, and
  # nothing else is materialized on the schema. Without a persistent cache
  # there is nowhere to park the batch results, so #warm is a no-op.
  class SchemaBatchLoader
    CHUNK = 32

    attr_reader :schemas, :cache

    # @param schemas [Array<#id, #path>] manifest entries or parsed schemas
    # @param cache [SchemaCache, NullSchemaCache]
    def initialize(schemas, cache)
      @schemas = Array(schemas)
      @cache = cache
    end

    # Parse every uncached schema in chunks and store its parsed ExpFile;
    # returns the number of schemas warmed (0 when the cache is disabled or
    # every schema is already cached).
    def warm
      return 0 unless @cache.persistent?

      misses = @schemas.reject { |schema| @cache.parsed_cached?(source_of(schema)) }
      misses.each_slice(CHUNK) { |chunk| warm_chunk(chunk) }
      misses.size
    end

    private

    def warm_chunk(chunk)
      require "expressir"

      repository = Expressir::Express::Parser.from_files(
        chunk.map { |schema| schema.path.to_s },
      )
      repository.files.zip(chunk) do |exp_file, schema|
        next if exp_file.nil?

        @cache.store_parsed(source_of(schema), exp_file)
      end
    end

    def source_of(schema)
      File.read(schema.path.to_s, encoding: "UTF-8")
    end
  end
end
