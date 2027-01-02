# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A typed port declaration of processors.yml: the kinds it accepts or
    # produces, whether an input port is optional, and its description.
    class Port < Lutaml::Model::Serializable
      attribute :kind, :string, collection: true
      attribute :optional, :boolean
      attribute :description, :string

      key_value do
        map "kind", to: :kind
        map "optional", to: :optional
        map "description", to: :description
      end
    end
  end
end
