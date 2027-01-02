# frozen_string_literal: true

require "fileutils"

module NextGraph
  # The in-process conformance daemon (#54): runs the standing conformance
  # service's tick loop on a background thread inside the hosting process
  # (no supervisor or OS service unit), persisting the per-schedule
  # RunState after every tick so a restart resumes the schedule cadence.
  #
  #   daemon = NextGraph::ConformanceDaemon.new(service: service, state_path: "state.yml", poll_seconds: 5)
  #   daemon.start                # background thread; tick every poll_seconds
  #   daemon.tick_once            # synchronous single tick
  #   daemon.stop.wait            # stop the thread and wait for it
  class ConformanceDaemon
    attr_reader :service, :state_path, :poll_seconds, :ticks, :last_runs,
                :error

    def initialize(service:, state_path: nil, poll_seconds: 1.0, on_tick: nil)
      @service = service
      @state_path = state_path.to_s.strip.empty? ? nil : File.expand_path(state_path.to_s)
      @poll_seconds = poll_seconds.to_f
      @on_tick = on_tick
      @ticks = 0
      @last_runs = []
      @stop = false
      @error = nil
      @thread = nil
    end

    # run one tick synchronously, persist state and invoke on_tick
    def tick_once(now: Time.now.utc)
      runs = service.tick(now: now)
      persist_state
      @ticks += 1
      @last_runs = runs
      @on_tick&.call(self, runs, now)
      runs
    end

    # start the tick loop on a background thread; max_ticks 0 runs until
    # stop (or the thread's polling interval elapses)
    def start(max_ticks: 0)
      limit = max_ticks.to_i
      @stop = false
      @thread = Thread.new do
        loop do
          tick_once
          break if stop? || (limit.positive? && @ticks >= limit)

          sleep(@poll_seconds) if @poll_seconds.positive?
          break if stop?
        end
      rescue StandardError => e
        @error = e
      end
      self
    end

    # request the background loop to stop after the current tick
    def stop
      @stop = true
      self
    end

    # wait for the background thread (optionally bounded by timeout seconds)
    def wait(timeout: nil)
      @thread&.join(timeout)
      self
    end

    def running?
      @thread&.alive? == true
    end

    def failed?
      !@error.nil?
    end

    def stopped?
      @stop == true
    end

    private

    def stop?
      @stop == true
    end

    def persist_state
      return if state_path.nil?

      FileUtils.mkdir_p(File.dirname(state_path))
      state = ConformanceRunner::ServiceState.new(
        schema_version: ConformanceRunner::ServiceState::SCHEMA_VERSION,
        states: service.states,
      )
      temp = "#{state_path}.tmp-#{Process.pid}-#{Thread.current.object_id}"
      File.write(temp, state.to_yaml)
      File.rename(temp, state_path)
    rescue SystemCallError
      nil
    end
  end
end
