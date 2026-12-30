# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  class PackageRegistry
    # The provenance record of one resolved package: its identity/checksum
    # facts, verification outcome, the manifest's upstream provenance
    # (FlavorPackage provenance) and the per-file SHA-256 digests of its
    # stored payload.
    class PackageProvenance < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :version, :string
      attribute :kind, :string
      attribute :lifecycle, :string
      attribute :checksum, :string
      attribute :manifest_checksum, :string
      attribute :signed, :boolean
      attribute :verified, :boolean
      attribute :package_path, :string
      attribute :source, :string
      attribute :source_gem, :string
      attribute :source_version, :string
      attribute :source_repository, :string
      attribute :source_revision, :string
      attribute :source_path, :string
      attribute :files, FileDigest, collection: true, default: -> { [] }

      key_value do
        map "id", to: :id
        map "version", to: :version
        map "kind", to: :kind
        map "lifecycle", to: :lifecycle
        map "checksum", to: :checksum
        map "manifest_checksum", to: :manifest_checksum
        map "signed", to: :signed
        map "verified", to: :verified
        map "package_path", to: :package_path
        map "source", to: :source
        map "source_gem", to: :source_gem
        map "source_version", to: :source_version
        map "source_repository", to: :source_repository
        map "source_revision", to: :source_revision
        map "source_path", to: :source_path
        map "files", to: :files
      end

      def report
        {
          "id" => id,
          "version" => version,
          "kind" => kind,
          "lifecycle" => lifecycle,
          "checksum" => checksum,
          "manifest_checksum" => manifest_checksum,
          "signed" => signed == true,
          "verified" => verified == true,
          "package_path" => package_path,
          "source" => source,
          "source_gem" => source_gem,
          "source_version" => source_version,
          "source_repository" => source_repository,
          "source_revision" => source_revision,
          "source_path" => source_path,
          "files" => Array(files).map do |file|
            { "path" => file.path, "bytes" => file.bytes, "sha256" => file.sha256 }
          end,
        }.compact
      end
    end
  end
end
