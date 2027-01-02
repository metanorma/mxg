# frozen_string_literal: true

require "set"

module NextGraph
  # The graph resolver — owns the graph built from the loaded config: the
  # inputs (input.yml), the model graph (processes.yml: `models:` declared
  # targets and `processes:` steps), the processor catalogue
  # (processors.yml) and the outputs (output.yml).
  #
  # It answers what a name is — a target and its model kind, the process
  # that produces it, the input it comes from — and resolves requested
  # outputs to the dependency-ordered GraphDag.
  class GraphResolver
    DEFAULT_CATALOGUE_PATH = File.join(NextGraph::ROOT, "processors.yml")
    DEFAULT_KINDS_PATH = File.join(NextGraph::ROOT, "models.yml")
    MEMO_LIMIT = 32
    MemoEntry = Struct.new(:resolver, :fingerprints, keyword_init: true)

    attr_reader :inputs, :targets, :processes, :processors, :outputs, :model_targets, :kinds

    class << self
      # A content-addressed in-process memo (#36): returns the resolver of an
      # unchanged config — parsed documents, processor catalogue, kinds and
      # the resolved targets/processes/outputs — without re-parsing the
      # composed YAML. The entry is keyed by the root config paths and
      # validated against the size+mtime+content digest of every config
      # file, include, nested descriptor, catalogue and kinds file (and the
      # sibling processes.yml/output.yml candidates); any change misses and
      # re-resolves. A resolver is read-only after construction.
      def for(config_paths, catalogue_path: DEFAULT_CATALOGUE_PATH,
              kinds_path: DEFAULT_KINDS_PATH)
        roots = Array(config_paths).map { |path| File.expand_path(path) }
        key = [roots, File.expand_path(catalogue_path),
               File.expand_path(kinds_path)]
        @config_memo ||= {}
        @memo_hits ||= 0
        @memo_misses ||= 0
        entry = @config_memo[key]
        fresh = !entry.nil? &&
          entry.fingerprints.all? { |path, fp| file_fingerprint(path) == fp }
        if fresh
          @memo_hits += 1
          return entry.resolver
        end

        resolver = new(config_paths, catalogue_path: catalogue_path,
                                     kinds_path: kinds_path)
        @memo_misses += 1
        @config_memo[key] = MemoEntry.new(
          resolver: resolver,
          fingerprints: dependency_fingerprints(resolver, roots),
        )
        trim_memo
        resolver
      end

      def memo_stats
        {
          "hits" => (@memo_hits ||= 0),
          "misses" => (@memo_misses ||= 0),
          "entries" => (@config_memo ||= {}).size,
        }
      end

      def clear_memo!
        @config_memo = {}
        @memo_hits = 0
        @memo_misses = 0
      end

      private

      def dependency_fingerprints(resolver, roots)
        paths = []
        paths.concat(resolver.config_document_paths)
        paths.concat(resolver.nested_descriptor_paths)
        paths << resolver.catalogue_path
        paths << resolver.kinds_path
        roots.each do |root|
          dir = File.dirname(root)
          paths << File.join(dir, "processes.yml")
          paths << File.join(dir, "output.yml")
        end
        paths.map { |path| File.expand_path(path.to_s) }.uniq.each_with_object({}) do |path, map|
          map[path] = file_fingerprint(path)
        end
      end

      def file_fingerprint(path)
        stat = File.stat(path)
        "#{stat.size}:#{stat.mtime.to_i}.#{stat.mtime.nsec}:#{GraphCanonical.file_sha256(path)}"
      rescue SystemCallError
        "missing"
      end

      def trim_memo
        while @config_memo.size > MEMO_LIMIT
          @config_memo.delete(@config_memo.keys.first)
        end
      end
    end

    # config_paths — the config file(s) and their includes compose into one
    # graph (a deliverable/output file includes the shared input.yml).
    def initialize(config_paths,
                   catalogue_path: DEFAULT_CATALOGUE_PATH,
                   kinds_path: DEFAULT_KINDS_PATH)
      @config = GraphConfigLoader.new(config_paths,
                                      catalogue_path: catalogue_path,
                                      kinds_path: kinds_path)
      @kinds = @config.kinds
      build_processors
      build_inputs
      build_processes
      build_outputs
      build_targets
    end

    # the base directory the data-source locations resolve against — the
    # input.yml `source_root:` declaration (nil when not declared: the
    # config file's own directory)
    def source_root
      @config.source_root
    end

    # the processor catalogue path (diagnostic origin for catalogue errors)
    def catalogue_path
      @config.catalogue_path
    end

    # the config-schema diagnostics collected while loading the config files
    def config_diagnostics
      @config.schema_diagnostics
    end

    # every composed config document path (roots and includes)
    def config_document_paths
      @config.documents.map(&:path)
    end

    # the nested metanorma:collection@1 descriptor files read while
    # expanding the data sources (watch targets for preview/change detection)
    def nested_descriptor_paths
      @config.nested_descriptor_paths
    end

    # the kind registry path (models.yml)
    def kinds_path
      @config.kinds_path
    end

    # the strict diagnostic policy declared by the config
    def strict?
      @config.strict?
    end

    # the execution profile name declared by the config (nil when none)
    def execution_profile
      @config.execution_profile
    end

    # the declared diagnostics profile overrides
    def diagnostics_config
      @config.diagnostics_config
    end

    def diagnostics_declared?
      @config.diagnostics_declared?
    end

    def views
      @config.views
    end

    def layouts
      @config.layouts
    end

    def profiles
      @config.profiles
    end

    def parameters
      @config.parameters
    end

    def transforms
      @config.transforms
    end

    def projections
      @config.projections
    end

    def variants
      @config.variants
    end

    def site
      @config.site
    end

    # the configured expansions (component instances: id, component,
    # members, bind) — the staged build maps collection leaf targets back
    # to their member ids through them
    def expansions
      @config.expansions
    end

    # --- lookups ---------------------------------------------------------

    def input(id)
      @inputs[id]
    end

    def target(id)
      @targets[id]
    end

    def process(id)
      @processes[id]
    end

    def processor(name)
      @processors[name]
    end

    def output(id)
      @outputs[id]
    end

    # --- resolution ------------------------------------------------------

    # rake/make: a target is the name of a model node. From the requested
    # targets — an artifact id or a target name; the default is all
    # artifacts — walk back through the targets each process's input ports
    # require to the source targets. Returns the resolved GraphDag: one
    # node per target, with the process that produces it (nil for a
    # data-source target) and the targets it requires, in dependency order.
    def dag(target_names = nil)
      requested = target_names.nil? || target_names.empty? ? @outputs.keys : target_names
      nodes = []
      seen = Set.new
      visiting = Set.new

      visit = lambda do |name|
        return if seen.include?(name)
        raise GraphResolutionError, "cycle in the dependency graph at target #{name.inspect}" if visiting.include?(name)

        visiting.add(name)
        target = @targets[name] or raise GraphResolutionError, "unknown target #{name.inspect}"
        if (process = target.producer)
          requires = process.required_targets
          requires.each { |ref| visit.call(ref) }
          nodes << GraphDagNode.new(target, process, requires)
        else
          nodes << GraphDagNode.new(target, nil, [])
        end
        visiting.delete(name)
        seen.add(name)
      end

      requested.each do |name|
        if (output = @outputs[name])
          output.required_targets.each { |ref| visit.call(ref) }
        elsif @targets.key?(name)
          visit.call(name)
        else
          raise GraphResolutionError, "unknown target #{name.inspect} (not an artifact id or target name)"
        end
      end
      GraphDag.new(nodes)
    end

    private

    # --- construction ----------------------------------------------------

    def build_processors
      @processors = GraphCollection.new(key: :name)
      @config.processors.each { |processor| @processors << processor }
    end

    def build_inputs
      @inputs = GraphCollection.new
      @config.inputs.each { |input| @inputs << input }
    end

    def build_processes
      @processes = GraphCollection.new
      @config.processes.each { |process| @processes << process }
    end

    def build_outputs
      @outputs = GraphCollection.new
      @config.outputs.each { |output| @outputs << output }
    end

    # every target in the model graph: the produced targets declared in
    # `models:` (with their kinds), the source targets (the inputs from
    # input.yml) and the targets the processes' `output` names
    def build_targets
      @targets = GraphCollection.new
      @model_targets = GraphCollection.new
      @config.model_targets.each { |target| add_model_target(target) }
      @inputs.each do |input|
        target = @targets[input.id]
        unless target
          target = GraphTarget.new(input.id, input.kind,
                                   attributes: input.attributes,
                                   aliases: input.aliases,
                                   origin: input.origin)
          @targets << target
        end
        target.input = input
      end
      @processes.each do |process|
        next unless process.output.is_a?(String)

        target = @targets[process.output]
        unless target
          target = GraphTarget.new(process.output, origin: process.origin)
          @targets << target
        end
        target.add_producer(process)
        process.target_kind = target.kind if target.kind
      end
    end

    def add_model_target(target)
      @model_targets << target
      @targets << target
      target.children.each { |child| add_model_target(child) }
    end
  end
end
