# frozen_string_literal: true

require "etc"
require_relative "graph_metrics"

module NextGraph
  # A bounded Ractor worker pool for independent work whose inputs and
  # results are plain data (strings, symbols, numbers, frozen hashes and
  # arrays) — per-document parses and compiles, not arbitrary stateful
  # blocks.
  #
  # Worker: a shareable callable (a module/class with `.call(item)`, or a
  # shareable Proc). The callable must be safe to run in a non-main Ractor
  # and must not capture non-shareable state. It is also called on the
  # caller Ractor for:
  #
  # * items that cannot be made shareable (e.g. values holding a Proc or IO);
  # * the graceful fallback when the runtime or the worker stack cannot run
  #   in Ractors (a `Ractor::*` failure inside a worker, a Ractor that dies,
  #   or Ractors being unavailable — Windows, a non-main Ractor, an older
  #   Ruby without +Ractor::Port+).
  #
  # Bounded size: +min(cores, memory_budget / per_worker)+, capped by
  # +requested+ (e.g. the build's --jobs) and +size+; disabled by
  # `MXG_RACTOR_WORKERS=0`. The memory budget defaults to 8 GiB
  # (`MXG_MEMORY_BUDGET_MB`), each worker's budget defaults to 512 MiB
  # (`MXG_RACTOR_WORKER_MB`) or the caller's +per_worker_kb+.
  #
  # Memory: Ractors share one process address space (and Ruby 4.0's GC is
  # process-wide), so per-Ractor RSS is not separable. The pool records
  # the process RSS observed when each worker reports, the process peak
  # RSS, and enforces the budget by stopping dispatch, draining the
  # in-flight work and running the rest on the caller Ractor.
  class RactorPool
    STOP = :next_graph_ractor_pool_stop
    WORKERS_ENV = "MXG_RACTOR_WORKERS"
    MEMORY_BUDGET_ENV = "MXG_MEMORY_BUDGET_MB"
    PER_WORKER_ENV = "MXG_RACTOR_WORKER_MB"
    DEFAULT_MEMORY_BUDGET_MB = 8192.0
    DEFAULT_PER_WORKER_MB = 512.0
    UNSUPPORTED = :__next_graph_unshareable__

    private_constant :UNSUPPORTED

    attr_reader :size, :memory_budget_kb, :per_worker_kb, :stats, :mode,
                :fallback_reason

    class << self
      # Whether this runtime can run the pool: Ractor with Port (Ruby 4),
      # not Windows (Ractor is unsupported there), and the main Ractor (a
      # worker Ractor does not own a nested pool).
      def available?
        return false unless defined?(::Ractor)
        return false unless defined?(::Ractor::Port)
        return false if RUBY_PLATFORM.match?(/mswin|mingw|cygwin|windows/i)

        ::Ractor.current.equal?(::Ractor.main)
      rescue StandardError
        false
      end

      # The --jobs / env worker cap: nil when unset or "auto", 0 when the
      # pool is disabled, a positive Integer when capped.
      def workers_env(env = ENV)
        value = env[WORKERS_ENV].to_s.strip
        return nil if value.empty? || value.casecmp?("auto")
        return 0 if %w[0 false off no].include?(value.downcase)

        number = Integer(value, 10)
        number.negative? ? 0 : number
      rescue ArgumentError
        nil
      end

      def enabled?(env: ENV)
        available? && workers_env(env) != 0
      end

      def cores
        [Etc.nprocessors, 1].max
      rescue StandardError
        1
      end

      def memory_budget_kb(env: ENV)
        mb = env[MEMORY_BUDGET_ENV]
        mb = DEFAULT_MEMORY_BUDGET_MB if mb.nil? || mb.to_s.strip.empty?
        (Float(mb) * 1024).to_i
      rescue ArgumentError, TypeError
        (DEFAULT_MEMORY_BUDGET_MB * 1024).to_i
      end

      def per_worker_kb(env: ENV)
        mb = env[PER_WORKER_ENV]
        mb = DEFAULT_PER_WORKER_MB if mb.nil? || mb.to_s.strip.empty?
        (Float(mb) * 1024).to_i
      rescue ArgumentError, TypeError
        (DEFAULT_PER_WORKER_MB * 1024).to_i
      end

      # min(cores, memory_budget / per_worker): at least one worker (size
      # one is the sequential path, so a budget below one worker's share
      # never exceeds the budget with a Ractor).
      def planned_size(cores:, memory_budget_kb:, per_worker_kb:)
        cpu = [Integer(cores), 1].max
        memory = if memory_budget_kb && per_worker_kb && per_worker_kb.positive?
                   Integer(memory_budget_kb) / Integer(per_worker_kb)
                 else
                   cpu
                 end
        count = [cpu, memory].min
        count.positive? ? count : 1
      rescue ArgumentError, TypeError
        1
      end

      def rss_kb
        GraphMetrics.rss_kb
      end

      def peak_rss_kb
        GraphMetrics.peak_rss_kb
      end

      # The worker Ractor body: receive [item_index, payload] messages and
      # return [worker_index, item_index, outcome] on the results port
      # until STOP. Every exception is reported as an outcome so a worker
      # never dies silently with work in flight.
      def serve(worker, port, worker_index)
        item_index = nil
        loop do
          message = ::Ractor.receive
          break if message.equal?(STOP)

          item_index, item = message
          outcome = run_item(worker, item)
          port << [worker_index, item_index, outcome]
          item_index = nil
        end
      rescue Exception => e # rubocop:disable Lint/RescueException
        report_worker_error(port, worker_index, item_index, e)
        nil
      end

      def run_item(worker, item)
        [:ok, worker.call(item)]
      rescue Exception => e # rubocop:disable Lint/RescueException
        [:error, e.class.name, e.message.to_s, Array(e.backtrace)]
      end

      def report_worker_error(port, worker_index, item_index, error)
        port << [worker_index, item_index,
                 [:error, error.class.name, error.message.to_s,
                  Array(error.backtrace)]]
      rescue Exception # rubocop:disable Lint/RescueException
        nil
      end

      # A Ractor error raised inside a worker is a runtime capability
      # failure; the item runs sequentially instead.
      def ractor_failure?(class_name)
        class_name.to_s.start_with?("Ractor::")
      end

      def rebuild_error(class_name, message, backtrace)
        klass = resolve_class(class_name)
        error = begin
          klass.new(message)
        rescue StandardError
          RuntimeError.new(message)
        end
        error.set_backtrace(Array(backtrace)) if backtrace && !backtrace.empty?
        error
      end

      def resolve_class(class_name)
        name = class_name.to_s
        return RuntimeError if name.empty?

        mod = Object
        name.split("::").each do |part|
          return RuntimeError unless mod.const_defined?(part, false)

          mod = mod.const_get(part, false)
        end
        mod.is_a?(Class) && mod <= Exception ? mod : RuntimeError
      rescue NameError
        RuntimeError
      end
    end

    def initialize(worker:, size: nil, requested: nil, per_worker_kb: nil,
                   memory_budget_kb: nil, env: ENV, available: nil, cores: nil)
      @worker = worker
      @available = available.nil? ? self.class.available? : available == true
      env_workers = self.class.workers_env(env)
      @env_disabled = env_workers == 0
      @disabled = !@available || @env_disabled
      @cores = cores.nil? ? self.class.cores : [Integer(cores), 1].max
      @memory_budget_kb = memory_budget_kb.nil? ? self.class.memory_budget_kb(env: env) : Integer(memory_budget_kb)
      @per_worker_kb = per_worker_kb.nil? ? self.class.per_worker_kb(env: env) : Integer(per_worker_kb)
      @size = planned_size(size, requested, env_workers)
      @stats = {}
      @mode = :sequential
      @fallback_reason = nil
      @memory_capped = false
    end

    # Map +items+ in input order, running at most +size+ items at once.
    # A worker error propagates out of #map with the earliest error by
    # input index; a Ractor capability failure falls back to the caller
    # Ractor and still returns every result in input order.
    def map(items)
      list = items.to_a
      started = monotonic
      reset_run(list.length)
      return finish_run(started) if list.empty?

      if !@memory_capped && over_memory_budget?
        @memory_capped = true
        @fallback_reason = "memory budget exceeded before dispatch"
        @mode = :fallback
        return finish_run(started, run_sequential(list))
      end
      if sequential_only?
        results = run_sequential(list)
        @mode = :sequential
        return finish_run(started, results)
      end

      parallel = []
      local = []
      list.each_with_index do |item, index|
        shareable = shareable_item(item)
        if shareable.equal?(UNSUPPORTED)
          local << index
        else
          parallel << [index, shareable]
        end
      end
      if parallel.length <= 1
        @mode = :sequential
        @fallback_reason = "fewer than two shareable items"
        return finish_run(started, run_sequential(list))
      end

      results = run_parallel(list, parallel, local)
      finish_run(started, results)
    end

    def ractor_used?
      @mode == :parallel
    end

    def fallback?
      @mode == :fallback
    end

    def memory_capped?
      @memory_capped == true
    end

    private

    def planned_size(explicit_size, requested, env_workers)
      formula = self.class.planned_size(
        cores: @cores, memory_budget_kb: @memory_budget_kb,
        per_worker_kb: @per_worker_kb,
      )
      caps = [explicit_size, requested].compact
      caps << env_workers if env_workers&.positive?
      planned = caps.empty? ? formula : [formula, *caps.map { |v| [Integer(v), 1].max }].min
      planned = 1 if env_workers == 0
      [planned, 1].max
    rescue ArgumentError, TypeError
      1
    end

    def reset_run(item_count)
      @stats = {}
      @mode = :sequential
      @fallback_reason = nil
      @memory_capped = @memory_budget_kb < @per_worker_kb
      if @memory_capped
        @fallback_reason = "memory budget below one worker"
      elsif @env_disabled
        @fallback_reason = "disabled by #{WORKERS_ENV}"
      elsif !@available
        @fallback_reason = "Ractors unavailable"
      end
      @ractor_fallback_message = nil
      @items = item_count
      @spawned_workers = 0
      @parallel_items = 0
      @local_items = 0
      @worker_rss_kb = {}
      @peak_rss_kb = [self.class.peak_rss_kb, self.class.rss_kb].compact.max
      @started = monotonic
    end

    def sequential_only?
      @disabled || @size <= 1 || @items <= 1
    end

    def run_sequential(list)
      list.map { |item| @worker.call(item) }
    end

    def shareable_item(item)
      ::Ractor.make_shareable(item, copy: true)
    rescue StandardError, ::Ractor::Error
      UNSUPPORTED
    end

    def over_memory_budget?
      return false unless @memory_budget_kb.positive?

      current = self.class.rss_kb
      !current.nil? && current > @memory_budget_kb
    end

    def sample_memory!(worker_index = nil)
      current = self.class.rss_kb
      peak = self.class.peak_rss_kb
      observed = [current, @peak_rss_kb].compact.max
      @peak_rss_kb = [observed, peak].compact.max
      return if worker_index.nil? || current.nil?

      @worker_rss_kb[worker_index] = [@worker_rss_kb[worker_index] || 0, current].max
    end

    def run_parallel(list, parallel, local)
      @parallel_items = parallel.length
      @local_items = local.length
      count = [@size, parallel.length].min
      port = ::Ractor::Port.new
      workers = []
      begin
        count.times do |index|
          workers << ::Ractor.new(@worker, port, index) do |worker, results_port, worker_index|
            NextGraph::RactorPool.serve(worker, results_port, worker_index)
          end
        end
      rescue StandardError, ::Ractor::Error => e
        stop_workers(workers)
        @spawned_workers = 0
        @fallback_reason = "#{e.class}: #{e.message}"
        @mode = :fallback
        return run_sequential(list)
      end
      @spawned_workers = workers.length
      results = Array.new(list.length)
      errors = {}
      pending = parallel.dup
      idle = (0...count).to_a
      in_flight = {}
      stop_dispatch = false
      fallback = false
      capability_failed = false
      sample_memory!

      begin
        loop do
          unless stop_dispatch
            idle.dup.each do |worker_index|
              break if pending.empty?

              if over_memory_budget?
                @memory_capped = true
                @fallback_reason ||= "memory budget exceeded during dispatch"
                stop_dispatch = true
                fallback = true
                break
              end

              idle.delete(worker_index)
              item_index, item = pending.shift
              begin
                workers[worker_index] << [item_index, item]
                in_flight[worker_index] = [item_index, item]
              rescue StandardError, ::Ractor::Error => e
                pending.unshift([item_index, item])
                @fallback_reason ||= "#{e.class}: #{e.message}"
                stop_dispatch = true
                fallback = true
                capability_failed = true
                break
              end
            end
          end
          break if in_flight.empty?

          outcome = receive_next(port, workers, in_flight)
          case outcome[0]
          when :result
            worker_index, item_index, payload = outcome[1]
            finished = in_flight.delete(worker_index)
            if item_index.nil?
              pending << finished if finished
              @fallback_reason ||= "worker #{worker_index} failed"
              stop_dispatch = true
              fallback = true
              capability_failed = true
              next
            end
            idle << worker_index
            sample_memory!(worker_index)
            handled = handle_outcome(item_index, payload, results, errors)
            if handled == :ractor_error
              @fallback_reason ||= @ractor_fallback_message
              stop_dispatch = true
              fallback = true
              capability_failed = true
            elsif handled == :error
              stop_dispatch = true
            end
          when :worker_ended
            worker_index = outcome[1]
            finished = in_flight.delete(worker_index)
            if worker_index
              idle.delete(worker_index)
              pending << finished if finished
            end
            @fallback_reason ||= "worker #{worker_index} terminated"
            stop_dispatch = true
            fallback = true
            capability_failed = true
          when :select_error
            @fallback_reason ||= outcome[1]
            stop_dispatch = true
            fallback = true
            capability_failed = true
            pending.concat(in_flight.values)
            in_flight.clear
            break
          end
        end
      ensure
        stop_workers(workers)
      end

      @mode = if fallback || @memory_capped
                :fallback
              else
                :parallel
              end
      sample_memory!
      # A Ractor capability failure invalidates the worker outcomes for
      # parity: every item is computed again on the caller Ractor.
      if capability_failed
        results = Array.new(list.length)
        errors = {}
      end
      complete_sequentially(list, results, errors)
      results
    end

    # Wait for the next worker outcome or worker termination. Returns
    # [:result, [worker_index, item_index, outcome]],
    # [:worker_ended, worker_index], or [:select_error, message].
    def receive_next(port, workers, in_flight)
      busy = in_flight.keys.filter_map { |index| workers[index] }
      ready, message = ::Ractor.select(port, *busy)
      if ready.equal?(port)
        worker_index, item_index, outcome = message
        [:result, [worker_index, item_index, outcome]]
      else
        [:worker_ended, workers.index(ready)]
      end
    rescue ::Ractor::Error => e
      [:select_error, "#{e.class}: #{e.message}"]
    end

    def handle_outcome(item_index, outcome, results, errors)
      kind, *rest = outcome
      case kind
      when :ok
        results[item_index] = rest[0]
        :ok
      when :error
        class_name, message, backtrace = rest
        if self.class.ractor_failure?(class_name)
          @ractor_fallback_message = "#{class_name}: #{message}"
          :ractor_error
        else
          errors[item_index] = [class_name, message, backtrace]
          :error
        end
      else
        errors[item_index] = ["RuntimeError", "unknown worker outcome", []]
        :error
      end
    rescue StandardError => e
      errors[item_index] = [e.class.name, e.message.to_s, Array(e.backtrace)]
      :error
    end

    # Complete every index that has neither a result nor an error on the
    # caller Ractor in input order: this preserves sequential semantics
    # (the earliest error by input index wins and later items do not run)
    # after a Ractor fallback.
    def complete_sequentially(list, results, errors)
      list.each_index do |index|
        next unless results[index].nil?

        if errors.key?(index)
          class_name, message, backtrace = errors[index]
          raise self.class.rebuild_error(class_name, message, backtrace)
        end

        results[index] = @worker.call(list[index])
        sample_memory!
      end
      nil
    end

    def stop_workers(workers)
      workers.each do |worker|
        worker << STOP
      rescue StandardError, ::Ractor::Error
        nil
      end
      workers.each do |worker|
        worker.join
      rescue StandardError, ::Ractor::Error
        nil
      end
    end

    def finish_run(started, results = nil)
      @stats = {
        "mode" => @mode.to_s,
        "workers" => @spawned_workers,
        "size" => @size,
        "items" => @items,
        "parallel_items" => @parallel_items,
        "local_items" => @local_items,
        "memory_budget_kb" => @memory_budget_kb,
        "per_worker_kb" => @per_worker_kb,
        "memory_capped" => @memory_capped,
        "fallback_reason" => @fallback_reason,
        "peak_rss_kb" => @peak_rss_kb,
        "worker_rss_kb" => @worker_rss_kb.transform_keys(&:to_s),
        "wall_ms" => ((monotonic - started) * 1000).round(2),
      }
      results || []
    end

    def monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
