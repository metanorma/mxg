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

    def initialize(sample:, source_root:, out_root:)
      @sample = sample
      @source_root = source_root
      @out_root = out_root
      @work = File.join(sample, "build")
      @reinflate_slice = nil
    end

    # the work directory of a produced target (created on demand)
    def step_dir(name)
      dir = File.join(@work, "targets", name)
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
