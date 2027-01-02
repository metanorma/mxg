# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"

module NextGraph
  # The memory-bounded staged collection build (metanorma/mxg#70) — the mxg
  # counterpart of Suma's StagedCollectionBuilder:
  #
  #   1. every collection member's document renders in its OWN child
  #      process, writing its targets into the shared content-addressed
  #      target cache (GraphCache) — each process exit hands its heap back
  #      to the OS, so the peak memory stays bounded by one member instead
  #      of accumulating across the collection;
  #   2. members render in batches over a worker pool: the concurrent peak
  #      is workers x one batch;
  #   3. members whose leaf target is already in the cache under the
  #      current toolchain (the cache key carries the engine version, the
  #      processor/model catalogue digests, the step, its args and its
  #      input keys — a restored store from another toolchain or another
  #      source text misses by construction) are warm-skipped: no child is
  #      spawned for them;
  #   4. `shard: [index, total]` stages one LPT-balanced bin of the members
  #      (members sorted heaviest source document first, each dealt onto
  #      the lightest bin) and skips reinflation, so disjoint shards render
  #      concurrently into the shared cache;
  #   5. `isolate: SLUG` stages the single member whose id or target
  #      contains the slug, and `exclude: [SLUG, ...]` drops those members
  #      from a shard's bin: a mega-member gets a build run of its own;
  #   6. the reinflate pass (Build#run, after the staging) renders the
  #      requested collection targets over the warm cache: every member's
  #      compile is a cache hit and only the collection graph and the site
  #      assembly run.
  class StagedBuild
    # Members rendered per child process: one Metanorma boot amortised over
    # a batch of small members keeps the boot cost under a few percent.
    DEFAULT_BATCH_SIZE = 25

    WORKER_BOOT = 'require "next_graph"; NextGraph::StagedBuild::Worker.run'

    # One collection member: the descriptor id, the leaf targets whose
    # renders are the member's staged unit (the expansion's `html` output
    # first, then any schema-set leaf targets the collection graph or site
    # consumes), and its source document size — the render-time proxy LPT
    # bin packing weighs the shards by.
    Member = Struct.new(:id, :target, :weight, :targets, keyword_init: true) do
      def leaf_targets
        Array(targets).empty? ? [target] : Array(targets)
      end
    end

    attr_reader :workers, :batch_size, :shard, :isolate, :exclude,
                :reinflate_shard, :staged_steps

    def initialize(workers: 1, batch_size: nil, shard: nil, isolate: nil,
                   exclude: nil, reinflate_shard: nil)
      @workers = [workers.to_i, 1].max
      @batch_size = [(batch_size || DEFAULT_BATCH_SIZE).to_i, 1].max
      @shard = parse_ratio(shard, "--staged-shard")
      @isolate = blank_to_nil(isolate)
      @exclude = parse_excludes(exclude)
      @reinflate_shard = parse_ratio(reinflate_shard, "--staged-reinflate-shard")
      validate_selection_flags!
      @staged_steps = []
    end

    # a shard or isolate leg stages its slice and leaves reinflation (the
    # site assembly over the warm store) to the reinflate leg
    def skip_reinflate?
      !@shard.nil? || !@isolate.nil?
    end

    # The reinflate slice of this build (#70): when --staged-reinflate-shard
    # INDEX/TOTAL is given, the slice identity and the member ids of
    # balanced_bins(members, total)[index] — the same deterministic LPT bin
    # selection the staged shards use, so disjoint slices union to the whole
    # collection whatever the member order. nil for a full reinflate.
    def reinflate_slice
      return nil if @reinflate_shard.nil?

      index, total = @reinflate_shard
      slice = @members ? balanced_bins(@members, total)[index] : []
      { "index" => index, "total" => total,
        "members" => slice.map(&:id) }
    end

    # Stage the selected members into the shared cache: warm members are
    # skipped, cold members render in child processes (batched over the
    # worker pool). Returns the staged Member rows.
    def stage(resolver:, workspace:, config_paths:, dag:, cache_enabled: true,
              out: $stdout)
      all = members(resolver, workspace, dag)
      if all.empty?
        raise GraphConfigError.new(
          "staged build: the requested targets have no collection members " \
          "(no metanorma collection-site or collection-graph step in the plan)",
          code: "mxg:staged/no-members",
        )
      end
      @members = all

      selected = selection(all)
      cache = GraphCache.new(workspace.cache_dir, enabled: cache_enabled)
      out.puts shard_log(selected.size, all.size, cache.dir)
      dag_keys = keys_for(resolver, workspace, cache, dag)
      pending = warm_skip(selected, resolver, workspace, cache, dag, dag_keys, out)
      begin
        render_batches(pending, workspace: workspace,
                                 config_paths: config_paths,
                                 cache_enabled: cache_enabled, out: out)
      ensure
        # the children's staged figure copies are snapshotted beside their
        # targets' outputs; a later compile restores them from there, so
        # this leg consumes its manifest as soon as its renders finish (#131)
        StagedFigures.cleanup(StagedFigures.manifest_path(workspace))
      end
      selected
    end

    # The staged slice of the members: an isolate selection wins over a
    # modulo shard when both are given; exclusions belong to the shard legs
    # (the isolate leg IS the excluded member's home).
    def selection(members)
      return isolate_members(members) if @isolate
      return members unless @shard

      balanced_bins(members, @shard[1])[@shard[0]].reject do |member|
        @exclude.any? { |slug| slug_match?(member, slug) }
      end
    end

    # Longest-processing-time bin packing over source sizes: members
    # sorted heaviest-first are dealt onto the lightest bin, so
    # mega-members spread instead of clustering; bins stay disjoint and
    # cover every member, and each bin keeps the collection order.
    def balanced_bins(members, total)
      totals = Array.new(total, 0)
      bins = Array.new(total) { [] }
      heaviest_first(members).each do |index|
        bin = (0...total).min_by { |b| [totals[b], b] }
        bins[bin] << index
        totals[bin] += members[index].weight.to_i
      end
      bins.map { |indices| indices.sort.map { |i| members[i] } }
    end

    # The collection members of the requested DAG, in collection order: the
    # leaf targets of the collection-site (or collection-graph) step's html
    # (or documents) port, plus the schema-set leaf targets (compiled schema
    # documents and plain schema sets) it consumes, grouped back to their
    # expansion member id and weighed by the member's source size.
    def members(resolver, workspace, dag)
      grouped = leaf_targets(dag).each_with_object({}) do |target, map|
        id = member_id_for(resolver, target)
        (map[id] ||= []) << target
      end
      grouped.map do |id, targets|
        Member.new(id: id, target: targets.first, targets: targets,
                   weight: member_weight(resolver, workspace, id))
      end
    end

    private

    # --- options ---------------------------------------------------------

    def blank_to_nil(value)
      text = value.to_s.strip
      text.empty? ? nil : text
    end

    def parse_ratio(value, flag)
      return nil if value.nil?

      text = value.to_s.strip
      return nil if text.empty?

      index, total = text.split("/", 2).map { |part| Integer(part, 10) }
      unless total && total >= 1 && index >= 0 && index < total
        raise GraphConfigError.new(
          "#{flag} expects INDEX/TOTAL with INDEX < TOTAL, got #{value.inspect}",
          code: "mxg:staged/selection",
        )
      end
      [index, total]
    rescue ArgumentError, TypeError
      raise GraphConfigError.new(
        "#{flag} expects INDEX/TOTAL with INDEX < TOTAL, got #{value.inspect}",
        code: "mxg:staged/selection",
      )
    end

    def parse_excludes(value)
      slugs = Array(value).flat_map { |item| item.to_s.split(",") }
                         .map(&:strip).reject(&:empty?)
      return [] if slugs.empty? && blank_to_nil(value).nil?

      if slugs.empty?
        raise GraphConfigError.new(
          "--staged-shard-exclude expects at least one slug, got #{value.inspect}",
          code: "mxg:staged/selection",
        )
      end
      slugs
    end

    def validate_selection_flags!
      if @isolate && @exclude.any?
        raise GraphConfigError.new(
          "--staged-shard-isolate and --staged-shard-exclude are " \
          "alternatives; one leg isolates the member, the others exclude it",
          code: "mxg:staged/selection",
        )
      end
      return if @isolate || @exclude.empty?
      return if @shard

      raise GraphConfigError.new(
        "--staged-shard-exclude requires --staged-shard: the member is " \
        "dropped from the shard's bin, not from the collection",
        code: "mxg:staged/selection",
      )
    end

    # --- selection -------------------------------------------------------

    def isolate_members(members)
      matched = members.select { |member| slug_match?(member, @isolate) }
      return matched unless matched.empty?

      raise GraphConfigError.new(
        "--staged-shard-isolate matched no member for #{@isolate.inspect}",
        code: "mxg:staged/selection",
      )
    end

    def slug_match?(member, slug)
      member.id.to_s.include?(slug) || member.target.to_s.include?(slug)
    end

    def heaviest_first(members)
      members.each_index.sort_by do |index|
        [-members[index].weight.to_i, index]
      end
    end

    def shard_log(staged_count, total_count, store_dir)
      line = "[staged] #{total_count} members; workers: #{@workers}; " \
             "batch size: #{@batch_size}; store: #{store_dir}"
      if @isolate
        return "#{line}; isolate #{@isolate.inspect}: staging " \
               "#{staged_count}, skipping reinflate"
      end
      return line unless @shard

      excluded = @exclude.any? ? "; excluded #{@exclude.inspect}" : ""
      "#{line}; shard #{@shard[0]}/#{@shard[1]}: staging #{staged_count}, " \
        "skipping reinflate#{excluded}"
    end

    # --- members ---------------------------------------------------------

    # the member leaf targets: the html port of the collection-site (or
    # collection-pdf) step, else the documents port of the collection-graph
    # step, then the schema-set leaf targets those steps consume (compiled
    # schema documents, plain schema sets) — each member's staged unit
    # renders its document and its schema sets together
    def leaf_targets(dag)
      process = dag.processes.find { |p| site_process?(p) } ||
                dag.processes.find { |p| graph_process?(p) }
      return [] unless process

      port = site_process?(process) ? "html" : "documents"
      targets = Array(process.input[port]).map(&:to_s).reject(&:empty?)
      (targets + schema_set_targets(dag)).uniq
    end

    SCHEMA_SET_PORTS = %w[schema_sets schema_html schema_documents plain_schemas].freeze

    # the schema-set leaf targets the collection graph/site steps read: the
    # compiled schema documents (metanorma:html-set@1) and the plain schema
    # sets (express:plain-schema-set@1)
    def schema_set_targets(dag)
      dag.processes.select { |p| site_process?(p) || graph_process?(p) }.flat_map do |process|
        SCHEMA_SET_PORTS.flat_map do |port|
          Array(process.input[port]).map(&:to_s)
        end
      end.reject(&:empty?).uniq
    end

    def site_process?(process)
      process.processor.name.to_s == "metanorma" &&
        %w[collection-site collection-pdf].include?(process.method.name.to_s)
    end

    def graph_process?(process)
      process.processor.name.to_s == "metanorma" &&
        process.method.name.to_s == "collection-graph"
    end

    # a leaf target is qualified <expansion>/<member>/<local target>; the
    # member id is the configured member whose prefix matches
    def member_id_for(resolver, target)
      resolver.expansions.each do |expansion|
        prefix = "#{expansion.id}/"
        next unless target.start_with?(prefix)

        rest = target.delete_prefix(prefix)
        match = Array(expansion.members).map(&:to_s)
                                        .find { |member| rest.start_with?("#{member}/") }
        return match if match
      end
      target.split("/")[1] || target
    end

    # the member's compiled source size proxies its render time; an absent
    # or unreadable source weighs nothing and rides the collection order.
    # A schema-set member with no document source weighs its schema manifest.
    def member_weight(resolver, workspace, member_id)
      %w[document schemas].each do |source|
        input = resolver.input("#{member_id}/#{source}")
        next unless input&.file

        path = workspace.resolve_data_path(input.file, input.base_dir,
                                           input.config_dir)
        return File.size(path)
      end
      0
    rescue StandardError
      0
    end

    # --- warm store ------------------------------------------------------

    # the content-addressed key of every node of the requested DAG (a pure
    # computation: source digests and step keys, no action runs)
    def keys_for(resolver, workspace, cache, dag)
      GraphExecutor.new(resolver, workspace, cache: cache).keys(dag)
    end

    # The warm-skip query: a member whose leaf target keys all read back a
    # valid cache entry of the target's kind is restored from the store;
    # every other member renders (the cached leaves inside it are cache
    # hits in the worker). The key carries the engine/catalogue toolchain
    # digest and the input digests, so a restored store from another
    # toolchain or other sources cannot masquerade as warm.
    def warm_skip(selected, resolver, workspace, cache, dag, dag_keys, out)
      selected.reject do |member|
        keys = member.leaf_targets.map do |target|
          member_key(member, target, resolver, workspace, cache, dag, dag_keys)
        end
        if keys.none?(&:nil?) &&
           member.leaf_targets.each_with_index.all? do |target, index|
             warm?(target, cache, dag, keys[index])
           end
          out.puts "[staged] #{member.id}: restored from store " \
                   "(key #{keys.first[0, 8]})"
          true
        else
          out.puts "[staged] #{member.id}: rendering"
          false
        end
      end
    end

    def member_key(_member, target, resolver, workspace, cache, _dag, dag_keys)
      return dag_keys[target] if dag_keys.key?(target)

      keys = GraphExecutor.new(resolver, workspace, cache: cache)
                          .keys(resolver.dag([target]))
      keys[target]
    end

    def warm?(target, cache, dag, key)
      return false if key.nil?

      cached = cache.read(key)
      return false if cached.nil?

      node = dag.node(target)
      return true if node.nil? || node.kind.nil?

      cached.kind.to_s == node.kind.to_s
    end

    # --- staging workers -------------------------------------------------

    # Batch the unstaged members and run one-batch child processes
    # concurrently: each child builds its batch's leaf targets into the
    # shared cache and exits (handing its heap back to the OS), so the
    # concurrent peak is workers x one batch.
    def render_batches(pending, workspace:, config_paths:,
                       cache_enabled:, out:)
      @staged_steps = []
      return if pending.empty?

      batches = pending.each_slice(@batch_size).to_a
      out.puts "[staged] #{batches.size} batches over #{@workers} workers"
      dir = create_leg_stage_dir(workspace)
      begin
        files = write_batch_files(batches, dir, workspace, config_paths,
                                  cache_enabled)
        run_workers(files, out)
        collect_steps(files)
      ensure
        FileUtils.rm_rf(dir) if dir
      end
    end

    # Each leg gets its own directory under build/staged so concurrent legs
    # sharing one out-root never overwrite each other's batch descriptors or
    # result files (#134). The leg id names the selection and the process;
    # a suffix disambiguates two legs of the same selection in one process.
    def create_leg_stage_dir(workspace)
      root = File.join(workspace.work, "staged")
      FileUtils.mkdir_p(root)
      base = File.join(root, leg_stage_id)
      candidate = base
      suffix = 0
      loop do
        begin
          Dir.mkdir(candidate)
          return candidate
        rescue Errno::EEXIST
          suffix += 1
          candidate = "#{base}-#{suffix}"
        end
      end
    end

    def leg_stage_id
      parts = []
      if @isolate
        parts << "isolate-#{safe_slug(@isolate)}"
      elsif @shard
        parts << "shard-#{@shard[0]}-of-#{@shard[1]}"
        unless @exclude.empty?
          parts << "exclude-#{@exclude.map { |slug| safe_slug(slug) }.join('_')}"
        end
      else
        parts << "full"
      end
      if @reinflate_shard
        parts << "reinflate-#{@reinflate_shard[0]}-of-#{@reinflate_shard[1]}"
      end
      parts << "pid-#{Process.pid}"
      parts.join("-")
    end

    def safe_slug(value)
      value.to_s.gsub(/[^A-Za-z0-9._-]+/, "_")
    end

    def write_batch_files(batches, dir, workspace, config_paths, cache_enabled)
      batches.each_with_index.map do |slice, index|
        path = File.join(dir, "batch-#{index}.json")
        result = File.join(dir, "batch-#{index}.result.json")
        File.write(path, JSON.pretty_generate(
          "config_paths" => config_paths,
          "out_root" => workspace.out_root,
          "targets" => slice.flat_map(&:leaf_targets),
          "cache" => cache_enabled,
        ))
        [path, result]
      end
    end

    # Supervise the batch children: keep up to @workers alive while any
    # batch is pending, reap as children exit, and fail on any child's
    # nonzero exit.
    def run_workers(files, out)
      pending = files.dup
      live = {}
      failures = []
      until pending.empty? && live.empty?
        while !pending.empty? && live.size < @workers
          files_path, result_path = pending.shift
          live[spawn_worker(files_path, result_path)] = files_path
        end
        pid, status = Process.wait2
        failed = live.delete(pid)
        failures << File.basename(failed.to_s) unless status.success?
      end
      return if failures.empty?

      out.puts "[staged] failed batches: #{failures.join(', ')}"
      raise GraphExecutionError.new(
        "[staged] #{failures.size} batch render(s) failed; " \
        "see the worker output above",
        code: "mxg:staged/worker-failed",
      )
    end

    def spawn_worker(batch_path, result_path)
      Process.spawn(RbConfig.ruby, "-I#{lib_dir}", "-e", WORKER_BOOT,
                    batch_path, result_path)
    end

    def lib_dir
      File.expand_path("..", __dir__)
    end

    # the child's step records (real compile timing and memory per step)
    # stand in for the parent's cache-hit rows in the build report
    def collect_steps(files)
      files.each do |_, result_path|
        next unless File.file?(result_path)

        data = JSON.parse(File.read(result_path))
        Array(data["steps"]).each do |step|
          @staged_steps << GraphStep.new(
            target: step["target"], kind: step["kind"],
            source: step["source"] == true, status: step["status"],
            processor: step["processor"], method: step["method"],
            duration_ms: step["duration_ms"], cache_key: step["cache_key"],
            memory_kb: step["memory_kb"], error: step["error"],
            cache_status: step["cache_status"],
          )
        end
      end
    end

    # Child-process entry: renders one batch of member leaf targets into
    # the shared content-addressed cache. Only the executor runs — the
    # parent owns the build report, lineage, lock and artifact writes, so
    # concurrent workers never race on them.
    class Worker
      def self.run(argv = ARGV)
        new(argv).run
      end

      def initialize(argv)
        @batch_path, @result_path = argv
      end

      def run
        # relaton's LutaML models must load before lutaml/model is first
        # used by the config loader (see build.rb): without it the Relaton
        # contributor mapping is incomplete when the compile renders a
        # reference; moxml's empty-`at` fallback runs on every build that
        # parses through the metanorma stack
        require "relaton"
        require_relative "moxml_leptris_at_xpath"
        batch = JSON.parse(File.read(@batch_path))
        executor = executor_for(batch)
        GraphMetrics.refresh_rss!
        executor.run(executor.resolver.dag(batch.fetch("targets")))
        File.write(@result_path, JSON.pretty_generate(
          "steps" => executor.steps.map(&:report),
        ))
      end

      private

      def executor_for(batch)
        config_paths = batch.fetch("config_paths")
        resolver = GraphResolver.new(config_paths)
        sample = File.dirname(File.expand_path(config_paths.first))
        source_root = File.expand_path(resolver.source_root || sample, sample)
        workspace = GraphWorkspace.new(sample: sample, source_root: source_root,
                                       out_root: batch.fetch("out_root"))
        cache = GraphCache.new(workspace.cache_dir,
                               enabled: batch.fetch("cache", true))
        # the worker only reads executor.steps after the run: last-consumer
        # eviction keeps the child's peak bounded to the live member
        GraphExecutor.new(resolver, workspace, cache: cache, retain: :live)
      end
    end
  end
end
