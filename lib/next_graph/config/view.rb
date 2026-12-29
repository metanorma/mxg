# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A view declaration of the composed build spec (#15): a named typed
    # query over the collection graph (the rendering configuration's view).
    class View < Lutaml::Model::Serializable
      include Originated

      attribute :name, :string
      attribute :description, :string
      attribute :query, :hash

      key_value do
        map "name", to: :name
        map "description", to: :description
        map "query", to: :query
      end
    end
  end
end
