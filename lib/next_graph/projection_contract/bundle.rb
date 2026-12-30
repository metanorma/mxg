# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  class ProjectionContract
    # The portable contract bundle document: the projection definition, the
    # collection graph (nodes/relations/metadata), the parameter bindings and
    # the profile references. Serialized/deserialized through lutaml-model;
    # the same JSON document is read by the TypeScript runtime.
    class Bundle < Lutaml::Model::Serializable
      attribute :schema_version, :string, default: "1"
      attribute :definition, Projection::Definition
      attribute :graph, :hash
      attribute :parameters, :hash
      attribute :profiles, :hash

      json do
        map "schema_version", to: :schema_version
        map "definition", to: :definition
        map "graph", to: :graph
        map "parameters", to: :parameters
        map "profiles", to: :profiles
      end

      key_value do
        map "schema_version", to: :schema_version
        map "definition", to: :definition
        map "graph", to: :graph
        map "parameters", to: :parameters
        map "profiles", to: :profiles
      end
    end
  end
end
