# frozen_string_literal: true

require "json"
require "fileutils"
require "psych"
require "date"
require "lutaml/model"

module NextGraph
  # The typed options of a preview/watch session: the same knobs a CLI or
  # embedding caller passes (out_root, targets, cache, watch interval/settle
  # bounds and the budget policy file).
  class GraphPreviewOptions < Lutaml::Model::Serializable
    attribute :out_root, :string
    attribute :targets, :string, collection: true
    attribute :cache, :boolean, default: true
    attribute :watch, :boolean, default: false
    attribute :interval, :float, default: 1.0
    attribute :settle_polls, :integer, default: 1
    attribute :max_builds, :integer
    attribute :budget, :string

    key_value do
      map "out_root", to: :out_root
      map "targets", to: :targets
      map "cache", to: :cache
      map "watch", to: :watch
      map "interval", to: :interval
      map "settle_polls", to: :settle_polls
      map "max_builds", to: :max_builds
      map "budget", to: :budget
    end
  end

  # One watched input changed between two preview snapshots: the relative
  # path and whether it was added, changed or removed.
  class GraphPreviewChange < Lutaml::Model::Serializable
    attribute :path, :string
    attribute :change, :string

    key_value do
      map "path", to: :path
      map "change", to: :change
    end
  end

  # The preview state written after each build: the revision counter, the
  # build status, the content fingerprint of the watched inputs, the
  # changes that triggered the build and the selected artifact ids.
  class GraphPreviewState < Lutaml::Model::Serializable
    SCHEMA_VERSION = "1"

    attribute :schema_version, :string
    attribute :revision, :integer
    attribute :status, :string
    attribute :fingerprint, :string
    attribute :changed, GraphPreviewChange, collection: true
    attribute :artifacts, :string, collection: true

    key_value do
      map "schema_version", to: :schema_version
      map "revision", to: :revision
      map "status", to: :status
      map "fingerprint", to: :fingerprint
      map "changed", to: :changed
      map "artifacts", to: :artifacts
    end
  end

  # The outcome of one preview build (or skip): whether the build ran, the
  # revision it produced, the changed watched inputs, the diagnostics, the
  # artifacts, the underlying Build and the diagnostic overlay document.
  class GraphPreviewResult
    attr_reader :revision, :status, :changed, :state, :diagnostics,
                :artifacts, :build, :error, :overlay, :budget_evaluation

    def initialize(rebuilt:, revision:, status:, changed: [], state: nil,
                   diagnostics: [], artifacts: [], build: nil, error: nil,
                   overlay: nil, budget_evaluation: nil)
      @rebuilt = rebuilt
      @revision = revision
      @status = status
      @changed = Array(changed)
      @state = state
      @diagnostics = Array(diagnostics)
      @artifacts = Array(artifacts)
      @build = build
      @error = error
      @overlay = overlay
      @budget_evaluation = budget_evaluation
    end

    def rebuilt?
      @rebuilt == true
    end

    def skipped?
      !rebuilt?
    end

    def failed?
      @status == "failed"
    end

    def report
      {
        "rebuilt" => rebuilt?,
        "revision" => @revision,
        "status" => @status,
        "state" => @state ? GraphCanonical.value(@state.to_hash) : nil,
        "overlay" => @overlay,
        "budget" => @budget_evaluation ? GraphCanonical.value(@budget_evaluation.report) : nil,
        "error" => @error&.message,
      }
    end
  end

  # The preview/watch runner (#36): deterministic change detection over the
  # graph's watched inputs, incremental settle and rebuilds through the
  # cached Build, a hot-reload callback per rebuild, and a machine-readable
  # diagnostic overlay written under build/preview/.
  #
  # Inputs watched: the composed config documents, every data source file
  # or directory (AsciiDoc sources include their local include trees) and
  # the stylesheet files the rendering configuration's profiles resolve to.
  # The manifest is content-keyed, so touching a file without changing its
  # content does not rebuild, and a settled tree rebuilds exactly once.
  class GraphPreview
    attr_reader :config_paths, :out_root, :targets, :revision, :state,
                :last_result, :options, :budget

    def initialize(config_paths, out_root: nil, targets: nil, cache: true,
                   budget: nil, options: nil, execution_profile: nil,
                   diagnostic_overrides: nil, strict: nil)
      @config_paths = Array(config_paths).map { |path| File.expand_path(path) }
      @execution_profile = execution_profile
      @diagnostic_overrides = diagnostic_overrides
      @strict = strict
      @sample = File.dirname(@config_paths.first)
      @options = normalize_options(out_root: out_root, targets: targets,
                                   cache: cache, budget: budget, options: options)
      @out_root = @options.out_root
      @targets = Array(@options.targets).empty? ? nil : Array(@options.targets)
      @cache_enabled = @options.cache != false
      @budget = @options.budget ? GraphBudget.load(@options.budget) : budget
      @budget = nil unless @budget.is_a?(GraphBudget)
      @revision = 0
      @listeners = []
      @known_watch_paths = @config_paths.dup
      @last_manifest = nil
      @last_build_ok = false
      @state = nil
      @last_result = nil
    end

    # register a hot-reload listener invoked with the GraphPreviewResult
    # after every successful or failed rebuild
    def on_rebuild(&block)
      @listeners << block
      self
    end

    # run an incremental build when the watched inputs changed; force
    # rebuilds even when the content fingerprint is unchanged
    def build(force: false)
      manifest = source_manifest
      if !force && @last_manifest == manifest && @last_build_ok
        return skipped_result
      end

      changed = changed_paths(@last_manifest, manifest)
      rebuild(manifest, changed)
    end

    # poll the watched inputs until they settle (two consecutive identical
    # content manifests, or max_polls zero), then rebuild if they changed
    # since the last build; after_build is called after the initial build
    # and after each rebuild, stop ends the loop, max_builds bounds the
    # total number of builds
    def watch(interval: nil, settle_polls: nil, max_builds: nil,
              after_build: nil, stop: nil)
      interval = @options.interval if interval.nil?
      settle_polls = @options.settle_polls if settle_polls.nil?
      max_builds = @options.max_builds if max_builds.nil?
      first = build(force: true)
      builds = 1
      after_build&.call(first)
      loop do
        break if stop&.call
        break if max_builds && builds >= max_builds

        sleep(interval) if interval.to_f.positive?
        manifest = settled_manifest(interval: interval, polls: settle_polls)
        break if stop&.call

        next if manifest == @last_manifest

        changed = changed_paths(@last_manifest, manifest)
        rebuild(manifest, changed)
        builds += 1
        after_build&.call(@last_result)
      end
      @last_result
    end

    # the current content manifest of the watched inputs, polling until
    # `polls` consecutive snapshots are identical
    def settled_manifest(interval: 0, polls: 1)
      current = source_manifest
      stable = 0
      while stable < polls.to_i
        sleep(interval) if interval.to_f.positive?
        following = source_manifest
        stable = following == current ? stable + 1 : 0
        current = following
      end
      current
    end

    # the watched paths with their content digests (sorted by path key)
    def source_manifest
      paths = watch_paths
      entries = paths.each_with_object({}) do |path, map|
        map[manifest_key(path)] = GraphSourceDigest.path_digest(path)
      end
      entries.sort.to_h
    rescue GraphError, SystemCallError
      fallback_manifest
    end

    def preview_dir
      File.join(@sample, "build", "preview")
    end

    def state_path
      File.join(preview_dir, "state.json")
    end

    def overlay_path
      File.join(preview_dir, "overlay.json")
    end

    def revision_path
      File.join(preview_dir, "revision")
    end

    private

    def normalize_options(out_root:, targets:, cache:, budget:, options:)
      if options.is_a?(GraphPreviewOptions)
        option_targets = Array(options.targets)
        GraphPreviewOptions.new(
          out_root: options.out_root || out_root,
          targets: option_targets.empty? ? Array(targets) : option_targets,
          cache: cache == false ? false : options.cache != false,
          watch: options.watch,
          interval: options.interval,
          settle_polls: options.settle_polls,
          max_builds: options.max_builds,
          budget: options.budget || (budget.is_a?(String) ? budget : nil),
        )
      else
        GraphPreviewOptions.new(
          out_root: out_root, targets: Array(targets), cache: cache != false,
          budget: budget.is_a?(String) ? budget : nil,
        )
      end
    end

    def rebuild(manifest, changed)
      FileUtils.mkdir_p(preview_dir)
      build = nil
      error = nil
      status = "ok"
      begin
        build = Build.new(
          @config_paths, out_root: @out_root, targets: @targets,
          cache: @cache_enabled, execution_profile: @execution_profile,
          diagnostic_overrides: @diagnostic_overrides, strict: @strict,
        )
        build.run
        status = build.build_report&.status || "ok"
      rescue GraphError => e
        error = e
        status = "failed"
      end
      budget_evaluation = evaluate_budget(build)
      diagnostics = if build
                      build.all_diagnostics
                    elsif error
                      [GraphDiagnostic.from_error(error)]
                    else
                      []
                    end
      diagnostics += budget_evaluation.diagnostics if budget_evaluation
      status = "failed" if status == "ok" && diagnostics.any?(&:error?)
      @revision += 1
      @last_manifest = manifest
      @last_build_ok = status == "ok"
      artifacts = build ? build.artifacts : []
      state = GraphPreviewState.new(
        schema_version: GraphPreviewState::SCHEMA_VERSION,
        revision: @revision, status: status,
        fingerprint: GraphCanonical.digest(manifest),
        changed: changed,
        artifacts: artifacts.map { |artifact| artifact.id.to_s },
      )
      overlay = overlay_for(state, diagnostics, artifacts, error,
                            budget_evaluation: budget_evaluation)
      write_preview_files(state, overlay)
      @state = state
      result = GraphPreviewResult.new(
        rebuilt: true, revision: @revision, status: status, changed: changed,
        state: state, diagnostics: diagnostics, artifacts: artifacts,
        build: build, error: error, overlay: overlay,
        budget_evaluation: budget_evaluation,
      )
      @last_result = result
      notify(result)
      result
    end

    def evaluate_budget(build)
      return nil unless @budget && build && build.build_report

      GraphBudgetHarness.new(budget: @budget).evaluate_build(build.build_report)
    end

    def skipped_result
      GraphPreviewResult.new(
        rebuilt: false, revision: @revision,
        status: @state&.status, changed: [],
        state: @state,
        diagnostics: @last_result&.diagnostics || [],
        artifacts: @last_result&.artifacts || [],
        build: @last_result&.build, overlay: @last_result&.overlay,
        budget_evaluation: @last_result&.budget_evaluation,
      )
    end

    def notify(result)
      @listeners.each { |listener| listener.call(result) }
    end

    def overlay_for(state, diagnostics, artifacts, error, budget_evaluation: nil)
      report = GraphDiagnosticReport.new(
        diagnostics: diagnostics, config_paths: @config_paths, strict: false,
      )
      {
        "schema_version" => GraphPreviewState::SCHEMA_VERSION,
        "state" => state_hash(state),
        "summary" => {
          "errors" => report.errors.size,
          "warnings" => report.warnings.size,
        },
        "diagnostics" => report.report,
        "budget" => budget_evaluation ? GraphCanonical.value(budget_evaluation.report) : nil,
        "artifacts" => artifacts.map do |artifact|
          {
            "id" => artifact.id.to_s,
            "kind" => artifact.kind.to_s,
            "destination" => artifact.destination.to_s,
            "checksum" => artifact.checksum,
          }
        end,
        "error" => error&.message,
      }
    end

    def state_hash(state)
      hash = GraphCanonical.value(state.to_hash)
      hash["changed"] ||= []
      hash["artifacts"] ||= []
      hash
    end

    def write_preview_files(state, overlay)
      File.write(state_path, JSON.pretty_generate(state_hash(state)))
      File.write(overlay_path, JSON.pretty_generate(overlay))
      File.write(revision_path, "#{state.revision}\n")
    end

    def watch_paths
      resolver = GraphResolver.new(@config_paths)
      paths = resolver.config_document_paths.dup
      paths.concat(resolver.nested_descriptor_paths)
      source_root = File.expand_path(resolver.source_root || @sample, @sample)
      workspace = GraphWorkspace.new(
        sample: @sample, source_root: source_root, out_root: @out_root || @sample,
      )
      resolver.inputs.each do |input|
        path = if input.file
                 workspace.resolve_data_path(input.file, input.base_dir, input.config_dir)
               elsif input.root
                 workspace.resolve_data_path(input.root, input.base_dir)
               end
        next unless path

        paths << path
        next unless input.kind.to_s == "file:yaml"

        paths.concat(profile_stylesheets(path))
      end
      @known_watch_paths = paths.compact.map { |path| File.expand_path(path) }.uniq.sort
    rescue GraphError
      @known_watch_paths
    end

    def profile_stylesheets(yaml_path)
      return [] unless File.file?(yaml_path)

      data = Psych.safe_load(
        File.read(yaml_path), permitted_classes: [Date, Time], aliases: false,
      )
      return [] unless data.is_a?(Hash)

      base_dir = File.dirname(yaml_path)
      Array(data["profiles"]).filter_map do |profile|
        options = profile.is_a?(Hash) ? (profile["options"] || {}) : {}
        GraphLock.profile_file(options, base_dir: base_dir)
      end.select { |path| File.file?(path) }
    rescue Psych::Exception, SystemCallError
      []
    end

    def fallback_manifest
      (@known_watch_paths || @config_paths).each_with_object({}) do |path, map|
        map[manifest_key(path)] = GraphSourceDigest.path_digest(path)
      end.sort.to_h
    end

    def changed_paths(previous, current)
      return [] if previous.nil?

      keys = (previous.keys | current.keys).sort
      keys.filter_map do |key|
        before = previous[key]
        after = current[key]
        change = if before.nil?
                   "added"
                 elsif after.nil?
                   "removed"
                 elsif before != after
                   "changed"
                 end
        next if change.nil?

        GraphPreviewChange.new(path: key, change: change)
      end
    end

    def manifest_key(path)
      expanded = File.expand_path(path)
      prefix = "#{File.expand_path(@sample)}#{File::SEPARATOR}"
      expanded.start_with?(prefix) ? expanded.delete_prefix(prefix) : expanded
    end
  end
end
