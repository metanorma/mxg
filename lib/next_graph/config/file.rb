# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Config
    # One config file — input.yml, processes.yml, output.yml, or a
    # deliverable/output file: any subset of the declarations, plus
    # `include:` references to other config files that compose into this
    # one. A deliverable file includes the shared input.yml (and the
    # processes it needs) and declares its own outputs.
    class File < Lutaml::Model::Serializable
      include Originated

      attribute :schema_version, :string
      attribute :id, :string
      attribute :strict, :boolean
      attribute :includes, :string, collection: true
      attribute :source_root, :string
      attribute :data_sources, DataSource, collection: true
      attribute :components, Component, collection: true
      attribute :expansions, Expansion, collection: true
      attribute :models, Model, collection: true
      attribute :processes, Process, collection: true
      attribute :outputs, Output, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "id", to: :id
        map "strict", to: :strict
        map "include", to: :includes
        map "source_root", to: :source_root
        map "data_sources", to: :data_sources
        map "components", to: :components
        map "expansions", to: :expansions
        map "models", to: :models
        map "processes", to: :processes
        map "outputs", to: :outputs
      end
    end
  end
end
