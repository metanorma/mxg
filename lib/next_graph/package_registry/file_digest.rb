# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  class PackageRegistry
    # One payload file digest of a package provenance record.
    class FileDigest < Lutaml::Model::Serializable
      attribute :path, :string
      attribute :bytes, :integer
      attribute :sha256, :string

      key_value do
        map "path", to: :path
        map "bytes", to: :bytes
        map "sha256", to: :sha256
      end
    end
  end
end
