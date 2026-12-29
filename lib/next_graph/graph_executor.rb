# frozen_string_literal: true

module NextGraph
  # The executor — runs a resolved GraphDag against the target store: for
  # each node in dependency order, binds the process's input ports to the
  # models already in the store, runs the processor's action class and
  # stores the produced GraphModel under the target's name. Artifacts
  # (output.yml) are output process instances and run through the same
  # action classes.
  #
  # With a GraphCache it computes a content-addressed key per target
  # (processor method + args + engine version + input keys, recursing to the
  # source file hashes) and skips a target whose key and output files are
  # already cached; changing one source invalidates only the targets that
  # depend on it. Every step's timing, memory, cache status and key are
  # recorded for the build report.
  class GraphExecutor
    attr_reader :resolver, :workspace, :store, :artifacts, :steps,
                :output_models, :cache, :cache_hits, :cache_misses,
                :cache_uncacheable, :node_keys

    def initialize(resolver, workspace, cache: nil)
      @resolver = resolver
      @workspace = workspace
      @cache = cache
      @store = GraphStore.new
      @steps = []
      @artifacts = []
      @output_models = []
      @node_keys = {}
      @cache_hits = 0
      @cache_misses = 0
      @cache_uncacheable = 0
    end

    def run(dag)
      compute_keys(dag)
      dag.each { |node| build(node) }
    end

    # run the output processes (files.write): the requested artifact ids,
    # or the artifacts over a requested target; all artifacts by default
    def write_artifacts(requested = nil)
      filter = requested.nil? || requested.empty? ? nil : requested
      @resolver.outputs.each do |output|
        next if filter && !filter.include?(output.id) &&
                (output.required_targets & filter).empty?

        started = GraphMetrics.now
        model = action_for(output).new(output, port_values(output), workspace).call
        @output_models << model
        destination = output.args["destination"].to_s
        root = workspace.destination(destination)
        artifact = GraphArtifact.new(
          id: output.id, kind: model.kind.to_s, destination: destination,
          root: root, files: artifact_files(model, root), model: model,
          output: output, duration_ms: GraphMetrics.ms_since(started),
        )
        @artifacts << artifact
        puts "artifact #{output.id}: #{model.path}"
      end
      @artifacts
    end

    # the cache statistics of this run
    def cache_stats
      {
        "enabled" => @cache&.enabled? == true,
        "hits" => @cache_hits,
        "misses" => @cache_misses,
        "uncacheable" => @cache_uncacheable,
        "entries" => cache_entry_count,
      }
    end

    private

    def cache_entry_count
      return 0 unless @cache&.enabled? && File.directory?(@cache.dir)

      Dir.children(@cache.dir).count { |name| name.end_with?(".json") }
    end

    # --- cache keys ------------------------------------------------------

    # keys in dependency order (a node's inputs are already keyed)
    def compute_keys(dag)
      @node_keys = {}
      dag.each { |node| @node_keys[node.id] = node_key(node) }
    end

    def node_key(node)
      node.source? ? source_key(node.target) : process_key(node)
    end

    def source_key(target)
      input = target.input
      path = input ? source_path(input) : nil
      content_hash = case
                     when path && File.directory?(path)
                       GraphCanonical.directory_sha256(path)
                     when path && File.file?(path)
                       GraphCanonical.file_sha256(path)
                     else
                       "missing"
                     end
      GraphCanonical.digest(
        "cache" => GraphCache::SCHEMA_VERSION,
        "engine" => VERSION,
        "kind" => target.kind.to_s,
        "source" => content_hash,
      )
    end

    def source_path(input)
      if input.file
        workspace.resolve_data_path(input.file, input.base_dir, input.config_dir)
      elsif input.root
        workspace.resolve_data_path(input.root, input.base_dir)
      end
    end

    def process_key(node)
      process = node.process
      inputs = process.input.map do |port, refs|
        ref_list(refs).map { |ref| [port.to_s, ref.to_s, @node_keys[ref.to_s]] }
      end
      GraphCanonical.digest(
        "cache" => GraphCache::SCHEMA_VERSION,
        "engine" => VERSION,
        "kind" => node.kind.to_s,
        "processor" => process.processor.name.to_s,
        "method" => process.method.name.to_s,
        "args" => GraphCanonical.value(process.args),
        "output" => process.output.to_s,
        "inputs" => inputs,
      )
    end

    def ref_list(refs)
      case refs
      when nil then []
      when Array then refs
      else [refs]
      end
    end

    # --- execution -------------------------------------------------------

    def build(node)
      started = GraphMetrics.now
      if node.process
        build_process_node(node, started)
      else
        build_source_node(node, started)
      end
    rescue StandardError => e
      record_failed_step(node, started, e)
      raise
    end

    def build_process_node(node, started)
      process = node.process
      action_class = action_for(process)
      key = @node_keys[node.id]
      cached = @cache&.read(key)
      cached = nil if cached && node.kind && cached.kind.to_s != node.kind.to_s
      if cached
        apply_target_aliases(cached, node.target)
        @cache_hits += 1
        @store << cached
        record_step(node, started, status: "cached", cache_key: key)
        puts "target #{node.id} (#{process.processor.name}.#{process.method.name}): #{cached.kind} [cached]"
        return
      end

      model = action_class.new(process, port_values(process), workspace).call
      apply_target_aliases(model, node.target)
      if @cache&.enabled?
        @cache_misses += 1
        stored = @cache.write(key, model,
                              allow_content_omission: action_class.cache_content_omission)
        @cache_uncacheable += 1 unless stored
      end
      @store << model
      record_step(node, started, status: "built", cache_key: key)
      puts "target #{node.id} (#{process.processor.name}.#{process.method.name}): #{model.kind}"
    end

    def build_source_node(node, started)
      model = source_model(node.target)
      @store << model
      record_step(node, started, status: "source", cache_key: @node_keys[node.id])
    end

    def record_step(node, started, status:, cache_key:)
      process = node.process
      @steps << GraphStep.new(
        target: node.id, kind: node.kind, source: process.nil?,
        processor: process&.processor&.name, method: process&.method&.name,
        status: status, duration_ms: GraphMetrics.ms_since(started),
        cache_key: cache_key, memory_kb: GraphMetrics.rss_kb,
      )
    end

    def record_failed_step(node, started, error)
      process = node.process
      @steps << GraphStep.new(
        target: node.id, kind: node.kind, source: process.nil?,
        processor: process&.processor&.name, method: process&.method&.name,
        status: "failed", duration_ms: GraphMetrics.ms_since(started),
        cache_key: @node_keys[node.id], memory_kb: GraphMetrics.rss_kb,
        error: error.message,
      )
    end

    def apply_target_aliases(model, target)
      target_aliases = target.aliases
      return if target_aliases.empty?

      model.aliases = (Array(model.aliases) + target_aliases).uniq
    end

    def action_for(process)
      process.method.action or
        raise GraphExecutionError, "no implementation for #{process.processor.name}.#{process.method.name}"
    end

    def port_values(process)
      pairs = []
      process.input.each do |port, value|
        pairs << if value.is_a?(Array)
                   [port, value.map { |ref| fetch_model(ref) }]
                 else
                   [port, fetch_model(value)]
                 end
      end
      GraphPortValues.new(pairs)
    end

    def fetch_model(name)
      store[name] or raise GraphExecutionError, "target #{name.inspect} has not been built"
    end

    def source_model(target)
      input = target.input or raise GraphExecutionError, "target #{target.id.inspect}: no source input"
      file = input.file && workspace.resolve_data_path(input.file, input.base_dir, input.config_dir)
      raise GraphExecutionError, "data source #{target.id}: file not found: #{file}" if file && !File.exist?(file)
      root = input.root && workspace.resolve_data_path(input.root, input.base_dir)
      raise GraphExecutionError, "data source #{target.id}: root not found: #{root}" if root && !File.directory?(root)

      GraphModel.new(id: target.id, kind: target.kind, path: file, root: root,
                     attributes: input.attributes, aliases: input.aliases,
                     provenance: GraphProvenance.new(source: "input.yml"))
    end

    # the written files of a model relative to the artifact's destination
    # root: the files.write written_paths when recorded, else the model's
    # file/directory
    def artifact_files(model, root)
      recorded = model.attributes["written_paths"]
      return Array(recorded).map(&:to_s) unless recorded.nil?

      if model.path && File.file?(model.path)
        prefix = "#{File.expand_path(root)}#{File::SEPARATOR}"
        expanded = File.expand_path(model.path)
        [expanded.start_with?(prefix) ? expanded.delete_prefix(prefix) : File.basename(model.path)]
      elsif model.root && File.directory?(model.root)
        GraphCanonical.directory_files(model.root)
      else
        []
      end
    end
  end
end
