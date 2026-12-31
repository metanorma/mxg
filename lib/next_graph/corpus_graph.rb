# frozen_string_literal: true

require "expressir"
require "pathname"

module NextGraph
  # The declared-interface graph of a schema collection: which schemas
  # exist and which schemas interface (USE FROM / REFERENCE FROM) to
  # which. The resolution substrate for schema-version change impact.
  class CorpusGraph
    # One USE/REFERENCE import: the target schema, its kind, and the named
    # items (renames already applied).
    InterfaceEdge = Struct.new(:kind, :target, :items, keyword_init: true)

    attr_reader :schema_ids

    def initialize(repositories)
      @schemas = {}
      @interfaces = {}
      repositories.each do |repo|
        repo.schemas.each { |schema| add_schema(schema) }
      end
      @schema_ids = @schemas.keys.freeze
      freeze
    end

    # Parse every schema in a schema manifest and build the graph.
    def self.from_manifest(manifest_file)
      manifest = Expressir::SchemaManifest.from_file(
        File.expand_path(manifest_file),
      )
      repositories = manifest.schemas.map do |entry|
        Expressir::Express::Parser.from_file(entry.path.to_s)
      end
      new(repositories)
    end

    def schema_exists?(id)
      @schemas.key?(normalize(id))
    end

    # Schemas that +schema_id+ USEs FROM or REFERENCEs.
    def interface_targets(schema_id)
      (@interfaces[normalize(schema_id)] || []).map(&:target)
    end

    # Transitive interface closure: every schema +schema_id+ depends on,
    # directly or through other schemas.
    def dependency_closure(schema_id)
      seen = {}
      queue = interface_targets(schema_id).dup
      until queue.empty?
        id = queue.shift
        next if seen.key?(id)

        seen[id] = true
        queue.concat(interface_targets(id))
      end
      seen.keys
    end

    # Schemas that transitively depend on +schema_id+ — the reverse of
    # dependency_closure; used by change-impact analysis.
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
      id&.downcase
    end
  end
end
