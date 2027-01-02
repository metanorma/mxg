# frozen_string_literal: true

require "digest"
require "fileutils"
require "tmpdir"

module NextGraph
  # The executor — runs a resolved GraphDag against the target store: for
  # each node in dependency order, binds the process's input ports to the
  # models already in the store, runs the processor's action class and
  # stores the produced GraphModel under the target's name. Artifacts
  # (output.yml) are output process instances and run through the same
  # action classes.
  #
  # With a GraphCache it computes a content-addressed key per target
  # (processor method + args + engine/catalogue version + input keys,
  # recursing to the source file hashes, AsciiDoc include trees, config
  # attributes/aliases and profile checksums); a target whose key and output
  # files are already cached is skipped, so changing one source invalidates
  # only the targets that depend on it. Every step's timing, memory, cache
  # status and key are recorded for the build report.
  class GraphExecutor
    attr_reader :resolver, :workspace, :store, :artifacts, :steps, :ractor_stats,
                :output_models, :cache, :cache_hits, :cache_misses,
                :cache_built, :cache_uncacheable, :cache_invalid, :node_keys,
                :retain, :remaining_consumers, :retain_targets,
                :skipped_targets

    # retain: :all keeps every produced model in the store until the
    # executor is discarded; retain: :live evicts a model as soon as its
    # last consumer (a DAG node input or an artifact output input) has
    # consumed it (last-consumer eviction, Phase 1 of the memory design).
    # retain_targets: target names that are never evicted (models post-run
    # readers still need, e.g. collection graphs for projections/lineage).
    # on_build: optional callback invoked with each produced model (built or
    # cached) before any later eviction can discard it.
    def initialize(resolver, workspace, cache: nil, retain: :all,
                   retain_targets: [], on_build: nil)
      policy = (retain || :all).to_sym
      unless %i[all live].include?(policy)
        raise ArgumentError,
              "unknown retain policy #{retain.inspect} (expected :all or :live)"
      end

      @resolver = resolver
      @workspace = workspace
      @cache = cache
      @retain = policy
      @retain_targets = Array(retain_targets).map(&:to_s).each_with_object({}) do |id, map|
        map[id] = true
      end
      @on_build = on_build
      @store = GraphStore.new
      @steps = []
      @artifacts = []
      @output_models = []
      @node_keys = {}
      @remaining_consumers = {}
      @skipped = {}
      @skipped_targets = []
      @cache_hits = 0
      @cache_misses = 0
      @cache_built = 0
      @cache_uncacheable = 0
      @cache_invalid = 0
      @peak_rss_baseline = GraphMetrics.peak_rss_kb
    end

    def run(dag)
      @dag = dag
      prepare_consumers(dag)
      @node_keys = {}
      @skipped = lazy_cache_skips(dag)
      @skipped_targets = @skipped.keys.sort
      begin
        if dag_ractor_enabled? && RactorPool.enabled?
          run_scheduled(dag)
        else
          run_sequential_dag(dag)
        end
      ensure
        @cache&.flush_index
      end
    end

    # The default deterministic DAG walk (unchanged from the sequential
    # executor): keys computed in dependency order as the run proceeds.
    def run_sequential_dag(dag)
      dag.each do |node|
        # keys are computed in dependency order as the run proceeds: the
        # inputs' outputs exist by the time a content-sensitive consumer's
        # key is computed (its input target output digests are read), so a
        # cold build keys exactly like the warm build that follows it (#131)
        @node_keys[node.id] = node_key(node)
        if @skipped[node.id.to_s]
          skip_cached_node(node)
        else
          build(node)
        end
      end
    end

    # Run the DAG in dependency order while allowing independent ready
    # nodes whose action opts into +ractor_parallel+ (the Expressir schema
    # collections) to run together in the bounded Ractor pool. Keys are
    # computed when a node becomes ready — the inputs' outputs exist by
    # then — and every result is applied in main in DAG order: store,
    # cache, consumer counts, history callbacks and report steps.
    def run_scheduled(dag)
      order = {}
      dag.nodes.each_with_index { |node, index| order[node.id.to_s] = index }
      @pending_nodes = {}
      dag.nodes.each { |node| @pending_nodes[node.id.to_s] = node }
      @completed_nodes = {}
      @ractor_actions_unavailable = nil

      until @pending_nodes.empty?
        ready = @pending_nodes.values.select do |node|
          node.requires.all? { |ref| @completed_nodes[ref.to_s] }
        end
        if ready.empty?
          raise GraphExecutionError,
                "dependency cycle while scheduling #{@pending_nodes.keys.sort.join(', ')}"
        end
        ready.sort_by! { |node| order[node.id.to_s] }

        source = ready.find(&:source?)
        if source
          process_scheduled_source(source)
          next
        end

        skipped = ready.find { |node| @skipped[node.id.to_s] }
        if skipped
          process_scheduled_skip(skipped)
          next
        end

        parallel = ready.select { |node| parallel_candidate?(node) }
        if parallel.length > 1 && run_parallel_nodes(parallel)
          next
        end

        process_scheduled_node(ready.first)
      end
    end

    def process_scheduled_source(node)
      @node_keys[node.id] = node_key(node)
      build(node)
      mark_scheduled_complete(node)
    end

    def process_scheduled_skip(node)
      @node_keys[node.id] = node_key(node)
      skip_cached_node(node)
      mark_scheduled_complete(node)
    end

    def process_scheduled_node(node)
      # keys are computed in dependency order as the run proceeds: the
      # inputs' outputs exist by the time a content-sensitive consumer's
      # key is computed (its input target output digests are read), so a
      # cold build keys exactly like the warm build that follows it (#131)
      @node_keys[node.id] = node_key(node)
      build(node)
      mark_scheduled_complete(node)
    end

    def mark_scheduled_complete(node)
      id = node.id.to_s
      @pending_nodes.delete(id)
      @completed_nodes[id] = true
    end

    # Ready-node Ractor execution is opt-in (MXG_RACTOR_DAG=1): on the
    # pinned stack Expressir's worker-side parse pays a per-Ractor warmup
    # and runs at ~2x the CPU of the main Ractor (measured on the 44 SRL
    # schema collections), so the default keeps the deterministic sequential
    # walk while the bounded scheduler and fallback remain ready for the
    # workloads/runtime where it wins.
    def dag_ractor_enabled?
      %w[1 true yes on].include?(ENV.fetch("MXG_RACTOR_DAG", "").to_s.strip.downcase)
    end

    def parallel_candidate?(node)
      return false if node.source? || node.process.nil?
      return false if @skipped[node.id.to_s]
      return false if @ractor_actions_unavailable
      return false unless dag_ractor_enabled?
      return false unless RactorPool.enabled?

      action_class = node.process.method.action
      action_class && action_class.ractor_parallel
    rescue StandardError
      false
    end

    def run_parallel_nodes(nodes)
      action_classes = nodes.map { |node| node.process.method.action }
      unless GraphActionRunner.prepare!(action_classes)
        @ractor_actions_unavailable = "worker preparation failed"
        return false
      end

      plans = nodes.map do |node|
        process = node.process
        action_class = action_for(process)
        key = node_key(node)
        @node_keys[node.id] = key
        cached = read_cached(node, key)
        { node: node, process: process, action_class: action_class,
          key: key, cached: cached }
      end
      pending_plans = plans.reject { |plan| plan[:cached] }
      jobs = pending_plans.map do |plan|
        plan[:started] = GraphMetrics.now
        {
          action: plan[:action_class],
          process: plan[:process],
          inputs: port_values(plan[:process]),
          workspace: workspace_payload,
        }
      end

      results = []
      unless jobs.empty?
        pool = RactorPool.new(
          worker: GraphActionRunner,
          requested: workspace.build_options.jobs,
          per_worker_kb: graph_worker_per_worker_kb,
          memory_budget_kb: RactorPool.memory_budget_kb(env: ENV),
          env: ENV,
        )
        results = pool.map(jobs)
        @ractor_stats = pool.stats
        @ractor_actions_unavailable = pool.fallback_reason if pool.fallback?
      end
      by_node = {}
      pending_plans.each_with_index do |plan, index|
        by_node[plan[:node].id.to_s] = results[index]
      end

      plans.each do |plan|
        node = plan[:node]
        if plan[:cached]
          apply_cached_process_model(node, plan[:cached], plan[:key])
        else
          result = by_node[node.id.to_s]
          unless result.is_a?(Hash) && result[:ok]
            error = rebuild_action_error(result)
            record_failed_step(node, plan[:started], error)
            raise error
          end
          apply_built_process_model(node, plan[:action_class], result[:model],
                                    plan[:key], plan[:started],
                                    result[:duration_ms])
        end
        mark_scheduled_complete(node)
      end
      true
    end

    def workspace_payload
      {
        sample: workspace.sample,
        source_root: workspace.source_root,
        out_root: workspace.out_root,
        build_options: workspace.build_options,
        reinflate_slice: workspace.reinflate_slice,
        incremental_rebuild: workspace.incremental_rebuild,
      }
    end

    def graph_worker_per_worker_kb
      value = ENV["MXG_RACTOR_GRAPH_WORKER_MB"]
      mb = value.nil? || value.to_s.strip.empty? ? 768.0 : Float(value)
      (mb * 1024).to_i
    rescue ArgumentError, TypeError
      (768.0 * 1024).to_i
    end

    def rebuild_action_error(result)
      class_name = result.is_a?(Hash) ? result[:error_class] : nil
      message = result.is_a?(Hash) ? result[:message].to_s : "graph action failed"
      backtrace = result.is_a?(Hash) ? result[:backtrace] : nil
      RactorPool.rebuild_error(class_name, message, backtrace)
    end

    def apply_cached_process_model(node, model, key)
      process = node.process
      apply_target_aliases(model, node.target)
      @cache_hits += 1
      @store << model
      model_built(model)
      record_step(node, GraphMetrics.now, status: "cached",
                  cache_status: "hit", cache_key: key)
      consume_refs(process.required_targets)
      puts "target #{node.id} (#{process.processor.name}.#{process.method.name}): #{model.kind} [cached]"
    end

    def apply_built_process_model(node, action_class, model, key, started,
                                  duration_ms)
      process = node.process
      apply_target_aliases(model, node.target)
      @cache_built += 1
      cache_status = store_in_cache(node, action_class, key, model)
      @store << model
      model_built(model)
      record_step(node, started, status: "built", cache_status: cache_status,
                                  cache_key: key, duration_ms: duration_ms)
      consume_refs(process.required_targets)
      puts "target #{node.id} (#{process.processor.name}.#{process.method.name}): #{model.kind}"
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
        consume_refs(output.required_targets)
        puts "artifact #{output.id}: #{model.path}"
      end
      @artifacts
    end

    # the cache statistics of this run: built / cached / uncacheable counts
    # plus the entries currently in the cache directory
    def cache_stats
      {
        "enabled" => @cache&.enabled? == true,
        "hits" => @cache_hits,
        "misses" => @cache_misses,
        "built" => @cache_built,
        "uncacheable" => @cache_uncacheable,
        "invalid" => @cache_invalid + (@cache&.invalid_reads || 0),
        "entries" => cache_entry_count,
      }
    end

    # the content-addressed key of every node of +dag+ (a pure computation
    # over the dag's sources and steps: no action runs). The staged build
    # reads it to warm-skip members whose leaf target is already cached
    # under the current toolchain.
    def keys(dag)
      compute_keys(dag)
      @node_keys.dup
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

    # the key of a target on demand, computing its inputs' keys first: the
    # pre-run lazy-skip probe may visit targets before the dependency-order
    # run walk; the run loop recomputes every node's key once its inputs
    # have been built
    def ensure_key(dag, name)
      return @node_keys[name] if @node_keys.key?(name)

      node = dag.node(name)
      return nil if node.nil?

      if node.source?
        @node_keys[name] = source_key(node.target)
      else
        ref_list(node.process.required_targets).each do |ref|
          ensure_key(dag, ref.to_s)
        end
        @node_keys[name] = process_key(node)
      end
      @node_keys[name]
    end

    def node_key(node)
      node.source? ? source_key(node.target) : process_key(node)
    end

    # the engine identity every process key carries: the runner version,
    # the cache schema and the processor/model catalogues (so a catalogue
    # edit invalidates every produced target)
    def engine_key
      @engine_key ||= GraphCanonical.digest(
        "engine" => VERSION,
        "catalogue" => GraphCanonical.path_sha256(@resolver.catalogue_path),
        "kinds" => GraphCanonical.path_sha256(@resolver.kinds_path),
      )
    end

    # a data source's key: its kind, declared location, config attributes,
    # aliases and the content digest of the file/directory it points at
    # (AsciiDoc sources include their local include tree; YAML rendering
    # configurations include their resolved profile pins and stylesheet
    # checksums)
    def source_key(target)
      input = target.input
      path = input ? source_path(input) : nil
      content_digest, profiles = source_content_and_profiles(path, target.kind, input)
      GraphCanonical.digest(
        "cache" => GraphCache::SCHEMA_VERSION,
        "engine" => VERSION,
        "kind" => target.kind.to_s,
        "file" => input&.file,
        "root" => input&.root,
        "attributes" => GraphCanonical.value(input&.attributes || {}),
        "aliases" => Array(input&.aliases).map(&:to_s),
        "attach_to" => input&.attach_to,
        "content" => content_digest,
        "profiles" => profiles,
      )
    end

    # read a plain yaml source once for both its content digest and its
    # profile pins; other sources use the generic digest path
    def source_content_and_profiles(path, kind, input)
      if plain_yaml_source?(path, kind, input)
        bytes = File.binread(path)
        digest = Digest::SHA256.hexdigest(bytes)
        [digest, GraphLock.profile_pins_text(bytes, path)]
      else
        [source_content_digest(path, kind), source_profile_pins(input, path)]
      end
    rescue SystemCallError
      [source_content_digest(path, kind), source_profile_pins(input, path)]
    end

    def plain_yaml_source?(path, kind, input)
      !input.nil? && input.kind.to_s == "file:yaml" && !path.nil? &&
        File.file?(path) && !adoc_source?(kind, path)
    end

    def source_content_digest(path, kind)
      GraphSourceDigest.digest(path, adoc: adoc_source?(kind, path))
    end

    def adoc_source?(kind, path)
      kind.to_s.include?("metanorma+adoc") ||
        GraphSourceDigest::ADOC_EXTENSIONS.include?(File.extname(path.to_s).downcase)
    end

    def source_profile_pins(input, path)
      return [] unless input && path && File.file?(path)
      return [] unless input.kind.to_s == "file:yaml"

      GraphLock.profile_pins(path)
    rescue StandardError
      []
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
      data = {
        "cache" => GraphCache::SCHEMA_VERSION,
        "engine" => engine_key,
        "kind" => node.kind.to_s,
        "step" => process.id.to_s,
        "processor" => process.processor.name.to_s,
        "method" => process.method.name.to_s,
        "args" => GraphCanonical.value(process.args),
        "output" => process.output.to_s,
        "inputs" => inputs,
      }
      variant = variant_key(process)
      data["variant"] = GraphCanonical.value(variant) unless variant.nil?
      content = input_digest_key(process)
      data["input_content"] = GraphCanonical.value(content) unless content.nil?
      GraphCanonical.digest(data)
    end

    # the action's build-invocation cache variant: nil for the default key;
    # a sliced site build carries its [index, total] slice so a shard's
    # output never aliases the full site's cache entry (#70)
    def variant_key(process)
      action = process.method.action
      action ? action.cache_variant(@workspace) : nil
    end

    # the content digest material the action declares for its input
    # targets' output files: a site rendered from leaf outputs folds the
    # leaf output digests into its key, so replacing a leaf's outputs (or
    # its cache entry) invalidates the site render (#131)
    def input_digest_key(process)
      action = process.method.action
      action ? action.cache_input_digest(@workspace, process) : nil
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
        consume_refs(node.process.required_targets)
      else
        build_source_node(node, started)
      end
    rescue StandardError => e
      record_failed_step(node, started, e)
      raise
    end

    # --- last-consumer eviction ------------------------------------------

    def live_retention?
      retain == :live
    end

    # precompute how many consumers reference each target: every DAG node's
    # input ports plus every artifact output's input ports (consumed in
    # write_artifacts)
    def prepare_consumers(dag)
      @remaining_consumers = {}
      return unless live_retention?

      dag.each do |node|
        process = node.process
        next unless process

        count_refs(process.required_targets)
      end
      @resolver.outputs.each { |output| count_refs(output.required_targets) }
    end

    def count_refs(refs)
      refs.each do |ref|
        name = ref.to_s
        @remaining_consumers[name] = @remaining_consumers.fetch(name, 0) + 1
      end
    end

    # decrement the consumer counts of a consumed node's inputs and evict
    # any model whose remaining count reaches zero
    def consume_refs(refs)
      return unless live_retention?

      refs.each do |ref|
        name = ref.to_s
        remaining = @remaining_consumers[name]
        next if remaining.nil?

        remaining -= 1
        if remaining <= 0
          @remaining_consumers.delete(name)
          @store.delete(name) unless retain_target?(name)
        else
          @remaining_consumers[name] = remaining
        end
      end
    end

    def retain_target?(name)
      @retain_targets[name.to_s] == true
    end

    def model_built(model)
      @on_build&.call(model)
    end

    # Lazy cache reads (#36): when a node's model is already cached and no
    # output, requested leaf or cache-miss consumer needs it, its entry JSON
    # is never decoded; only the compact cache index metadata is read. The
    # DAG walk starts from the targets the run must produce (artifact output
    # inputs and zero-consumer leaves) and stops descending at a cache hit
    # (a cached node's inputs are not needed).
    def lazy_cache_skips(dag)
      return {} unless live_retention? && @cache&.enabled?

      cache_hit = lambda do |node|
        return false unless node.process

        key = ensure_key(dag, node.id.to_s)
        return false if key.nil?

        meta = @cache.read_meta(key)
        return false unless meta
        return false unless node.kind.nil? ||
                            meta["kind"].to_s == node.kind.to_s

        true
      end

      seed = {}
      add_seed = lambda do |name|
        name = name.to_s
        seed[name] = true unless seed[name]
      end
      @resolver.outputs.each do |output|
        output.required_targets.each { |ref| add_seed.call(ref) }
      end
      @retain_targets.each_key { |name| add_seed.call(name) }
      consumed = {}
      dag.each do |node|
        next unless node.process

        node.process.required_targets.each { |ref| consumed[ref.to_s] = true }
      end
      dag.each do |node|
        name = node.id.to_s
        add_seed.call(name) unless consumed[name]
      end
      # when every process node is already required by an output, retain
      # target or as an unconsumed leaf, no node can be lazily skipped
      return {} if dag.all? do |node|
        node.process.nil? || seed[node.id.to_s]
      end

      needed = seed.dup
      queue = seed.keys
      add = lambda do |name|
        name = name.to_s
        return if needed[name]

        needed[name] = true
        queue << name
      end
      until queue.empty?
        name = queue.shift
        node = dag.node(name)
        next if node.nil? || node.process.nil? || cache_hit.call(node)
        # a process-isolated step materializes its inputs inside its own
        # child process: the build process does not need them, so a
        # cached input is skipped (not decoded) instead of being pulled in
        next if isolated_process_node?(node)

        node.process.required_targets.each { |ref| add.call(ref) }
      end

      skips = {}
      dag.each do |node|
        next unless node.process

        name = node.id.to_s
        next if needed[name]

        skips[name] = true if cache_hit.call(node)
      end
      skips
    end

    # record a cache hit whose model no downstream node needs: no entry
    # JSON decode, no store entry, just the cached step and the consumer
    # count release
    def skip_cached_node(node)
      process = node.process
      key = @node_keys[node.id]
      @cache_hits += 1
      consume_refs(process.required_targets)
      record_step(node, GraphMetrics.now, status: "cached",
                  cache_status: "hit", cache_key: key)
      puts "target #{node.id} (#{process.processor.name}.#{process.method.name}): #{node.kind} [cached]"
    end

    def build_process_node(node, started)
      process = node.process
      action_class = action_for(process)
      key = @node_keys[node.id]
      cached = read_cached(node, key)
      if cached
        apply_target_aliases(cached, node.target)
        @cache_hits += 1
        @store << cached
        model_built(cached)
        record_step(node, started, status: "cached", cache_status: "hit",
                                    cache_key: key)
        puts "target #{node.id} (#{process.processor.name}.#{process.method.name}): #{cached.kind} [cached]"
        return
      end

      if isolated_process_action?(action_class)
        isolated = build_process_isolated(node, action_class, key)
        if isolated
          model, memory_kb = isolated
          apply_target_aliases(model, node.target)
          @cache_misses += 1
          @cache_built += 1
          @store << model
          model_built(model)
          record_step(node, started, status: "built", cache_status: "miss",
                                      cache_key: key, memory_kb: memory_kb)
          puts "target #{node.id} (#{process.processor.name}.#{process.method.name}): #{model.kind}"
          return
        end
      end

      model = StagedFigures.track(@workspace, node.id.to_s) do
        action_class.new(process, port_values(process), workspace).call
      end
      apply_target_aliases(model, node.target)
      @cache_built += 1
      cache_status = store_in_cache(node, action_class, key, model)
      @store << model
      model_built(model)
      record_step(node, started, status: "built", cache_status: cache_status,
                                  cache_key: key)
      puts "target #{node.id} (#{process.processor.name}.#{process.method.name}): #{model.kind}"
    end

    # --- process-isolated steps ------------------------------------------

    # whether the node's action declares `process_isolated true`
    def isolated_process_node?(node)
      process = node.process
      return false if process.nil?

      action_class = process.method.action
      action_class ? isolated_process_action?(action_class) : false
    rescue StandardError
      false
    end

    def isolated_process_action?(action_class)
      action_class.respond_to?(:process_isolated) && action_class.process_isolated
    end

    # Build a process-isolated target in a forked child: the child
    # materializes the target's inputs (the ones the build process still
    # holds, from the store; the rest reloaded from the cache or resolved
    # from their sources), runs the action, applies the target aliases,
    # stores the model in the shared cache and exits with its heap. The
    # parent adopts the cache entry the child wrote and reads the model
    # back, so the input models' heap never becomes resident in the build
    # process. Returns [model, memory_kb], or nil when the platform cannot
    # fork, the cache is unavailable, or the child could not store the
    # model (the caller then runs the action in-process).
    def build_process_isolated(node, action_class, key)
      return nil unless ProcessIsolation.forkable? && @cache&.enabled?

      FileUtils.mkdir_p(@workspace.work)
      dir = Dir.mktmpdir("mxg-isolated-", @workspace.work)
      result_path = File.join(dir, "result.json")
      status, result = ProcessIsolation.run_captured(dir, result_path) do |path|
        isolated_child(node, action_class, key, path)
      end
      raise_isolated_error(node, result) unless status.success?
      return nil unless result["cached"] == true

      @cache.reload_index
      model = read_cached(node, key)
      if model.nil?
        raise GraphExecutionError,
              "process-isolated target #{node.id}: the child stored no cache entry"
      end
      [model, result["memory_kb"]]
    rescue ProcessIsolation::Unavailable
      nil
    ensure
      FileUtils.remove_entry(dir) if dir && File.directory?(dir)
    end

    # The forked child of a process-isolated target: materialize the
    # inputs, run the action in this process's own heap, and store the
    # produced model in the shared cache for the parent to read back.
    def isolated_child(node, action_class, key, result_path)
      process = node.process
      materialize_isolated_inputs(process)
      model = StagedFigures.track(@workspace, node.id.to_s) do
        action_class.new(process, port_values(process), workspace).call
      end
      apply_target_aliases(model, node.target)
      stored = store_in_cache(node, action_class, key, model)
      @cache&.flush_index
      ProcessIsolation.write_result(
        result_path,
        "cached" => stored == "miss",
        "memory_kb" => GraphMetrics.peak_rss_kb,
      )
    end

    # Materialize the inputs of a process-isolated target in its child:
    # inputs the build process still holds in the store are reused, the
    # others are read back from the cache under their DAG keys (a cached
    # input the build process skipped decoding) or resolved from their
    # data sources.
    def materialize_isolated_inputs(process)
      process.required_targets.each do |ref|
        name = ref.to_s
        next if @store.key?(name)

        node = @dag&.node(name)
        if node.nil?
          raise GraphExecutionError, "target #{name.inspect} has not been built"
        end

        @store << isolated_input_model(node, name)
      end
    end

    def isolated_input_model(node, name)
      return source_model(node.target) if node.source?

      key = @node_keys[name]
      cached = key && read_cached(node, key)
      if cached.nil?
        raise GraphExecutionError, "target #{name.inspect} has not been built"
      end

      apply_target_aliases(cached, node.target)
      cached
    end

    # Re-raise the failure the isolated child recorded: its error class
    # when it is a known StandardError subclass, else GraphExecutionError.
    def raise_isolated_error(node, result)
      message = result["error_message"].to_s
      message = "process-isolated target #{node.id}: child failed" if message.empty?
      klass = isolated_error_class(result["error_class"].to_s)
      raise klass, message if klass

      raise GraphExecutionError, message
    end

    def isolated_error_class(name)
      return nil if name.empty?

      klass = Object.const_get(name)
      klass if klass.is_a?(Class) && klass <= StandardError
    rescue NameError
      nil
    end

    def read_cached(node, key)
      return nil unless @cache&.enabled?

      cached = @cache.read(key)
      return nil if cached.nil?
      return cached if node.kind.nil? || cached.kind.to_s == node.kind.to_s

      @cache_invalid += 1
      nil
    end

    def store_in_cache(node, action_class, key, model)
      unless @cache&.enabled?
        return "disabled"
      end

      @cache_misses += 1
      stored = @cache.write(key, model,
                            allow_content_omission: action_class.cache_content_omission)
      unless stored
        @cache_uncacheable += 1
        return "uncacheable"
      end
      "miss"
    end

    def build_source_node(node, started)
      model = source_model(node.target)
      @store << model
      model_built(model)
      record_step(node, started, status: "source", cache_status: "source",
                                  cache_key: @node_keys[node.id])
    end

    def record_step(node, started, status:, cache_key:, cache_status:,
                    duration_ms: nil, memory_kb: nil)
      process = node.process
      @steps << GraphStep.new(
        target: node.id, kind: node.kind, source: process.nil?,
        processor: process&.processor&.name, method: process&.method&.name,
        status: status, cache_status: cache_status,
        duration_ms: duration_ms || GraphMetrics.ms_since(started),
        cache_key: cache_key, memory_kb: memory_kb || step_memory_kb,
      )
    end

    def record_failed_step(node, started, error)
      process = node.process
      @steps << GraphStep.new(
        target: node.id, kind: node.kind, source: process.nil?,
        processor: process&.processor&.name, method: process&.method&.name,
        status: "failed", cache_status: "failed",
        duration_ms: GraphMetrics.ms_since(started),
        cache_key: @node_keys[node.id], memory_kb: step_memory_kb,
        error: error.message,
      )
    end

    # The memory recorded for a step: a fresh RSS sample at the step
    # boundary, or the new OS peak if the step drove the process to a new
    # high-water mark since the previous step.
    def step_memory_kb
      current = GraphMetrics.rss_kb
      peak = GraphMetrics.peak_rss_kb
      value = if peak && (@peak_rss_baseline.nil? || peak > @peak_rss_baseline)
                peak
              elsif current
                current
              else
                peak
              end
      @peak_rss_baseline = peak if peak
      value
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
