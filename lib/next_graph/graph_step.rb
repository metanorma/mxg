# frozen_string_literal: true

module NextGraph
  # One step of a build in the build report: the target it produced, how
  # (source / built / cached / failed), its cache key, timing and memory.
  class GraphStep
    attr_reader :target, :kind, :source, :processor, :method, :status,
                :duration_ms, :cache_key, :memory_kb, :error

    def initialize(target:, kind:, source: false, status:, processor: nil,
                   method: nil, duration_ms: nil, cache_key: nil,
                   memory_kb: nil, error: nil)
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

    def report
      {
        "target" => @target,
        "kind" => @kind,
        "source" => source?,
        "processor" => @processor,
        "method" => @method,
        "status" => @status,
        "duration_ms" => @duration_ms,
        "cache_key" => @cache_key,
        "memory_kb" => @memory_kb,
        "error" => @error,
      }
    end
  end
end
