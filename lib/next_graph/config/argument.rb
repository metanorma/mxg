# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # An args schema declaration of processors.yml: the arg type, its
    # default, the enum values, whether it is a collection, the nested
    # properties of an object arg, and its description.
    class Argument < Lutaml::Model::Serializable
      attribute :type, :string
      attribute :default, Value
      attribute :allowed_values, :string, collection: true
      attribute :description, :string
      attribute :collection, :boolean
      attribute :properties, :hash

      key_value do
        map "type", to: :type
        map "default", to: :default
        map "values", to: :allowed_values
        map "description", to: :description
        map "collection", to: :collection
        map "properties", to: :properties
      end
    end
  end
end
