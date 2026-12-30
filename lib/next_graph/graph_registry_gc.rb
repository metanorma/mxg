# frozen_string_literal: true

require "json"
require "fileutils"

module NextGraph
  # Stale-output GC over the build registry (build/registry.json): removes
  # the files mxg wrote on a previous build that the current artifacts no
  # longer own — files that left an artifact's file list, files of
  # artifacts that left the config, and files of an artifact whose
  # destination changed. Only files recorded in the registry and lying
  # inside their recorded destination root are touched; foreign files stay.
  class GraphRegistryGC
    attr_reader :workspace, :artifacts

    def initialize(workspace:, artifacts:)
      @workspace = workspace
      @artifacts = Array(artifacts)
    end

    # clean the registry and its stale files; returns the number of files
    # removed and leaves the updated registry written
    def run
      previous = read_registry
      removed = remove_orphans(previous)
      removed += remove_stale_files(previous)
      puts "gc: removed #{removed} stale output file(s)" if removed.positive?
      write_registry(previous)
      removed
    end

    private

    def remove_orphans(previous)
      current_ids = @artifacts.map { |artifact| artifact.id.to_s }
      removed = 0
      previous.keys.each do |id|
        next if current_ids.include?(id.to_s)

        removed += remove_registered_files(previous[id])
        previous.delete(id)
      end
      removed
    end

    def remove_stale_files(previous)
      removed = 0
      @artifacts.each do |artifact|
        entry = previous[artifact.id.to_s]
        next unless entry.is_a?(Hash)
        unless entry["destination"].to_s == artifact.destination.to_s
          removed += remove_registered_files(entry)
          next
        end

        stale = Array(entry["files"]).map(&:to_s) - artifact.files
        stale.each do |relative|
          removed += 1 if remove_owned_file(relative, artifact.root)
        end
      end
      removed
    end

    def remove_registered_files(entry)
      return 0 unless entry.is_a?(Hash)

      root = workspace.destination(entry["destination"].to_s)
      Array(entry["files"]).count do |relative|
        remove_owned_file(relative.to_s, root)
      end
    end

    def remove_owned_file(relative, root)
      expanded_root = File.expand_path(root)
      path = File.expand_path(relative, expanded_root)
      return false unless path.start_with?("#{expanded_root}#{File::SEPARATOR}")
      return false unless File.file?(path)

      File.delete(path)
      true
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
        merged[artifact.id.to_s] = {
          "destination" => artifact.destination.to_s,
          "files" => artifact.files,
        }
      end
      FileUtils.mkdir_p(File.dirname(@workspace.registry_path))
      File.write(@workspace.registry_path, JSON.pretty_generate(merged))
    end
  end
end
