# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A method declaration of processors.yml: its description, the input
    # ports map, the output port map and the args map.
    class Method < Lutaml::Model::Serializable
      attribute :description, :string
      attribute :input, :hash
      attribute :output, :hash
      attribute :args, :hash

      key_value do
        map "description", to: :description
        map "input", to: :input
        map "output", to: :output
        map "args", to: :args
      end
    end
  end
end
