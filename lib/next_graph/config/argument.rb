# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # An args schema declaration of processors.yml: the arg type, its
    # default, the enum values and its description.
    class Argument < Lutaml::Model::Serializable
      attribute :type, :string
      attribute :default, Value
      attribute :allowed_values, :string, collection: true
      attribute :description, :string

      key_value do
        map "type", to: :type
        map "default", to: :default
        map "values", to: :allowed_values
        map "description", to: :description
      end
    end
  end
end
