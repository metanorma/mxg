# frozen_string_literal: true

require "fileutils"

module NextGraph
  # The build workspace — the directories the runner reads and writes: the
  # sample directory (the config's directory), the source root (the data
  # sources' base), the out root (the artifacts' base) and the work dir
  # (build/ — one directory per produced target under build/targets/).
  class GraphWorkspace
    attr_reader :sample, :source_root, :out_root, :work

    # a staged reinflate shard ([index, total]) for the site steps of this
    # build: the collection-site action renders only this shard's member
    # payloads and writes only its slice of the site, so disjoint shards
    # can assemble one site concurrently (#70). nil for a full build.
    attr_accessor :reinflate_slice

    # the build invocation flags (BuildOptions): compile/skip-compile,
    # schema-doc output formats, all-schemas manifest, no-valid,
    # unresolved-eref markers, jobs, incremental plan, provenance.
    attr_writer :build_options

    # the schema ids an incremental build selected for re-render (lowercase
    # id => true); nil when the build is not incremental (every schema doc
    # renders). Set by Build from the BuildPlan.
    attr_accessor :incremental_rebuild

    # The active execution profile, suppression config and diagnostic
    # preflight for this build; set by Build before the DAG runs. Actions
    # read prepared_source(path) when a preview/editor fallback replaced a
    # broken source with a visible placeholder or repaired SVG copy.
    attr_accessor :execution_profile, :suppression_config

    def initialize(sample:, source_root:, out_root:)
      @sample = sample
      @source_root = source_root
      @out_root = out_root
      @work = File.join(sample, "build")
      @reinflate_slice = nil
      @build_options = nil
      @incremental_rebuild = nil
      @execution_profile = nil
      @suppression_config = nil
      @diagnostic_preflight = nil
      @reported_diagnostics = []
    end

    def diagnostic_preflight
      @diagnostic_preflight ||= DiagnosticPreflight.new(workspace: self)
    end

    def prepared_source(path)
      diagnostic_preflight.prepared_source(path)
    end

    def original_source(path)
      diagnostic_preflight.original_source(path)
    end

    def report_diagnostic(diagnostic)
      @reported_diagnostics << diagnostic
      diagnostic
    end

    def report_diagnostics(diagnostics)
      Array(diagnostics).each { |diagnostic| report_diagnostic(diagnostic) }
    end

    def drain_reported_diagnostics
      items = @reported_diagnostics
      @reported_diagnostics = []
      items
    end

    def build_options
      @build_options ||= BuildOptions.new
    end

    # whether documents compile (--no-compile skips the Metanorma compile
    # and reuses the existing outputs)
    def compile_enabled?
      build_options.compile?
    end

    # the compile output formats (--ext override or the HTML-only default)
    def compile_extensions
      build_options.compile_extensions
    end

    # whether an incremental rebuild re-renders the schema doc +schema_id+
    # (always true when the build carries no incremental selection)
    def incremental_rebuild?(schema_id)
      return true if @incremental_rebuild.nil?

      @incremental_rebuild[schema_id.to_s.downcase] == true
    end

    # the work directory path of a produced target (not created): cache
    # key computation reads a target's output files without side effects
    def target_dir(name)
      File.join(@work, "targets", name)
    end

    # the work directory of a produced target (created on demand)
    def step_dir(name)
      dir = target_dir(name)
      FileUtils.mkdir_p(dir)
      dir
    end

    # the build report, cache, lineage, lock and stale-output registry
    def report_path
      File.join(@work, "report.json")
    end

    def cache_dir
      File.join(@work, "cache")
    end

    def lineage_dir
      File.join(@work, "lineage")
    end

    def lock_path
      File.join(@work, "lock.json")
    end

    def registry_path
      File.join(@work, "registry.json")
    end

    # the artifact directory for an output's destination arg
    def destination(destination)
      File.join(@out_root, destination.to_s)
    end

    # data source paths resolve against the declaring file's base directory
    # (its source_root, or its own directory), then against the declaring
    # config file's directory (a file beside a nested descriptor), then
    # against the sample dir
    def resolve_data_path(rel, base_dir = nil, config_dir = nil)
      base = base_dir || @source_root
      path = File.expand_path(rel, base)
      return path if File.exist?(path)

      if config_dir
        beside = File.expand_path(rel, config_dir)
        return beside if File.exist?(beside)
      end

      local = File.expand_path(rel, @sample)
      File.exist?(local) ? local : path
    end
  end
end
