# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  class PackageRegistry
    # One published package version in the registry index: identity, kind,
    # lifecycle metadata, the payload directory checksum, the signed manifest
    # digest (when the package carries a signed envelope) and the relative
    # payload path.
    class PackageRelease < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :version, :string
      attribute :kind, :string
      attribute :name, :string
      attribute :lifecycle, :string
      attribute :capabilities, :string, collection: true, default: -> { [] }
      attribute :checksum_algorithm, :string, default: PackageRegistry::CHECKSUM_ALGORITHM
      attribute :checksum, :string
      attribute :manifest_checksum, :string
      attribute :signed, :boolean
      attribute :path, :string

      key_value do
        map "id", to: :id
        map "version", to: :version
        map "kind", to: :kind
        map "name", to: :name
        map "lifecycle", to: :lifecycle
        map "capabilities", to: :capabilities
        map "checksum_algorithm", to: :checksum_algorithm
        map "checksum", to: :checksum
        map "manifest_checksum", to: :manifest_checksum
        map "signed", to: :signed
        map "path", to: :path
      end

      def prerelease?
        Version.prerelease?(version)
      end

      def deprecated?
        %w[deprecated archived].include?(lifecycle.to_s)
      end

      def report
        {
          "id" => id,
          "version" => version,
          "kind" => kind,
          "name" => name,
          "lifecycle" => lifecycle,
          "capabilities" => Array(capabilities),
          "checksum_algorithm" => checksum_algorithm,
          "checksum" => checksum,
          "manifest_checksum" => manifest_checksum,
          "signed" => signed == true,
          "path" => path,
          "prerelease" => prerelease?,
          "deprecated" => deprecated?,
        }.compact
      end
    end
  end
end
