# frozen_string_literal: true

require "json"

module NextGraph
  # Fork-based heap isolation for the collection renders: composing the
  # edition XML and rendering a site output each hold several GB of
  # document models in memory, and Ruby does not return freed heap pages
  # to the OS, so a long-lived build process would carry one step's peak
  # into the next step and into the mn2pdf JVM. Running the heavy work in
  # a forked child that exits before the next phase starts hands its heap
  # back, keeping the process tree at one peak at a time.
  module ProcessIsolation
    # the fork was refused by the platform or the OS: the caller falls back
    # to running the work in-process
    class Unavailable < StandardError; end

    module_function

    # whether a child can be forked from the current Ractor: fork is
    # unavailable on platforms without it and from a non-main Ractor
    def forkable?
      return false unless Process.respond_to?(:fork)

      if defined?(Ractor) && Ractor.respond_to?(:main)
        return false unless Ractor.current == Ractor.main
      end

      true
    rescue StandardError
      false
    end

    # Fork +block+ into a child and return its pid; the caller reaps it
    # with Process.wait2. A fork the OS refuses raises Unavailable, which
    # the caller handles by running the work in-process.
    def spawn(&block)
      Process.fork(&block)
    rescue NotImplementedError, Errno::EAGAIN, Errno::ENOMEM => e
      raise Unavailable, e.message
    end

    # run +block+ in a forked child and wait for it; returns the
    # Process::Status. A fork the OS refuses raises Unavailable, which the
    # caller handles by running the work in-process.
    def run(&block)
      pid = spawn(&block)
      _, status = Process.wait2(pid)
      status
    end

    # Run +work+ in a forked child whose stdout and stderr are captured to
    # files under +dir+ and replayed on the parent's streams after the
    # child exits. +work+ runs in the child, receives the sidecar
    # +result_path+ and records its outcome there with write_result; an
    # exception escaping +work+ is recorded as an error result and the
    # child exits non-zero. Returns [status, result] — the child's
    # Process::Status and the result hash ({} when the child wrote none).
    def run_captured(dir, result_path)
      out_path = File.join(dir, "stdout.log")
      err_path = File.join(dir, "stderr.log")
      status = run do
        begin
          capture_io(out_path, err_path)
          yield result_path
        rescue Exception => e # rubocop:disable Lint/RescueException
          write_result(result_path,
                       "error_class" => e.class.name,
                       "error_message" => e.message)
          warn "#{e.class}: #{e.message}"
          exit!(1)
        end
        exit!(0)
      end
      replay_io(out_path, err_path)
      [status, read_result(result_path)]
    end

    # Redirect the child's stdout and stderr to files so the parent can
    # replay its output once it exits (the child's descriptors are its own
    # copies; the parent's streams are untouched).
    def capture_io(out_path, err_path)
      STDOUT.reopen(out_path, "w")
      STDERR.reopen(err_path, "w")
      STDOUT.sync = true
      STDERR.sync = true
      $stdout = STDOUT
      $stderr = STDERR
    rescue StandardError
      nil
    end

    # Replay the child's captured output on the parent's streams, so the
    # build's own streams (and a spec's stdout matcher) see the warnings
    # the child emitted.
    def replay_io(out_path, err_path)
      replay_stream(out_path, $stdout)
      replay_stream(err_path, $stderr)
    end

    def replay_stream(path, stream)
      return unless File.file?(path) && File.size(path).positive?

      stream.write(File.read(path))
      stream.flush
    rescue StandardError
      nil
    end

    # Record the child's JSON result (its outcome or its error) in the
    # sidecar file the parent reads after the child exits.
    def write_result(result_path, data)
      File.write(result_path, JSON.generate(data))
    end

    # Read the child's sidecar JSON result; {} when the child wrote none or
    # the file is unreadable.
    def read_result(result_path)
      return {} unless File.file?(result_path)

      data = JSON.parse(File.read(result_path))
      data.is_a?(Hash) ? data : {}
    rescue JSON::ParserError, SystemCallError
      {}
    end
  end
end
