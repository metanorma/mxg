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
    end
  end
end
