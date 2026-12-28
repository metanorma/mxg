# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A processor declaration of processors.yml: its name, description and
    # its methods (method name → method declaration).
    class Processor < Lutaml::Model::Serializable
      attribute :name, :string
      attribute :description, :string
      attribute :method_declarations, :hash

      key_value do
        map "name", to: :name
        map "description", to: :description
        map "methods", to: :method_declarations
      end
    end
  end
end
