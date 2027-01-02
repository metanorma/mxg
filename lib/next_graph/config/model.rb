# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A model node of processes.yml `models:` — the produced target and its
    # kind, optionally with nested child targets.
    class Model < Lutaml::Model::Serializable
      include Originated

      attribute :id, :string
      attribute :kind, :string
      attribute :config_attributes, :hash
      attribute :aliases, :string, collection: true
      attribute :children, self, collection: true

      key_value do
        map "id", to: :id
        map "kind", to: :kind
        map "attributes", to: :config_attributes
        map "aliases", to: :aliases
        map "children", to: :children
      end
    end
  end
end
