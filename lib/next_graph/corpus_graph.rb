# frozen_string_literal: true

require "expressir"
require "pathname"

module NextGraph
  # The declared-interface graph of a schema collection: which schemas
  # exist and which schemas interface (USE FROM / REFERENCE FROM) to which.
  # The resolution substrate for schema-version change impact, the
  # incremental build plan (changed schemas → transitive dependents) and
  # AP publication bundles (a lead schema → its transitive closure).
  # Schema ids are normalized to lowercase keys.
  class CorpusGraph
    # One USE/REFERENCE import: the target schema (normalized), its kind
    # and the named items (renames already applied).
    InterfaceEdge = Struct.new(:kind, :target, :items, keyword_init: true)

    attr_reader :schema_ids

    # @param repositories [Array<#schemas>] parsed Expressir repositories
    #   or ExpFile models (anything carrying a parsed `schemas` collection)
    def initialize(repositories)
      @schemas = {}
      @interfaces = {}
      repositories.each do |repository|
        Array(repository.schemas).each { |schema| add_schema(schema) }
      end
      @schema_ids = @schemas.keys.sort.freeze
      freeze
    end

    # Parse every schema in a schema manifest and build the graph. A
    # SchemaCache (when given) is consulted for already-parsed ExpFiles, so
    # a warm cache build does not re-parse the corpus.
    #
    # @param manifest_file [String] path to the schemas manifest
    # @param cache [SchemaCache, NullSchemaCache, nil]
    def self.from_manifest(manifest_file, cache: nil)
      manifest = Expressir::SchemaManifest.from_file(
        File.expand_path(manifest_file),
      )
      from_entries(manifest.schemas, cache: cache)
    end

    # Build the graph from schema manifest entries (anything with id and
    # path).
    def self.from_entries(entries, cache: nil)
      repositories = Array(entries).map { |entry| parse_entry(entry, cache) }
      new(repositories)
    end

    def self.parse_entry(entry, cache)
      path = entry.path.to_s
      source = File.read(path, encoding: "UTF-8")
      cached = cache&.fetch_parsed(source)
      return cached unless cached.nil?

      exp_file = Expressir::Express::Parser.from_file(path)
      cache&.store_parsed(source, exp_file)
      exp_file
    end

    # @param id [String]
    def schema_exists?(id)
      @schemas.key?(normalize(id))
    end

    # Schemas that +schema_id+ USEs FROM or REFERENCEs, in declaration
    # order (normalized ids).
    def interface_targets(schema_id)
      (@interfaces[normalize(schema_id)] || []).map(&:target)
    end

    # The interface edges of one schema.
    def interface_edges(schema_id)
      @interfaces[normalize(schema_id)] || []
    end

    # Transitive interface closure: every schema +schema_id+ depends on,
    # directly or through other schemas (excluding +schema_id+ itself).
    # Breadth-first order, so a publication bundle lists the lead's direct
    # dependencies before their own.
    def dependency_closure(schema_id)
      seen = {}
      order = []
      queue = interface_targets(schema_id).dup
      until queue.empty?
        id = queue.shift
        next if seen.key?(id)

        seen[id] = true
        order << id
        queue.concat(interface_targets(id))
      end
      order
    end

    # Schemas that transitively depend on +schema_id+ — the reverse of
    # dependency_closure; used by change-impact analysis and the
    # incremental build plan.
    def dependents_of(schema_id)
      target = normalize(schema_id)
      @schemas.keys
        .reject { |candidate| candidate == target }
        .select { |candidate| dependency_closure(candidate).include?(target) }
        .sort
    end

    private

    def add_schema(schema)
      key = normalize(schema.id)
      return if key.nil?

      @schemas[key] = true
      @interfaces[key] = Array(schema.interfaces).filter_map do |interface|
        build_edge(interface)
      end
    end

    def build_edge(interface)
      target = interface.schema&.id
      return nil unless target

      items = Array(interface.items).filter_map do |item|
        item.id || item.ref&.id
      end
      InterfaceEdge.new(kind: interface.kind.to_s,
                        target: normalize(target), items: items)
    end

    def normalize(id)
      id&.to_s&.downcase
    end
  end
end
