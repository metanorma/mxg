# frozen_string_literal: true

require "digest"
require "fileutils"

module NextGraph
  # Content-addressed, on-disk cache of artifacts derived from EXPRESS
  # source text (metanorma/mxg#107, Suma SchemaCache parity).
  #
  # Two artifact kinds share one store:
  #
  # - generated `.exp` output (plain or annotated), keyed by the source
  #   bytes, the Expressir version, the engine version and the annotation
  #   mode;
  # - parsed Expressir ExpFile models, keyed by the source bytes, the
  #   Expressir version, the engine version and the Marshal format version
  #   (so a persisted-model contract change or a Ruby upgrade misses).
  #
  # Those inputs fully determine the artifact, so a hit is equivalent to a
  # fresh build and the store can be shared across builds and worktrees.
  # The store is enabled by `SUMA_SCHEMA_CACHE_DIR` (or an explicit
  # `cache_dir:`); unset means the null cache, which misses everywhere and
  # stores nothing, so callers need no conditional guards.
  #
  # Parsed entries are Marshal payloads: only point the cache at a
  # directory this process controls.
  class SchemaCache
    # Bump when the persisted parsed-model contract changes.
    PARSED_FORMAT_VERSION = 1
    ENV_VAR = "SUMA_SCHEMA_CACHE_DIR"

    attr_reader :dir, :hits, :misses

    # Build the configured cache, or the null cache when caching is
    # disabled: a `cache_dir:` option wins over the environment variable.
    def self.build(options = {})
      directory = options[:cache_dir] || options[:dir] ||
                  ENV.fetch(ENV_VAR, nil)
      return NullSchemaCache.new if directory.nil? || directory.to_s.empty?

      new(directory)
    end

    def initialize(dir)
      @dir = dir.to_s
      @hits = 0
      @misses = 0
      @lock = Mutex.new
    end

    def persistent?
      true
    end

    # The cached plain/annotated `.exp` output for +source+ (the source
    # text), or nil on a miss.
    def fetch(source, annotations:)
      path = entry_path(source, annotations: annotations)
      if File.file?(path)
        count_hit
        return File.read(path, encoding: "UTF-8")
      end

      count_miss
      nil
    end

    # Cache +content+ as the generated output for +source+; returns the
    # entry path.
    def store(source, annotations:, content:)
      path = entry_path(source, annotations: annotations)
      write_atomic(path, content)
      path
    end

    # The cached parsed ExpFile for +source+, or nil on a miss. Hit/miss
    # counts support the "second build parses nothing" gate.
    def fetch_parsed(source)
      path = parsed_entry_path(source)
      unless File.file?(path)
        count_miss
        return nil
      end

      count_hit
      # Local build cache only; never point SchemaCache at an untrusted path.
      Marshal.load(File.binread(path)) # rubocop:disable Security/MarshalLoad
    end

    # Cache a parsed Expressir ExpFile for +source+.
    def store_parsed(source, repository)
      path = parsed_entry_path(source)
      write_atomic(path, Marshal.dump(repository))
      path
    end

    # Presence probe without materializing the model.
    def parsed_cached?(source)
      File.file?(parsed_entry_path(source))
    end

    # Where the generated output for +source+ is stored.
    def entry_path(source, annotations:)
      File.join(@dir, exp_key(source, annotations: annotations))
    end

    # Where the parsed model for +source+ is stored.
    def parsed_entry_path(source)
      File.join(@dir, parsed_key(source))
    end

    # The content-addressed key of the generated output: the source bytes,
    # the Expressir version, the engine version and the annotation mode.
    def exp_key(source, annotations:)
      "#{source_digest(source)}-#{expressir_version}-" \
        "#{engine_version}-#{mode(annotations)}.exp"
    end

    # The content-addressed key of the parsed model: the source bytes, the
    # Expressir version, the engine version and the Marshal wire version.
    def parsed_key(source)
      "#{source_digest(source)}-#{expressir_version}-" \
        "#{engine_version}-p#{PARSED_FORMAT_VERSION}-" \
        "#{marshal_version}.parsed"
    end

    private

    def count_hit
      @lock.synchronize { @hits += 1 }
    end

    def count_miss
      @lock.synchronize { @misses += 1 }
    end

    def source_digest(source)
      Digest::SHA256.hexdigest(source)
    end

    def mode(annotations)
      annotations ? "annotated" : "plain"
    end

    def expressir_version
      require "expressir" unless defined?(Expressir::VERSION)
      Expressir::VERSION
    end

    def engine_version
      "#{VERSION}-e#{PARSED_FORMAT_VERSION}"
    end

    def marshal_version
      "#{Marshal::MAJOR_VERSION}.#{Marshal::MINOR_VERSION}"
    end

    # Write through a sibling temp file and rename, so a concurrent reader
    # never observes a half-written entry.
    def write_atomic(path, content)
      FileUtils.mkdir_p(@dir)
      temp = "#{path}.#{Process.pid}.#{Thread.current.object_id}.tmp"
      File.binwrite(temp, content)
      File.rename(temp, path)
      path
    ensure
      File.delete(temp) if temp && File.exist?(temp)
    end
  end

  # Null-object cache used when caching is disabled (SUMA_SCHEMA_CACHE_DIR
  # unset): every fetch misses and nothing is stored.
  class NullSchemaCache
    def dir
      nil
    end

    def hits
      0
    end

    def misses
      0
    end

    def persistent?
      false
    end

    def fetch(*, **)
      nil
    end

    def store(*, **)
      nil
    end

    def fetch_parsed(*)
      nil
    end

    def store_parsed(*, **)
      nil
    end

    def parsed_cached?(*)
      false
    end
  end

  SchemaCache::Null = NullSchemaCache
end
