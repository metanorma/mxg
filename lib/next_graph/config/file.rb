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
      attribute :execution_profile, :string
      attribute :diagnostics, ExecutionProfile
      attribute :includes, :string, collection: true
      attribute :source_root, :string
      attribute :data_sources, DataSource, collection: true
      attribute :components, Component, collection: true
      attribute :expansions, Expansion, collection: true
      attribute :models, Model, collection: true
      attribute :processes, Process, collection: true
      attribute :outputs, Output, collection: true
      attribute :views, View, collection: true
      attribute :layouts, Layout, collection: true
      attribute :profiles, Profile, collection: true
      attribute :site, Site
      attribute :variants, :hash
      attribute :parameters, Projection::Parameter, collection: true
      attribute :transforms, Projection::TransformDeclaration, collection: true
      attribute :projections, Projection::Definition, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "id", to: :id
        map "strict", to: :strict
        map "execution_profile", to: :execution_profile
        map "diagnostics", to: :diagnostics
        map "include", to: :includes
        map "source_root", to: :source_root
        map "data_sources", to: :data_sources
        map "components", to: :components
        map "expansions", to: :expansions
        map "models", to: :models
        map "processes", to: :processes
        map "outputs", to: :outputs
        map "views", to: :views
        map "layouts", to: :layouts
        map "profiles", to: :profiles
        map "site", to: :site
        map "variants", to: :variants
        map "parameters", to: :parameters
        map "transforms", to: :transforms
        map "projections", to: :projections
      end
    end
  end
end
