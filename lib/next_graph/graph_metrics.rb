# frozen_string_literal: true

module NextGraph
  # Runtime measurements for the build report: monotonic timings, process
  # memory and heap size. Measurement failures return nil rather than
  # failing the build.
  module GraphMetrics
    RUSAGE_BUFFER_SIZE = 96
    RUSAGE_RESIDENT_OFFSET = 64
    GETRUSAGE_BUFFER_SIZE = 144
    GETRUSAGE_MAXRSS_OFFSET = 32

    module_function

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def ms_since(start)
      ((now - start) * 1000).round(2)
    end

    # Resident set size in KiB, probed fresh on every call (best effort;
    # nil when unavailable). Linux reads /proc/self/status; macOS asks
    # libproc's proc_pid_rusage through Fiddle, falling back to ps(1).
    # The probe is cheap enough to sample once per build step, so no
    # process-wide cache is kept.
    def rss_kb
      linux_rss_kb || darwin_rss_kb || ps_rss_kb
    rescue StandardError
      nil
    end

    # Kept for callers that explicitly refresh: samples are not cached.
    def refresh_rss!
      nil
    end

    # Probe fresh and return the sample (used for the build report total).
    def sample_rss!
      rss_kb
    end

    # Peak resident set size in KiB (the OS high-water mark), best effort;
    # nil when unavailable. Used to report the peak reached during a step.
    def peak_rss_kb
      linux_peak_rss_kb || darwin_peak_rss_kb
    rescue StandardError
      nil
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

    def linux_status_kb(field)
      status = "/proc/self/status"
      return nil unless File.readable?(status)

      line = File.foreach(status).find { |item| item.start_with?(field) }
      line ? line.split[1].to_i : nil
    rescue StandardError
      nil
    end

    def linux_rss_kb
      linux_status_kb("VmRSS:")
    end

    def linux_peak_rss_kb
      linux_status_kb("VmHWM:")
    end

    def darwin_rss_kb
      return nil unless RUBY_PLATFORM.include?("darwin")

      native = darwin_native_rss_kb
      return native if native

      ps_rss_kb
    end

    def darwin_peak_rss_kb
      return nil unless RUBY_PLATFORM.include?("darwin")

      darwin_native_peak_rss_kb
    end

    def ps_rss_kb
      output = IO.popen(["ps", "-o", "rss=", "-p", Process.pid.to_s], &:read)
      value = output.to_s.strip.to_i
      value.positive? ? value : nil
    rescue StandardError
      nil
    end

    def darwin_native_rss_kb
      functions = darwin_functions
      return nil if functions.nil? || functions[:rusage].nil?

      buffer = Fiddle::Pointer.malloc(RUSAGE_BUFFER_SIZE, Fiddle::RUBY_FREE)
      return nil unless functions[:rusage].call(Process.pid, 0, buffer).zero?

      bytes = buffer[RUSAGE_RESIDENT_OFFSET, 8].unpack1("Q<")
      kb = bytes.to_i / 1024
      kb.positive? ? kb : nil
    rescue StandardError, LoadError
      nil
    end

    def darwin_native_peak_rss_kb
      functions = darwin_functions
      return nil if functions.nil? || functions[:getrusage].nil?

      buffer = Fiddle::Pointer.malloc(GETRUSAGE_BUFFER_SIZE,
                                      Fiddle::RUBY_FREE)
      return nil unless functions[:getrusage].call(0, buffer).zero?

      bytes = buffer[GETRUSAGE_MAXRSS_OFFSET, 8].unpack1("q")
      kb = bytes.to_i / 1024
      kb.positive? ? kb : nil
    rescue StandardError, LoadError
      nil
    end

    def darwin_functions
      return @darwin_functions if defined?(@darwin_functions)

      @darwin_functions = begin
        require "fiddle"
        libproc = Fiddle.dlopen("/usr/lib/libproc.dylib")
        libc = Fiddle.dlopen(nil)
        {
          rusage: Fiddle::Function.new(
            libproc["proc_pid_rusage"],
            [Fiddle::TYPE_INT, Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP],
            Fiddle::TYPE_INT,
          ),
          getrusage: Fiddle::Function.new(
            libc["getrusage"],
            [Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP],
            Fiddle::TYPE_INT,
          ),
        }
      rescue StandardError, LoadError
        nil
      end
    end
  end
end
