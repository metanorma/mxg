# frozen_string_literal: true

# relaton's LutaML models must load before lutaml/model is first used by
# the config loader; otherwise Relaton's contributor model mapping is
# incomplete during later rendering.
require "relaton"
# moxml's empty-`at` Ruby fallback (see the file) runs on every build
# that parses through the metanorma stack.
require_relative "moxml_leptris_at_xpath"
require "json"
require "psych"
require "date"

module NextGraph
  # Build — the reference runner: validates the graph, resolves the
  # requested outputs to the GraphDag, runs the DAG through the
  # GraphExecutor (which keeps every built target in its GraphStore and
  # caches content-addressed targets), links the needs × provides join over
  # the built model graph (GraphLinker → GraphResolution), writes the
  # artifacts (the outputs, each a process instance over a processor method
  # — `files.write`), optionally runs the cross-artifact parity harness,
  # emits lineage records and the lock file, collects stale outputs and
  # writes the build report.
  #
  # The work files stay under <sample>/build/: one directory per produced
  # target (build/targets/<target-name>/), the build report
  # (build/report.json), the cache (build/cache/), the lineage records
  # (build/lineage/<output>.json), the lock file (build/lock.json) and the
  # stale-output registry (build/registry.json). The artifacts go to
  # <out-root>/<destination>/ (the destination arg of the output).
  class Build
    attr_reader :resolver, :workspace, :executor, :model_graph, :resolution,
                :diagnostic_report, :build_report, :artifacts, :lineage_records,
                :diagnostics, :strict, :config_paths, :projection_plan,
                :projection_results, :projection_cache, :retain, :history,
                :build_options, :incremental_plan, :provenance_manifest,
                :selection, :budget, :budget_evaluation, :profile,
                :diagnostic_evaluation, :exit_code, :suppression

    def initialize(config_paths, out_root: nil, targets: nil, cache: true,
                   strict: nil, lock: nil, parity: false, lockfile: nil,
                   staged: nil, retain: :live,
                   compile: true, ext: nil, schemas_all_path: nil,
                   no_valid: false, unresolved_eref_markers: false,
                   jobs: nil, incremental: false, state_file: nil,
                   provenance: nil, sign: nil, sign_key: nil,
                   budget: nil, options: nil, execution_profile: nil,
                   diagnostic_overrides: nil)
      @config_paths = Array(config_paths).map { |path| File.expand_path(path) }
      @staged = staged
      @staged_steps = []
      @staged_members = nil
      @sample = File.dirname(@config_paths.first)
      @out_root = out_root ? File.expand_path(out_root) : @sample
      @targets = targets
      @build_options = options || BuildOptions.new(
        compile: compile, ext: ext, schemas_all_path: schemas_all_path,
        no_valid: no_valid,
        unresolved_eref_markers: unresolved_eref_markers,
        jobs: jobs, incremental: incremental, state_file: state_file,
        provenance: provenance, sign: sign, sign_key: sign_key,
      )
      @incremental_plan = nil
      @provenance_manifest = nil
      policy = (retain || :live).to_sym
      unless %i[all live].include?(policy)
        raise ArgumentError,
              "unknown retain policy #{retain.inspect} (expected :all or :live)"
      end
      @retain = policy
      @history = nil
      @resolver = GraphResolver.for(@config_paths)
      source_root = File.expand_path(@resolver.source_root || @sample, @sample)
      @workspace = GraphWorkspace.new(sample: @sample, source_root: source_root,
                                      out_root: @out_root)
      @workspace.build_options = @build_options
      @executor = GraphExecutor.new(@resolver, @workspace, retain: @retain)
      @projection_plan = Projection::Plan.new(resolver: @resolver,
                                               workspace: @workspace)
      @projection_results = []
      @cache_enabled = cache != false
      @projection_cache = Projection::ResultCache.new(
        File.join(@workspace.cache_dir, "projections"),
        enabled: @cache_enabled,
      )
      @strict = strict.nil? ? @resolver.strict? : strict == true
      @lock_option = lock
      @lockfile = lockfile
      @parity_enabled = parity == true
      @diagnostics = []
      @artifacts = []
      @lineage_records = {}
      @emission_records = {}
      @selection = nil
      @budget = load_budget(budget)
      @budget_evaluation = nil
      @diagnostic_overrides = diagnostic_overrides || {}
      @profile_name_option = execution_profile
      @profile = resolve_profile(@profile_name_option)
      @suppression = load_suppression
      @workspace.execution_profile = @profile
      @workspace.suppression_config = @suppression
      @diagnostic_evaluation = nil
      @exit_code = 0
    end

    # Resolve the execution profile: built-in < project diagnostics block
    # < CLI overrides. strict: true (CLI --strict or config strict:) is
    # equivalent to the strict profile.
    def resolve_profile(name = nil)
      ExecutionProfile.resolve(
        name: name || @resolver.execution_profile,
        config: @resolver.diagnostics_config,
        cli: @diagnostic_overrides,
        strict: @strict == true ? true : nil,
      )
    end

    def load_suppression
      value = @profile.suppression
      value = @diagnostic_overrides[:suppression] ||
              @diagnostic_overrides["suppression"] if value.to_s.empty?
      return nil if value.nil? || value.to_s.empty?

      path = File.expand_path(value.to_s, @sample)
      raise GraphConfigError, "diagnostics suppression file not found: #{path}" unless File.file?(path)

      DiagnosticSuppression.from_file(path)
    end

    def evaluate_diagnostics(diagnostics = @diagnostics)
      DiagnosticPolicy.evaluate(@profile, diagnostics,
                                suppression: @suppression)
    end

    def strict?
      @strict
    end

    def all_diagnostics
      @diagnostics
    end

    # the budget policy may be a GraphBudget value or a YAML path
    def load_budget(budget)
      return nil if budget.nil?
      return budget if budget.is_a?(GraphBudget)

      GraphBudget.load(budget.to_s)
    end

    def run(check_only: false)
      started = GraphMetrics.now
      GraphMetrics.refresh_rss!
      validator = GraphValidator.new(@resolver,
                                     projection_plan: @projection_plan)
      @diagnostics = validator.diagnostics.dup
      fail_before_run(validator, started) unless validation_passes?(validator)

      run_preflight!(started)

      puts "validate: ok (#{@resolver.processes.size} steps, #{@resolver.targets.size} targets)"
      dag = @resolver.dag(@targets)
      @selection = GraphSelection.build(resolver: @resolver, dag: dag,
                                         targets: @targets)
      puts "plan: #{dag.processes.map(&:output).join(' -> ')}"
      return if check_only

      # the LutaML plugin's staged figure copies stay in place for the
      # build's later processes via its deferred-cleanup manifest and are
      # consumed when this build ends, however it ends (#131)
      StagedFigures.with_build(@workspace,
                               manifest: staged_figures_manifest) do
        run_with_cache(dag, started)
      end
    end

    private

    def run_with_cache(dag, started)
      cache = GraphCache.new(@workspace.cache_dir, enabled: @cache_enabled)
      @executor = executor_for(cache)
      prepare_incremental_plan if @build_options.incremental?
      if @staged
        stage_collection(dag)
        # a shard/isolate leg stages its slice and skips reinflation; the
        # reinflate leg (no shard/isolate) assembles the site over the warm
        # cache next, sliced to the reinflate shard when one was requested
        if @staged.skip_reinflate?
          finish(started)
          return
        end
        @workspace.reinflate_slice = @staged.reinflate_slice
      end
      run_resolved(dag)
      # a reinflate shard writes only its slice of the site into a shared
      # destination over the shared warm store: its report carries the
      # slice's step diagnostics and leaves the shared post-run readers
      # (the whole-graph link join, projection evaluation, lineage,
      # emission/projection sidecars, parity, lock, stale-output GC) to
      # the full build, so parallel shards never race on them (#70)
      unless reinflate_slice
        link_records(started)
        evaluate_projections(started)
      end
      if reinflate_slice
        write_artifacts(started)
        finish(started)
        return
      end
      write_emission_sidecars
      write_artifacts(started)
      canonicalize_artifacts
      run_parity
      write_lineage
      write_projection_sidecars
      gc_stale_outputs
      write_schemas_all
      @diagnostics.concat(handle_lock)

      finish(started)
      write_incremental_state
      write_provenance
    end

    # The staged-figures manifest of this build leg: the leg's own manifest
    # file under the work dir (parallel shard/isolate legs never share
    # one), or the manifest named by METANORMA_LUTAML_STAGED_FIGURES_MANIFEST
    # when the caller already set one (figures pre-staged for this build
    # are recorded there and consumed with the rest at the end).
    def staged_figures_manifest
      from_env = ENV.fetch(StagedFigures::ENV_VAR, nil).to_s
      return from_env unless from_env.empty?

      StagedFigures.leg_manifest_path(@workspace, staged_manifest_suffix)
    end

    # The manifest suffix of a partial staged leg: a render shard, an
    # isolate leg or a reinflate shard writes its own manifest beside its
    # report so concurrent legs over one store never consume each other's
    # recorded copies.
    def staged_manifest_suffix
      return nil unless @staged

      if @staged.shard
        "stage-shard-#{@staged.shard[0]}-of-#{@staged.shard[1]}"
      elsif @staged.isolate
        "stage-isolate-#{@staged.isolate.to_s.gsub(/[^A-Za-z0-9._-]+/, '_')}"
      elsif @staged.reinflate_shard
        index, total = @staged.reinflate_shard
        "reinflate-shard-#{index}-of-#{total}"
      end
    end

    # the staged reinflate slice of this run ({ "index", "total",
    # "members" }) or nil for a full build
    def reinflate_slice
      @workspace.reinflate_slice
    end

    # The build report path: a staged leg that writes only part of the
    # collection (a reinflate shard, a render shard, an isolate leg) writes
    # its own report beside the canonical build/report.json so parallel
    # legs over one store never race on it
    def report_path
      suffix = report_suffix
      return @workspace.report_path if suffix.nil?

      File.join(File.dirname(@workspace.report_path), "report-#{suffix}.json")
    end

    # build/collection/diagnostics.json — per leg beside the leg's report
    def diagnostics_artifact_path
      suffix = report_suffix
      file = suffix ? "diagnostics-#{suffix}.json" : "diagnostics.json"
      File.join(@workspace.work, "collection", file)
    end

    # the file-name suffix of a partial staged leg: "shard-I-of-T" for a
    # reinflate slice, a render shard or an isolate leg; nil for a full
    # build
    def report_suffix
      slice = reinflate_slice
      return "shard-#{slice["index"]}-of-#{slice["total"]}" if slice
      return nil unless @staged

      if @staged.shard
        "shard-#{@staged.shard[0]}-of-#{@staged.shard[1]}"
      elsif @staged.isolate
        "isolate-#{@staged.isolate.to_s.gsub(/[^A-Za-z0-9._-]+/, "_")}"
      end
    end

    # the staged leg's selection recorded in its report: the shard bin
    # (with exclusions) or the isolated member, with the staged member ids
    def staged_report
      return nil unless @staged

      members = Array(@staged_members).map(&:id)
      if @staged.shard
        { "shard" => { "index" => @staged.shard[0],
                       "total" => @staged.shard[1],
                       "exclude" => @staged.exclude },
          "members" => members }
      elsif @staged.isolate
        { "isolate" => @staged.isolate, "members" => members }
      end
    end

    # the executor for this run: retain: :live keeps only the models still
    # needed (leaf/requested targets, output-referenced targets until
    # write_artifacts, and the retained collection graphs projections and
    # lineage read after the run); a per-model history and the link-phase
    # structural snapshots let the post-run readers see evicted models.
    # A reinflate shard writes one slice of the site and skips the shared
    # post-run readers (lineage, sidecars, projections), so it runs the
    # plain last-consumer executor without recording either.
    def executor_for(cache)
      if reinflate_slice
        return GraphExecutor.new(@resolver, @workspace, cache: cache,
                                 retain: :live)
      end
      return GraphExecutor.new(@resolver, @workspace, cache: cache,
                               retain: @retain) unless @retain == :live

      @history = GraphModelHistory.new
      @link_nodes = []
      @lineage_input_targets = @resolver.outputs.flat_map(&:required_targets)
                                         .map(&:to_s).uniq.each_with_object({}) do |id, map|
        map[id] = true
      end
      GraphExecutor.new(
        @resolver, @workspace, cache: cache, retain: :live,
        retain_targets: retained_targets,
        on_build: lambda { |model| capture_model(model) },
      )
    end

    def capture_model(model)
      id = model.id.to_s
      direct = @lineage_input_targets[id] == true
      @history.capture(model, sha256: direct, tree: direct)
      @link_nodes << GraphModelGraph::Snapshot.from_model(model)
    end

    # targets post-run readers need after last-consumer eviction: the
    # collection graphs (projection evaluation, collection-node lineage)
    def retained_targets
      @resolver.targets.select do |target|
        target.kind.to_s == "metanorma:collection-graph@1"
      end.map { |target| target.id.to_s }
    end

    # Preflight the configured sources for missing assets/includes/anchors,
    # invalid SVG and malformed YAML/JSON/LML at the stage boundary before
    # any action runs. Preview/editor profiles get sanitized source copies
    # (visible placeholders / deterministic repaired SVG); abort profiles
    # fail cleanly here before any artifact is written.
    def run_preflight!(started)
      preflight = @workspace.diagnostic_preflight
      preflight.scan_inputs(@resolver)
      @diagnostics.concat(preflight.diagnostics)
      @diagnostics.concat(@workspace.drain_reported_diagnostics)
      @diagnostic_evaluation = evaluate_diagnostics
      return unless @diagnostic_evaluation.aborted?

      message = preflight_failure_message
      error = GraphValidationError.new(message)
      error.diagnostics = @diagnostics
      error.exit_code = @diagnostic_evaluation.exit_code
      write_failed_report(started, error)
      @exit_code = error.exit_code
      raise error
    end

    def preflight_failure_message
      errors = @diagnostics.count { |diagnostic| diagnostic.error? }
      if errors.positive?
        "build failed before execution: #{errors} error(s) " \
          "(#{@diagnostics.find(&:error?)&.code})"
      else
        "build failed before execution under #{@profile.name} profile"
      end
    end

    def validation_passes?(validator)
      return false unless validator.valid?
      return false if @strict && validator.warnings.any?

      true
    end

    def fail_before_run(validator, started)
      message = if validator.errors.any?
                  "validation failed:\n  #{validator.errors.map(&:to_s).join("\n  ")}"
                else
                  "validation failed: #{validator.warnings.size} warning(s) under strict policy"
                end
      error = GraphValidationError.new(message)
      error.diagnostics = @diagnostics
      write_failed_report(started, error)
      raise error
    end

    # The staged build (metanorma/mxg#70): render the selected collection
    # members in child processes into the shared content-addressed cache;
    # the child step records replace the parent's cache-hit rows in the
    # report (#36 per-step memory/time)
    def stage_collection(dag)
      @staged_members = @staged.stage(resolver: @resolver, workspace: @workspace,
                                      config_paths: @config_paths, dag: dag,
                                      cache_enabled: @cache_enabled, out: $stdout)
      @staged_steps = @staged.staged_steps
    end

    # The report steps: each staged render's own build record stands for
    # the parent's cache-hit row of the same target (the child compiled
    # it), and when the parent did not visit the staged targets (a shard or
    # isolate leg) the staged records are the report's steps; no target is
    # counted twice
    def report_steps
      steps = @executor.steps
      return steps if @staged_steps.empty?

      staged_by_target = @staged_steps.group_by(&:target)
      replaced = []
      merged = steps.flat_map do |step|
        staged = staged_by_target[step.target]
        next [step] unless staged && step.cached?

        replaced << step.target
        staged
      end
      parent_targets = steps.map(&:target)
      extras = []
      @staged_steps.each do |step|
        next if parent_targets.include?(step.target) || replaced.include?(step.target)
        next if extras.any? { |extra| extra.target == step.target }

        extras << step
      end
      merged + extras
    end

    def run_resolved(dag)
      @executor.run(dag)
      @diagnostics.concat(@workspace.drain_reported_diagnostics)
    rescue GraphError => e
      record_error_diagnostic(e)
      write_failed_report(GraphMetrics.now, e)
      raise
    end

    def link_records(started)
      models = @retain == :live ? @link_nodes : @executor.store
      @model_graph = GraphModelGraph.new(models)
      # an ambiguous need (for example a document-local citation anchor such
      # as a bibliography entry id repeated across documents) is recorded
      # as a diagnostic rather than aborting the build; strict policy still
      # fails on it below
      @resolution = GraphLinker.new(@model_graph).resolve(ambiguous: :record)
      puts "link: #{@resolution.resolved.size} resolved, " \
           "#{@resolution.unresolved.size} unresolved, " \
           "#{@resolution.ambiguous.size} ambiguous needs"
      @diagnostics.concat(@resolution.diagnostics)
      return unless @strict && !@resolution.resolved?

      unresolved = @resolution.unresolved.size + @resolution.ambiguous.size
      error = GraphValidationError.new(
        "build failed: #{unresolved} unresolved need(s) under strict policy"
      )
      error.diagnostics = @diagnostics
      write_failed_report(started, error)
      raise error
    rescue GraphError => e
      record_error_diagnostic(e)
      write_failed_report(started, e)
      raise
    end

    # evaluate the declared projection definitions against the collection
    # graphs the DAG built: the OutputModels, emissions, fidelity contracts
    # and diagnostics ride on the build; errors (and warnings under the
    # strict policy) fail before the artifacts are written
    def evaluate_projections(started)
      @projection_results = @projection_plan.evaluate(
        store: @executor.store, cache: @projection_cache
      )
      return if @projection_results.empty?

      diagnostics = @projection_results.flat_map(&:diagnostics)
      @diagnostics.concat(diagnostics)
      entries = @projection_results.sum do |evaluation|
        evaluation.output_model.entries.size
      end
      emissions = @projection_results.sum do |evaluation|
        evaluation.output_model.emissions.size
      end
      puts "projection: #{@projection_results.size} evaluated " \
           "(#{entries} entries, #{emissions} emissions)"
      errors = diagnostics.count(&:error?)
      warnings = diagnostics.count(&:warning?)
      return if errors.zero? && (!@strict || warnings.zero?)

      message = if errors.positive?
                  "build failed: projection evaluation reported #{errors} error(s), " \
                    "#{warnings} warning(s)"
                else
                  "build failed: projection evaluation reported #{warnings} warning(s) " \
                    "under strict policy"
                end
      error = GraphValidationError.new(message)
      error.diagnostics = @diagnostics
      write_failed_report(started, error)
      raise error
    end

    # build/collection/projections/<name>.json — the full evaluation
    # record (definition, OutputModel, emissions, fidelity, diagnostics and
    # lineage) for every evaluated projection definition
    def write_projection_sidecars
      return if @projection_results.empty?

      dir = File.join(@workspace.work, "collection", "projections")
      FileUtils.mkdir_p(dir)
      @projection_results.each_with_index do |evaluation, index|
        name = evaluation.name.empty? ? "projection-#{index + 1}" : evaluation.name
        slug = name.gsub(/[^A-Za-z0-9._-]+/, "-")
        slug = "#{slug}-#{index + 1}" if @projection_results.count { |item| item.name == evaluation.name } > 1
        File.write(File.join(dir, "#{slug}.json"),
                   JSON.pretty_generate(GraphCanonical.value(evaluation.report)))
      end
    end

    def write_artifacts(started)
      @artifacts = @executor.write_artifacts(@targets)
    rescue GraphError => e
      record_error_diagnostic(e)
      write_failed_report(started, e)
      raise
    end

    # --- incremental plan (metanorma/mxg#107) ----------------------------

    # Compute the dependency-aware incremental plan over the config's schema
    # manifests: diff every schema source digest against the persisted
    # state, expand the changed schemas to their transitive dependents
    # through the corpus graph, and hand the rebuild selection to the
    # schema-document actions (only the selected schemas re-render).
    def prepare_incremental_plan
      return if schema_manifest_paths.empty?

      require "expressir"

      manifests = schema_manifest_paths
      entries = manifests.flat_map do |path|
        Expressir::SchemaManifest.from_file(path).schemas
      end
      cache = SchemaCache.build
      SchemaBatchLoader.new(entries, cache).warm
      graph = CorpusGraph.from_entries(entries, cache: cache)
      plan = BuildPlan.new(
        entries: entries, graph: graph,
        previous_state: BuildPlan.read_state(incremental_state_path),
      )
      @incremental_plan = plan
      @workspace.incremental_rebuild = plan.rebuild.each_with_object({}) do |id, map|
        map[id.downcase] = true
      end
    end

    def write_incremental_state
      return unless @build_options.incremental?
      return if @incremental_plan.nil?

      BuildPlan.write_state(incremental_state_path,
                            @incremental_plan.current_state)
    end

    # The incremental state file: --state-file, or
    # <out-root>/plain_schemas/.suma-build-state.json.
    def incremental_state_path
      @incremental_state_path ||= begin
        given = @build_options.state_file
        if given.nil? || given.to_s.empty?
          File.join(@workspace.out_root, BuildPlan::DEFAULT_STATE_FILE)
        else
          File.expand_path(given, @sample)
        end
      end
    end

    def incremental_report
      return nil unless @build_options.incremental?

      report = { "enabled" => true, "state_file" => incremental_state_path }
      if @incremental_plan
        report["changed"] = @incremental_plan.changed
        report["rebuild"] = @incremental_plan.rebuild
      end
      report
    end

    # The config's EXPRESS schema manifests (data sources of kind
    # express:schema-manifest@1).
    def schema_manifest_paths
      @schema_manifest_paths ||= @resolver.inputs.filter_map do |input|
        next unless input.kind.to_s == "express:schema-manifest@1"
        next unless input.file

        path = @workspace.resolve_data_path(input.file, input.base_dir,
                                            input.config_dir)
        File.file?(path) ? path : nil
      end.uniq
    end

    # --- canonicalization (metanorma/mxg#108) ----------------------------

    # Replace generated manifest UUIDs and the random root type marker in
    # the written artifacts' root XML documents, so two identical builds
    # are byte-identical.
    def canonicalize_artifacts
      roots = @artifacts.map(&:root).compact.uniq
      roots.each do |root|
        next unless File.directory?(root)

        OutputCanonicalizer.new(
          output_directory: root, sources: yaml_sources,
        ).canonicalize_documents
      end
    end

    def yaml_sources
      @config_paths.select { |path| File.file?(path) && path.match?(/\.ya?ml\z/i) }
    end

    # --- all-schemas manifest (metanorma/mxg#108) ------------------------

    # --schemas-all-path: generate the file holding every schema in the
    # collection, merged from the config's schema manifests.
    def write_schemas_all
      path = @build_options.schemas_all_path
      return if path.nil? || path.to_s.empty?

      manifests = schema_manifest_paths
      return if manifests.empty?

      SchemaManifestGenerator.write_merged(
        File.expand_path(path, @sample), manifests,
      )
    end

    # --- provenance (metanorma/mxg#108) ----------------------------------

    # Write (and optionally sign) the build provenance manifest when
    # --provenance was given, and verify it before returning.
    def write_provenance
      path = provenance_path
      return if path.nil?

      Provenance.write(
        path,
        inputs: provenance_inputs,
        outputs: provenance_outputs,
        exclude: provenance_excludes(path),
        base: @sample,
      )
      problems = Provenance.verify(path, base: @sample)
      unless problems.empty?
        raise Provenance::Error,
              "provenance verification failed: #{problems.join('; ')}"
      end
      if @build_options.sign && !@build_options.sign.to_s.empty?
        signature = Provenance.sign(
          path, method: @build_options.sign, key: @build_options.sign_key,
        )
        puts "provenance: signed (#{@build_options.sign}): #{signature}"
      end
      @provenance_manifest = path
      puts "provenance: #{path}"
    end

    def provenance_path
      given = @build_options.provenance
      return nil if given.nil? || given.to_s.empty?

      File.expand_path(given, @sample)
    end

    def provenance_inputs
      paths = @config_paths + @resolver.config_document_paths
      paths << @resolver.catalogue_path
      paths << @resolver.kinds_path
      @resolver.inputs.each do |input|
        paths << provenance_input_path(input)
      end
      paths.compact.map { |path| File.expand_path(path) }
           .select { |path| File.exist?(path) }.uniq
    end

    def provenance_input_path(input)
      if input.file
        @workspace.resolve_data_path(input.file, input.base_dir,
                                     input.config_dir)
      elsif input.root
        @workspace.resolve_data_path(input.root, input.base_dir)
      end
    end

    def provenance_outputs
      outputs = @artifacts.map(&:root).compact.uniq
      schemas_all = @build_options.schemas_all_path
      unless schemas_all.nil? || schemas_all.to_s.empty?
        path = File.expand_path(schemas_all, @sample)
        outputs << path if File.exist?(path)
      end
      outputs.select { |path| File.exist?(path) }
    end

    # Build metadata that is not output content: the work/cache trees, the
    # site freshness state, the incremental state, the provenance file and
    # its signatures, and the schema cache directory.
    def provenance_excludes(provenance_file)
      excludes = [
        @workspace.cache_dir,
        File.join(@workspace.work, "targets"),
        File.join(@workspace.work, "lineage"),
        File.join(@workspace.work, "collection"),
        @workspace.report_path,
        @workspace.lock_path,
        @workspace.registry_path,
        provenance_file,
        "#{provenance_file}.minisig",
        "#{provenance_file}.bundle",
      ]
      unless @incremental_plan.nil? && !@build_options.incremental?
        excludes << incremental_state_path
      end
      @artifacts.each do |artifact|
        next if artifact.root.nil?

        excludes << File.join(artifact.root, SiteBuild::STATE_FILE)
        excludes << File.join(artifact.root, ".metanorma-collection-cache")
      end
      cache_dir = ENV.fetch(SchemaCache::ENV_VAR, nil)
      unless cache_dir.nil? || cache_dir.empty?
        excludes << File.expand_path(cache_dir)
      end
      excludes.uniq
    end

    def record_error_diagnostic(error)
      if error.diagnostics && !error.diagnostics.empty?
        @diagnostics.concat(error.diagnostics)
      else
        @diagnostics << GraphDiagnostic.from_error(error)
      end
      error.diagnostics = @diagnostics
    end

    def run_parity
      return unless @parity_enabled

      parity = GraphParity.new(
        resolver: @resolver, workspace: @workspace,
        store: @executor.store, artifacts: @artifacts
      )
      @diagnostics.concat(parity.diagnostics)
    end

    def write_lineage
      lineage = GraphLineage.new(
        resolver: @resolver, workspace: @workspace, store: @executor.store,
        artifacts: @artifacts, diagnostics: @diagnostics, strict: @strict,
        history: @history,
      )
      @lineage_records = lineage.write_all(@workspace.lineage_dir)
    end

    # the emission summary of every site/PDF output, written beside the
    # build so `mxg parity CONFIG` can re-run parity without rebuilding
    def write_emission_sidecars
      dir = File.join(@workspace.work, "collection", "emissions")
      @resolver.outputs.each do |output|
        emission = output_emission(output)
        next unless emission

        record = GraphCanonical.value(emission)
        @emission_records[output.id] = record
        FileUtils.mkdir_p(dir)
        File.write(File.join(dir, "#{output.id}.json"),
                   JSON.pretty_generate(record))
      end
    end

    def output_emission(output)
      output.required_targets.each do |ref|
        model = @executor.store[ref]
        return model.emission if model && model.emission
      end
      nil
    end

    # stale-output GC: remove files this runner wrote on a previous build
    # (recorded in build/registry.json) that the current build's artifact no
    # longer owns. Only files registered as generated by mxg are touched.
    def gc_stale_outputs
      # a reinflate shard writes only its slice of the site into a shared
      # destination: its file set is not the full artifact's, so the
      # registry must neither drop the other shards' pages nor record the
      # slice as the whole output (#70)
      return if @workspace.reinflate_slice

      previous = read_registry
      removed = 0
      @artifacts.each do |artifact|
        entry = previous[artifact.id]
        next unless entry.is_a?(Hash) && entry["destination"].to_s == artifact.destination

        stale = Array(entry["files"]).map(&:to_s) - artifact.files
        stale.each do |relative|
          path = File.expand_path(relative, artifact.root)
          next unless path.start_with?("#{File.expand_path(artifact.root)}#{File::SEPARATOR}")
          next unless File.file?(path)

          File.delete(path)
          removed += 1
        end
      end
      puts "gc: removed #{removed} stale output file(s)" if removed.positive?
      write_registry(previous)
    end

    def read_registry
      path = @workspace.registry_path
      return {} unless File.file?(path)

      data = JSON.parse(File.read(path))
      data.is_a?(Hash) ? data : {}
    rescue JSON::ParserError, SystemCallError
      {}
    end

    def write_registry(previous)
      merged = previous.dup
      @artifacts.each do |artifact|
        merged[artifact.id] = {
          "destination" => artifact.destination,
          "files" => artifact.files,
        }
      end
      FileUtils.mkdir_p(File.dirname(@workspace.registry_path))
      File.write(@workspace.registry_path, JSON.pretty_generate(merged))
    end

    # --- lock file -------------------------------------------------------

    def handle_lock
      data = lock_data
      path = @lock_option ? File.expand_path(@lock_option, @sample) : @workspace.lock_path
      return write_lock(path, data) unless @lock_option && File.file?(path)

      existing = GraphLock.read(path)
      unless existing
        return [GraphDiagnostic.error(
          "lock file #{path} is not valid JSON",
          code: "mxg:lock/invalid-lock",
          params: { "path" => path },
          remediation: "regenerate the lock file with a build",
        )]
      end
      lock_mismatch_diagnostics(existing, data)
    end

    def write_lock(path, data)
      GraphLock.write(path, data)
      []
    rescue SystemCallError => e
      [GraphDiagnostic.error(
        "cannot write lock file #{path}: #{e.message}",
        code: "mxg:lock/write-failed",
        params: { "path" => path },
      )]
    end

    def lock_data
      {
        "schema_version" => GraphLock::SCHEMA_VERSION,
        "engine" => {
          "name" => "mxg", "version" => VERSION,
          "schema_version" => SCHEMA_VERSION,
        },
        "config" => @resolver.config_document_paths.map do |path|
          { "path" => path, "sha256" => GraphCanonical.path_sha256(path) }
        end,
        "catalogue" => {
          "processors" => GraphCanonical.path_sha256(@resolver.catalogue_path),
          "models" => GraphCanonical.path_sha256(@resolver.kinds_path),
        },
        "packages" => GraphLock.packages(@lockfile || GraphLock.default_lockfile),
        "profiles" => GraphLock.profile_pins(rendering_config_path),
        "targets" => @executor.node_keys.keys.sort.map do |target|
          {
            "target" => target,
            "cache_key" => @executor.node_keys[target],
          }
        end,
        "artifacts" => @artifacts.map do |artifact|
          {
            "id" => artifact.id,
            "destination" => artifact.destination,
            "checksum" => artifact.checksum,
            "files" => artifact.file_records,
          }
        end,
      }
    end

    def rendering_config_path
      @rendering_config_path ||= begin
        found = nil
        @resolver.inputs.each do |input|
          next unless input.kind.to_s == "file:yaml"
          next unless input.file

          path = @workspace.resolve_data_path(input.file, input.base_dir,
                                              input.config_dir)
          next unless File.file?(path)

          data = Psych.safe_load(File.read(path), permitted_classes: [Date, Time],
                                 aliases: false)
          next unless data.is_a?(Hash) && data["outputs"].is_a?(Array) &&
                      data["views"].is_a?(Array)

          found = path
          break
        end
        found
      rescue Psych::Exception, SystemCallError
        nil
      end
    end

    def lock_mismatch_diagnostics(existing, current)
      diagnostics = []
      %w[engine config catalogue packages profiles targets].each do |section|
        next if existing[section] == current[section]

        diagnostics << GraphDiagnostic.error(
          "lock file #{section} differs from the resolved build " \
          "(lock #{GraphCanonical.digest(existing[section])[0, 12]}, " \
          "resolved #{GraphCanonical.digest(current[section])[0, 12]})",
          code: "mxg:lock/lock-mismatch",
          params: {
            "section" => section,
            "lock_sha256" => GraphCanonical.digest(existing[section]),
            "resolved_sha256" => GraphCanonical.digest(current[section]),
          },
          remediation: "build without --lock to refresh the lock file",
        )
      end
      diagnostics.concat(lock_artifact_diagnostics(existing["artifacts"],
                                                   current["artifacts"]))
      diagnostics
    end

    def lock_artifact_diagnostics(locked, resolved)
      locked_by_id = Array(locked).each_with_object({}) do |item, map|
        map[item["id"].to_s] = item
      end
      resolved_by_id = Array(resolved).each_with_object({}) do |item, map|
        map[item["id"].to_s] = item
      end
      diagnostics = []
      (resolved_by_id.keys - locked_by_id.keys).each do |id|
        diagnostics << lock_artifact_error(
          "artifact #{id.inspect} is not in the lock file",
          id, nil, resolved_by_id[id]["checksum"],
        )
      end
      (locked_by_id.keys - resolved_by_id.keys).each do |id|
        diagnostics << lock_artifact_error(
          "artifact #{id.inspect} is pinned in the lock file but not built",
          id, locked_by_id[id]["checksum"], nil,
        )
      end
      (resolved_by_id.keys & locked_by_id.keys).each do |id|
        locked_checksum = locked_by_id[id]["checksum"].to_s
        resolved_checksum = resolved_by_id[id]["checksum"].to_s
        next if locked_checksum == resolved_checksum

        diagnostics << lock_artifact_error(
          "artifact #{id.inspect} does not reproduce the locked checksum " \
          "(lock #{locked_checksum[0, 12]}, built #{resolved_checksum[0, 12]})",
          id, locked_checksum, resolved_checksum,
        )
      end
      diagnostics
    end

    def lock_artifact_error(message, id, locked_checksum, resolved_checksum)
      GraphDiagnostic.error(
        message,
        code: "mxg:lock/artifact-mismatch",
        params: {
          "artifact" => id,
          "lock_checksum" => locked_checksum,
          "resolved_checksum" => resolved_checksum,
        },
        remediation: "build without --lock to refresh the lock file",
      )
    end

    # --- report ----------------------------------------------------------

    def finish(started)
      steps = report_steps
      duration_ms = GraphMetrics.ms_since(started)
      memory_kb = GraphMetrics.sample_rss!
      @diagnostics.concat(@workspace.drain_reported_diagnostics)
      @budget_evaluation = evaluate_budget(steps: steps,
                                            duration_ms: duration_ms,
                                            memory_kb: memory_kb)
      @diagnostics.concat(@budget_evaluation.diagnostics) if @budget_evaluation
      @diagnostic_evaluation = evaluate_diagnostics
      @exit_code = @diagnostic_evaluation.exit_code
      @diagnostic_report = GraphDiagnosticReport.new(
        diagnostics: @diagnostics, config_paths: @config_paths, strict: @strict
      )
      @build_report = build_report_for(started, @diagnostic_report,
                                       steps: steps, duration_ms: duration_ms,
                                       memory_kb: memory_kb,
                                       budget: @budget_evaluation)
      @build_report.write(report_path)
      write_diagnostics_artifact
      write_structured_diagnostics
      if @diagnostic_evaluation.aborted? ||
         (@exit_code.positive? && !@profile.name.to_s.match?(/\A(?:editor|lsp)\z/))
        error = GraphValidationError.new(failure_message)
        error.diagnostics = @diagnostics
        error.exit_code = @exit_code
        raise error
      end
      puts "build: ok"
    end

    # evaluate the build measurements against the configured budget policy
    # (nil when no budget is given): cache hits make the build incremental
    def evaluate_budget(steps:, duration_ms:, memory_kb:)
      return nil unless @budget

      cache = @executor.cache_stats.merge(
        "projections" => @projection_cache.stats,
      )
      incremental = cache["enabled"] == true && cache["hits"].to_i.positive?
      GraphBudgetHarness.new(budget: @budget).evaluate(
        duration_ms: duration_ms, memory_kb: memory_kb, steps: steps,
        incremental: incremental,
      )
    end

    def failure_message
      counts = @diagnostic_report.counts
      if counts["error"].positive?
        message = "build failed: #{counts['error']} error(s), #{counts['warning']} warning(s)"
        if @diagnostic_evaluation&.fallback? && !@diagnostic_evaluation.aborted?
          message += " (fallback rendered under #{@profile.name} profile)"
        end
        message
      else
        "build failed: #{counts['warning']} warning(s) under strict policy"
      end
    end

    # write the structured diagnostic channels beside the report:
    # build/diagnostics.json (Diagnostic#to_json via the Lutaml report)
    # and, when the profile selects it, build/diagnostics.precono.jsonl.
    def write_structured_diagnostics
      evaluation = @diagnostic_evaluation ||
                   evaluate_diagnostics
      dir = File.dirname(report_path)
      FileUtils.mkdir_p(dir)
      @structured_diagnostics_paths = []
      structured = @profile.structured.to_s
      if %w[json both none].include?(structured) && structured != "none"
        path = File.join(dir, "diagnostics.json")
        File.write(path, DiagnosticSink.json_report(evaluation))
        @structured_diagnostics_paths << path
      end
      if %w[precono both].include?(structured)
        path = File.join(dir, "diagnostics.precono.jsonl")
        File.write(path, DiagnosticSink.precono_jsonl(evaluation))
        @structured_diagnostics_paths << path
      end
      @structured_diagnostics_paths
    rescue SystemCallError
      []
    end

    def write_failed_report(started, error)
      @diagnostic_evaluation ||= evaluate_diagnostics
      @diagnostic_report = GraphDiagnosticReport.new(
        diagnostics: @diagnostics, config_paths: @config_paths, strict: @strict
      )
      @build_report = build_report_for(started, @diagnostic_report,
                                       status: "failed", error: error.message)
      @build_report.write(report_path)
      write_diagnostics_artifact
      write_structured_diagnostics
    rescue SystemCallError
      nil
    end

    def build_report_for(started, report, status: nil, error: nil, steps: nil,
                         duration_ms: nil, memory_kb: nil, budget: nil)
      GraphBuildReport.new(
        config_paths: @config_paths, strict: @strict,
        status: status || (@diagnostic_evaluation ?
          (@exit_code.zero? ? "ok" : "failed") :
          (report.passed? ? "ok" : "failed")),
        steps: steps || report_steps, artifacts: @artifacts,
        cache: @executor.cache_stats.merge(
          "projections" => @projection_cache.stats,
        ), diagnostic_report: report,
        duration_ms: duration_ms || GraphMetrics.ms_since(started),
        memory_kb: memory_kb.nil? ? GraphMetrics.sample_rss! : memory_kb,
        error: error, selection: @selection, budget: budget,
        projections: @projection_results, slice: reinflate_slice,
        staged: staged_report,
        incremental: incremental_report,
      )
    end

    # build/collection/diagnostics.json — errors, warnings and unresolved
    # needs in the machine-readable diagnostic model (a reinflate shard
    # writes diagnostics-shard-I-of-T.json beside its shard report)
    def write_diagnostics_artifact
      path = diagnostics_artifact_path
      FileUtils.mkdir_p(File.dirname(path))
      report = @diagnostic_report ||
        GraphDiagnosticReport.new(diagnostics: @diagnostics,
                                  config_paths: @config_paths, strict: @strict)
      data = {
        "schema_version" => SCHEMA_VERSION,
        "errors" => GraphDiagnosticReport.diagnostic_reports(report.errors),
        "warnings" => GraphDiagnosticReport.diagnostic_reports(report.warnings),
        "unresolved-needs" => GraphDiagnosticReport.diagnostic_reports(
          report.diagnostics.select { |d| d.code == "mxg:link/unresolved-need" }
        ),
      }
      File.write(path, JSON.pretty_generate(data))
    rescue SystemCallError
      nil
    end
  end
end
