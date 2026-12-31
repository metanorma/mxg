# frozen_string_literal: true

require "digest"
require "json"
require "fileutils"

module NextGraph
  # Decides which schemas an incremental build must re-render
  # (metanorma/mxg#107, Suma BuildPlan parity).
  #
  # The state is a map of schema id → sha256 of its source file. A schema
  # is changed when its digest differs from the previous build (or when it
  # is new); rendering is required for every changed schema plus all of
  # its transitive dependents, because a dependent's cross-references and
  # rendered anchors may shift. The dependents come from the corpus graph
  # (CorpusGraph), the same USE-FROM/REFERENCE edges that drive change
  # impact.
  class BuildPlan
    # Default incremental state file, relative to the build's output root.
    DEFAULT_STATE_FILE = "plain_schemas/.suma-build-state.json"

    attr_reader :entries, :graph, :previous_state

    # @param entries [Array<#id, #path>] schema manifest entries
    # @param graph [CorpusGraph]
    # @param previous_state [Hash{String => String}] id → source digest
    def initialize(entries:, graph:, previous_state: {})
      @entries = Array(entries)
      @graph = graph
      @previous_state = previous_state || {}
      @ids_by_key = @entries.to_h { |entry| [entry.id.to_s.downcase, entry.id.to_s] }
    end

    # Declared ids whose source differs since the previous build (every
    # declared id on a first build).
    def changed
      current_state.reject do |id, digest|
        @previous_state[id] == digest
      end.keys
    end

    # Schemas to re-render: every changed schema plus its transitive
    # dependents; empty when nothing changed.
    def rebuild
      changed_ids = changed
      return [] if changed_ids.empty?

      expanded = changed_ids.flat_map do |id|
        [id] + @graph.dependents_of(id).map { |key| @ids_by_key[key] || key }
      end
      expanded.uniq
    end

    # @return [Hash{String => String}] id → source sha256 of the current
    #   corpus
    def current_state
      @current_state ||= @entries.to_h do |entry|
        [entry.id.to_s, Digest::SHA256.file(entry.path.to_s).hexdigest]
      end
    end

    # Persist the current state for the next incremental build.
    def self.write_state(path, state)
      FileUtils.mkdir_p(File.dirname(path))
      temp = "#{path}.#{Process.pid}.tmp"
      File.write(temp, "#{JSON.pretty_generate(state)}\n")
      File.rename(temp, path)
      path
    ensure
      File.delete(temp) if temp && File.exist?(temp)
    end

    # The previous state, empty when the file is absent or unreadable.
    def self.read_state(path)
      return {} if path.nil? || !File.file?(path)

      data = JSON.parse(File.read(path))
      data.is_a?(Hash) ? data : {}
    rescue JSON::ParserError, SystemCallError
      {}
    end
  end
end
