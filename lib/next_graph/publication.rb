# frozen_string_literal: true

module NextGraph
  # An application-protocol publication bundle (metanorma/mxg#109, Suma
  # Publication parity): a lead schema (the AP's ARM/MIM) plus the
  # transitive closure of the schemas it USEs FROM or REFERENCEs, resolved
  # against a schema manifest.
  #
  # The closure comes from the parsed EXPRESS interfaces (Expressir
  # `Schema#interfaces`, `Interface#schema.id`), so the bundle mirrors what
  # a STEP publication ships: one AP volume with every schema its AP
  # needs.
  class Publication
    # A schema named by the closure is absent from the manifest.
    class SchemaNotFoundError < GraphError
      DEFAULT_CODE = "mxg:publication/schema-not-found"
    end

    attr_reader :lead_id, :schema_manifest_file, :profile

    # @param lead_id [String] schema id of the publication's lead schema
    # @param schema_manifest_file [String] path to the schema manifest
    # @param profile [SchemaProfile, Symbol, String, nil] schema profile
    # @param cache [SchemaCache, NullSchemaCache, nil] parse cache
    def initialize(lead_id:, schema_manifest_file:, profile: nil, cache: nil)
      @lead_id = lead_id
      @schema_manifest_file = schema_manifest_file
      @profile = SchemaProfile.fetch(profile)
      @cache = cache
    end

    # The bundle's schemas, lead first, then breadth-first over the
    # interface closure.
    #
    # @param output_path [String] directory the caller exports into
    # @return [Array<ExpressSchema>]
    # @raise [SchemaNotFoundError] when the lead or a dependency is absent
    #   from the manifest
    def schemas(output_path: ".")
      entries = load_entries
      closure_ids(entries).map do |id|
        build_schema(id, entries, output_path)
      end
    end

    # Breadth-first ids of the interface closure reachable from the lead
    # (lead first).
    def closure_ids(entries = load_entries)
      order = []
      queue = [lead_id]
      until queue.empty?
        id = queue.shift
        next if order.include?(id)

        order << id
        queue.concat(interface_ids(id, entries))
      end
      order
    end

    private

    def load_entries
      require "expressir"

      manifest = Expressir::SchemaManifest.from_file(
        File.expand_path(schema_manifest_file),
      )
      manifest.schemas.to_h { |entry| [entry.id, entry] }
    end

    # Interface (USE FROM / REFERENCE) schema ids declared by one schema.
    def interface_ids(id, entries)
      entry = entries.fetch(id) do
        raise SchemaNotFoundError,
              "schema #{id.inspect} (needed by publication " \
              "#{lead_id.inspect}) not found in #{schema_manifest_file}"
      end
      parsed = parse_entry(entry)
      schema = parsed.schemas.first
      Array(schema&.interfaces).filter_map { |interface| interface.schema&.id }.uniq
    end

    def parse_entry(entry)
      require "expressir"

      path = entry.path.to_s
      source = File.read(path, encoding: "UTF-8")
      cached = @cache&.fetch_parsed(source)
      return cached unless cached.nil?

      exp_file = Expressir::Express::Parser.from_file(path)
      @cache&.store_parsed(source, exp_file)
      exp_file
    end

    def build_schema(id, entries, output_path)
      entry = entries.fetch(id) do
        raise SchemaNotFoundError,
              "schema #{id.inspect} not found in #{schema_manifest_file}"
      end
      ExpressSchema.new(
        id: id, path: entry.path,
        output_path: output_path,
        is_standalone_file: true,
        profile: profile,
        cache: @cache,
      )
    end
  end
end
