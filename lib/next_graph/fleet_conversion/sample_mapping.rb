# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module FleetConversion
    # One mn-samples repository mapped to a target package: the repository
    # name and path, its MXG configuration files (relative paths) and the
    # document classes (`:mn-document-class:`) its documents declare.
    class SampleMapping < Lutaml::Model::Serializable
      attribute :repo, :string
      attribute :path, :string
      attribute :configs, :string, collection: true, default: -> { [] }
      attribute :document_classes, :string, collection: true, default: -> { [] }

      key_value do
        map "repo", to: :repo
        map "path", to: :path
        map "configs", to: :configs
        map "document_classes", to: :document_classes
      end

      def report
        {
          "repo" => repo,
          "path" => path,
          "configs" => Array(configs),
          "document_classes" => Array(document_classes),
        }
      end
    end
  end
end
