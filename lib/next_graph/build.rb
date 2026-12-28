# frozen_string_literal: true

# relaton's LutaML models must load before lutaml/model is first used by
# the config loader; otherwise Relaton's contributor model mapping is
# incomplete during later rendering.
require "relaton"

module NextGraph
  # Build — the reference runner: validates the graph, resolves the
  # requested outputs to the GraphDag, runs the DAG through the
  # GraphExecutor (which keeps every built target in its GraphStore),
  # links the needs × provides join over the built model graph
  # (GraphLinker → GraphResolution) and writes the artifacts (the outputs,
  # each a process instance over a processor method — `files.write`).
  #
  # The work files stay under <sample>/build/: one directory per produced
  # target (build/targets/<target-name>/); the artifacts go to
  # <out-root>/<destination>/ (the destination arg of the output).
  class Build
    attr_reader :resolver, :workspace, :executor, :model_graph, :resolution

    def initialize(config_paths, out_root: nil, targets: nil)
      @config_paths = Array(config_paths).map { |path| File.expand_path(path) }
      @sample = File.dirname(@config_paths.first)
      @out_root = out_root ? File.expand_path(out_root) : @sample
      @targets = targets
      @resolver = GraphResolver.new(@config_paths)
      source_root = File.expand_path(@resolver.source_root || @sample, @sample)
      @workspace = GraphWorkspace.new(sample: @sample, source_root: source_root, out_root: @out_root)
      @executor = GraphExecutor.new(@resolver, @workspace)
    end

    def run(check_only: false)
      GraphValidator.new(@resolver).validate!
      dag = @resolver.dag(@targets)
      puts "plan: #{dag.processes.map(&:output).join(' -> ')}"
      return if check_only

      @executor.run(dag)
      @model_graph = GraphModelGraph.new(@executor.store)
      @resolution = GraphLinker.new(@model_graph).resolve
      puts "link: #{@resolution.resolved.size} resolved, #{@resolution.unresolved.size} unresolved needs"
      @executor.write_artifacts(@targets)
      puts "build: ok"
    end
  end
end
