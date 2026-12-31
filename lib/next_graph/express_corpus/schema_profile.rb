# frozen_string_literal: true

module NextGraph
  module ExpressCorpus
    # Declares how a schema collection maps schema identifiers and paths
    # to export categories: the directory a projection file is written
    # under. ISO 10303 conventions (the `_arm`/`_mim` suffixes, the
    # `resources/` + `modules/` directory tree) are one profile among
    # many; a new collection's conventions are a new profile declaration.
    #
    # Rules are ordered: the first matching rule classifies the schema.
    # In the ISO 10303 profile the `/applications/` path rule precedes the
    # suffix rules so an AP publication's `_arm`/`_mim` schemas classify
    # as application protocols.
    class SchemaProfile
      # A single classification rule: `kind` is `:suffix` (matched against
      # the lowercased schema identifier) or `:path` (matched against the
      # schema file path); `pattern` is the string to match; `directory`
      # is the export category directory the rule produces.
      Rule = Struct.new(:kind, :pattern, :directory) do
        def match(schema_id, schema_path)
          case kind
          when :suffix
            schema_id.to_s.downcase.end_with?(pattern)
          when :path
            schema_path.to_s.include?(pattern)
          end
        end
      end

      attr_reader :id, :rules, :default_directory

      def initialize(id:, rules: [], default_directory: ".")
        @id = id
        @rules = rules.map(&:freeze).freeze
        @default_directory = default_directory
        freeze
      end

      # The export category directory the schema belongs to under this
      # profile.
      def directory_for(id:, path:)
        rules.each do |rule|
          return rule.directory if rule.match(id, path)
        end
        default_directory
      end

      ISO_10303 = new(
        id: "iso10303",
        rules: [
          Rule.new(:path, "/applications/", "applications"),
          Rule.new(:suffix, "_arm", "modules"),
          Rule.new(:suffix, "_mim", "modules"),
          Rule.new(:suffix, "_bom", "business_object_models"),
          Rule.new(:path, "/resources/", "resources"),
          Rule.new(:path, "/modules/", "modules"),
          Rule.new(:path, "/core_model/", "core_model"),
        ],
      )

      GENERIC = new(id: "generic")
      IFC = new(id: "ifc")

      REGISTRY = {
        "iso10303" => ISO_10303,
        "generic" => GENERIC,
        "ifc" => IFC,
      }.freeze

      def self.default
        fetch("iso10303")
      end

      def self.fetch(profile)
        return profile if profile.is_a?(SchemaProfile)
        return default if profile.nil? || profile.to_s.empty?

        REGISTRY.fetch(profile.to_s) do
          raise Error, "unknown schema profile #{profile.inspect} " \
                       "(registered: #{REGISTRY.keys.sort.join(', ')})"
        end
      end
    end
  end
end
