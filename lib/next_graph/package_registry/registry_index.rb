# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  class PackageRegistry
    # The local registry index document (`registry.json`): the schema version
    # and every published PackageRelease, sorted by id and version.
    class RegistryIndex < Lutaml::Model::Serializable
      attribute :schema_version, :string, default: PackageRegistry::SCHEMA_VERSION
      attribute :packages, PackageRelease, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "packages", to: :packages
      end

      def [](id, version = nil)
        match = Array(packages).select { |entry| entry.id.to_s == id.to_s }
        return match.first if version.nil?

        match.find { |entry| entry.version.to_s == version.to_s }
      end

      def ids
        Array(packages).map(&:id).map(&:to_s).uniq.sort
      end

      def report
        {
          "schema_version" => schema_version,
          "packages" => Array(packages).map(&:report),
        }
      end
    end
  end
end
