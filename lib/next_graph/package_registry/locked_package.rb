# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  class PackageRegistry
    # One pinned package of a PackageLock: the exact id, version, lifecycle,
    # checksum, signed manifest digest, relative payload path and signature
    # flag a build was locked to.
    class LockedPackage < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :version, :string
      attribute :kind, :string
      attribute :lifecycle, :string
      attribute :checksum_algorithm, :string, default: PackageRegistry::CHECKSUM_ALGORITHM
      attribute :checksum, :string
      attribute :manifest_checksum, :string
      attribute :signed, :boolean
      attribute :path, :string

      key_value do
        map "id", to: :id
        map "version", to: :version
        map "kind", to: :kind
        map "lifecycle", to: :lifecycle
        map "checksum_algorithm", to: :checksum_algorithm
        map "checksum", to: :checksum
        map "manifest_checksum", to: :manifest_checksum
        map "signed", to: :signed
        map "path", to: :path
      end

      def report
        {
          "id" => id,
          "version" => version,
          "kind" => kind,
          "lifecycle" => lifecycle,
          "checksum_algorithm" => checksum_algorithm,
          "checksum" => checksum,
          "manifest_checksum" => manifest_checksum,
          "signed" => signed == true,
          "path" => path,
        }.compact
      end
    end
  end
end
