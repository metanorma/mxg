# frozen_string_literal: true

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

    # run +block+ in a forked child and wait for it; returns the
    # Process::Status. A fork the OS refuses raises Unavailable, which the
    # caller handles by running the work in-process.
    def run(&block)
      pid = Process.fork(&block)
      _, status = Process.wait2(pid)
      status
    rescue NotImplementedError, Errno::EAGAIN, Errno::ENOMEM => e
      raise Unavailable, e.message
    end
  end
end
