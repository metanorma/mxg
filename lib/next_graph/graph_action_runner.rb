# frozen_string_literal: true

module NextGraph
  # Worker-Ractor entry point for graph process actions that declare
  # +ractor_parallel true+. A job carries a deep-copied GraphProcess, its
  # resolved input port values and a plain workspace descriptor; the worker
  # rebuilds a GraphWorkspace and runs the action class. The result is a
  # shareable {ok:, model:, duration_ms:} hash; a non-Ractor action error is
  # returned as {ok: false, ...} so the executor records the failed step
  # and raises in input order, while a Ractor::* error propagates so the
  # pool can fall back to the caller Ractor.
  module GraphActionRunner
    module_function

    def call(job)
      workspace_data = job[:workspace]
      workspace = GraphWorkspace.new(
        sample: workspace_data[:sample],
        source_root: workspace_data[:source_root],
        out_root: workspace_data[:out_root],
      )
      workspace.build_options = workspace_data[:build_options] if workspace_data[:build_options]
      workspace.reinflate_slice = workspace_data[:reinflate_slice]
      workspace.incremental_rebuild = workspace_data[:incremental_rebuild]
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      begin
        model = job[:action].new(job[:process], job[:inputs], workspace).call
        {
          ok: true,
          model: model,
          duration_ms: elapsed_ms(started),
        }
      rescue ::Ractor::Error
        raise
      rescue StandardError => e
        {
          ok: false,
          error_class: e.class.name,
          message: e.message.to_s,
          backtrace: Array(e.backtrace),
          duration_ms: elapsed_ms(started),
        }
      end
    end

    # Run each action class's main-Ractor worker preparation (loading the
    # gems and constants a worker Ractor cannot autoload). An action that
    # defines no preparation needs nothing.
    def prepare!(action_classes = [])
      action_classes.uniq.all? do |action_class|
        if action_class.respond_to?(:ractor_prepare!)
          action_class.ractor_prepare!
        else
          true
        end
      rescue StandardError, ::Ractor::Error
        false
      end
    end

    def elapsed_ms(started)
      ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
    end
  end
end
