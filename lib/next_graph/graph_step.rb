# frozen_string_literal: true

module NextGraph
  # One step of a build in the build report: the target it produced, how
  # (source / built / cached / failed), the cache decision behind a built
  # step (hit / miss / uncacheable / disabled / source), its cache key,
  # timing and memory.
  class GraphStep
    CACHE_STATUSES = %w[hit miss uncacheable disabled source failed].freeze

    attr_reader :target, :kind, :source, :processor, :method, :status,
                :duration_ms, :cache_key, :memory_kb, :error, :cache_status

    def initialize(target:, kind:, source: false, status:, processor: nil,
                   method: nil, duration_ms: nil, cache_key: nil,
                   memory_kb: nil, error: nil, cache_status: nil)
      @target = target
      @kind = kind
      @source = source
      @processor = processor
      @method = method
      @status = status
      @duration_ms = duration_ms
      @cache_key = cache_key
      @memory_kb = memory_kb
      @error = error
      @cache_status = cache_status || default_cache_status
    end

    def source?
      @source == true
    end

    def cached?
      @status == "cached"
    end

    def failed?
      @status == "failed"
    end

    def uncacheable?
      @cache_status == "uncacheable"
    end

    def cache_hit?
      @cache_status == "hit"
    end

    def cache_miss?
      @cache_status == "miss"
    end

    def report
      {
        "target" => @target,
        "kind" => @kind,
        "source" => source?,
        "processor" => @processor,
        "method" => @method,
        "status" => @status,
        "cache_status" => @cache_status,
        "duration_ms" => @duration_ms,
        "cache_key" => @cache_key,
        "memory_kb" => @memory_kb,
        "error" => @error,
      }
    end

    private

    def default_cache_status
      return "source" if source?
      return "hit" if cached?
      return "failed" if failed?

      nil
    end
  end
end
