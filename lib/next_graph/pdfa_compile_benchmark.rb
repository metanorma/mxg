# frozen_string_literal: true

require "fileutils"
require "json"

module NextGraph
  # PdfaCompileBenchmark — the spec-pdf-core PDF Reference compile
  # benchmark: compiles one document through the Metanorma model front end
  # and records the compile stage timings, wall and CPU seconds, and the
  # peak resident memory. `script/bench_pdfa.rb` runs it from the command
  # line; its default document is the PDF Reference
  # (~/src/pdf-association/spec-pdf-core/sources/pdf-reference).
  #
  # The compile options mirror the runner's compile-documents step
  # (frontend: "model", novalid, no font installation, agree_to_terms), so
  # the numbers are the document compile the collection pipeline runs. The
  # default extensions are the XML and presentation outputs; pass
  # extensions: "xml,presentation,pdf" for the complete PDF path.
  class PdfaCompileBenchmark
    SCHEMA_VERSION = "1"
    DEFAULT_EXTENSIONS = "xml,presentation"

    attr_reader :source, :output_dir, :extensions, :result

    def initialize(source:, output_dir:, extensions: DEFAULT_EXTENSIONS)
      @source = File.expand_path(source.to_s)
      @output_dir = File.expand_path(output_dir.to_s)
      @extensions = normalize_extensions(extensions)
    end

    # Compile the document, recording stage boundaries, wall/CPU time and
    # peak RSS. Returns the result; never raises on a compile failure (the
    # failure is recorded on the result). The front end and flavor gem load
    # is timed separately (startup_seconds): it is a per-process cost, not a
    # per-document one.
    def run
      stages = []
      reporter = stage_reporter(stages)
      previous = nil
      assigned = false
      compiler = nil
      error = nil
      peak = PeakRss.new.start
      startup_started = monotonic
      startup_cpu_started = cpu_seconds
      started = startup_started
      cpu_started = startup_cpu_started
      startup_wall = 0.0
      startup_cpu = 0.0
      begin
        load_front_end
        startup_wall = monotonic - startup_started
        startup_cpu = cpu_seconds - startup_cpu_started
        FileUtils.mkdir_p(@output_dir)
        context = Metanorma::Context.current
        previous = context.stage_reporter
        context.stage_reporter = reporter
        assigned = true
        started = monotonic
        cpu_started = cpu_seconds
        compiler = Metanorma::Compile.new
        compiler.compile(@source, compile_options)
      rescue Exception => e # rubocop:disable Lint/RescueException
        error = "#{e.class}: #{e.message}"
      ensure
        wall = monotonic - started
        cpu = cpu_seconds - cpu_started
        Metanorma::Context.current.stage_reporter = previous if assigned
        rss = peak.stop
      end
      @result = PdfaCompileResult.new(
        source: @source, extensions: @extensions, output_dir: @output_dir,
        startup_seconds: startup_wall, startup_cpu_seconds: startup_cpu,
        wall_seconds: wall, cpu_seconds: cpu, peak_rss_kb: rss,
        stages: stages, errors: compiler ? compiler.errors : [],
        error: error,
      )
      @result
    end

    # The compile options the runner's compile-documents step hands
    # Metanorma::Compile (frontend: "model").
    def compile_options
      {
        frontend: "model",
        extension_keys: @extensions.map(&:to_sym),
        novalid: true,
        install_fonts: false,
        output_dir: @output_dir,
        base_dir: File.dirname(@source),
        agree_to_terms: true,
        continue_without_fonts: true,
      }
    end

    private

    def load_front_end
      require "metanorma"
      flavor = MetanormaFlavors.document_flavor(nil, path: @source)
      MetanormaFlavors.load_document_classes([flavor]) unless flavor.empty?
    end

    def normalize_extensions(extensions)
      list = extensions.is_a?(Array) ? extensions : extensions.to_s.split(",")
      list.map { |ext| ext.to_s.strip }.reject(&:empty?)
    end

    # PhaseTimer reports each timed stage to the Context's stage_reporter:
    # start on entry, done with the elapsed seconds on exit. Overlapping
    # stages are rare, but a stage started and ended twice (per extension)
    # is recorded once per run, in completion order.
    def stage_reporter(stages)
      open = []
      lambda do |name, phase, seconds = nil, completed = nil|
        key = name.to_s
        if phase == :start
          open << [key, monotonic]
        else
          index = open.rindex { |entry| entry[0] == key }
          started = index ? open.delete_at(index)[1] : nil
          elapsed = seconds || (started ? monotonic - started : 0.0)
          stages << {
            "name" => key,
            "seconds" => elapsed.to_f.round(3),
            "completed" => completed != false,
          }
        end
      end
    end

    def monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def cpu_seconds
      times = Process.times
      times.utime + times.stime
    end

    # Samples the process RSS on a background thread while the compile runs;
    # peak_rss_kb is the high-water mark.
    class PeakRss
      SAMPLE_INTERVAL = 0.25

      attr_reader :peak_kb

      def initialize
        @peak_kb = 0
        @running = false
      end

      def start
        @peak_kb = current_kb
        @running = true
        @thread = Thread.new do
          while @running
            value = current_kb
            @peak_kb = value if value > @peak_kb
            sleep SAMPLE_INTERVAL
          end
        end
        self
      end

      def stop
        @running = false
        @thread&.join
        value = current_kb
        @peak_kb = value if value > @peak_kb
        @peak_kb
      end

      def current_kb
        status = "/proc/self/status"
        if File.readable?(status)
          return File.read(status)[/VmRSS:\s+(\d+)/, 1].to_i
        end

        IO.popen(["ps", "-o", "rss=", "-p", Process.pid.to_s], &:read).to_i
      rescue StandardError
        0
      end
    end

    # The benchmark report: stage timings, wall/CPU seconds (compile, and
    # the one-time startup separately), peak RSS and the compile's errors.
    class PdfaCompileResult
      attr_reader :source, :extensions, :output_dir, :startup_seconds,
                  :startup_cpu_seconds, :wall_seconds, :cpu_seconds,
                  :peak_rss_kb, :stages, :errors, :error

      def initialize(source:, extensions:, output_dir:, startup_seconds:,
                     startup_cpu_seconds:, wall_seconds:, cpu_seconds:,
                     peak_rss_kb:, stages:, errors:, error:)
        @source = source
        @extensions = extensions
        @output_dir = output_dir
        @startup_seconds = startup_seconds
        @startup_cpu_seconds = startup_cpu_seconds
        @wall_seconds = wall_seconds
        @cpu_seconds = cpu_seconds
        @peak_rss_kb = peak_rss_kb
        @stages = stages
        @errors = errors
        @error = error
      end

      def passed?
        @error.nil? && @errors.empty?
      end

      def report
        {
          "schema_version" => PdfaCompileBenchmark::SCHEMA_VERSION,
          "source" => @source,
          "extensions" => @extensions,
          "output_dir" => @output_dir,
          "status" => passed? ? "ok" : "failed",
          "startup_seconds" => @startup_seconds.to_f.round(3),
          "startup_cpu_seconds" => @startup_cpu_seconds.to_f.round(3),
          "wall_seconds" => @wall_seconds.to_f.round(3),
          "cpu_seconds" => @cpu_seconds.to_f.round(3),
          "peak_rss_mb" => (@peak_rss_kb / 1024.0).round(1),
          "stages" => @stages,
          "errors" => @errors,
          "error" => @error,
        }
      end

      def render_json
        JSON.pretty_generate(report)
      end

      def summary
        lines = [
          "source: #{File.basename(@source)} (#{@extensions.join(', ')})",
          "startup: #{@startup_seconds.round(1)}s  " \
          "compile wall: #{@wall_seconds.round(1)}s  " \
          "cpu: #{@cpu_seconds.round(1)}s  " \
          "peak RSS: #{(@peak_rss_kb / 1024.0).round(0)} MB",
        ]
        @stages.each do |stage|
          lines << format("  %-24s %8.1fs%s", stage["name"], stage["seconds"],
                          stage["completed"] ? "" : " (incomplete)")
        end
        lines << "errors: #{@errors.inspect}" unless @errors.empty?
        lines << "error: #{@error}" if @error
        lines.join("\n")
      end
    end
  end
end
