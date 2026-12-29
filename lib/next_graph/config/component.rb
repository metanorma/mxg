# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # A reusable graph component — a parameterized subgraph with typed
    # input ports, local models and processes, and named output ports that
    # point at local target names. Instances are created by config
    # `expansions:`; every local target/process id is qualified by the
    # instance id on expansion.
    class Component < Lutaml::Model::Serializable
      include Originated

      attribute :id, :string
      attribute :inputs, :hash
      attribute :outputs, :hash
      attribute :models, Model, collection: true
      attribute :processes, Process, collection: true

      key_value do
        map "id", to: :id
        map "inputs", to: :inputs
        map "outputs", to: :outputs
        map "models", to: :models
        map "processes", to: :processes
      end

      # the declared input ports as typed Config::Port declarations
      def input_ports
        (inputs || {}).each_with_object({}) do |(name, declaration), memo|
          memo[name.to_s] = if declaration.is_a?(Port)
                              declaration
                            else
                              Port.from_hash(declaration || {})
                            end
        end
      end
    end
  end
end
