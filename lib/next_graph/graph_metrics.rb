# frozen_string_literal: true

module NextGraph
  # Runtime measurements for the build report: monotonic timings, process
  # memory and heap size. Measurement failures return nil rather than
  # failing the build.
  module GraphMetrics
    module_function

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def ms_since(start)
      ((now - start) * 1000).round(2)
    end

    # resident set size in KiB (best effort; nil when unavailable). The
    # probe is cached until refresh_rss! is called: sampling once per build
    # step spawns a process per step on macOS (ps), which dominates the
    # build time on large corpora.
    def rss_kb
      unless defined?(@rss_loaded) && @rss_loaded
        @rss_kb = linux_rss_kb || darwin_rss_kb
        @rss_loaded = true
      end
      @rss_kb
    rescue StandardError
      nil
    end

    # invalidate the cached RSS sample so the next rss_kb call probes again
    def refresh_rss!
      @rss_loaded = false
      @rss_kb = nil
    end

    # probe fresh and return the sample (used for the build report total)
    def sample_rss!
      refresh_rss!
      rss_kb
    end

    def heap_live_slots
      GC.stat(:heap_live_slots)
    rescue StandardError
      nil
    end

    def malloc_increase_bytes
      GC.stat(:malloc_increase_bytes)
    rescue StandardError
      nil
    end

    def linux_rss_kb
      status = "/proc/self/status"
      return nil unless File.readable?(status)

      line = File.foreach(status).find { |item| item.start_with?("VmRSS:") }
      line ? line.split[1].to_i : nil
    end

    def darwin_rss_kb
      return nil unless RUBY_PLATFORM.include?("darwin")

      output = IO.popen(["ps", "-o", "rss=", "-p", Process.pid.to_s], &:read)
      value = output.to_s.strip.to_i
      value.positive? ? value : nil
    rescue StandardError
      nil
    end
  end
end
