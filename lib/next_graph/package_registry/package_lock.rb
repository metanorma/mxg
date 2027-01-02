# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  class PackageRegistry
    # The package lockfile document: the exact resolved package pins a build
    # was made from, reproducible offline without consulting the registry
    # index.
    class PackageLock < Lutaml::Model::Serializable
      attribute :schema_version, :string, default: PackageRegistry::SCHEMA_VERSION
      attribute :packages, LockedPackage, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "packages", to: :packages
      end

      def self.load_file(path)
        from_json(File.read(path))
      end

      def [](id)
        Array(packages).find { |entry| entry.id.to_s == id.to_s }
      end

      def ids
        Array(packages).map(&:id).map(&:to_s)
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
