# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Agent
    # One route of an emitted artifact: the entry id and the path the layout
    # assigned it.
    class RouteSummary < Lutaml::Model::Serializable
      attribute :entry_id, :string
      attribute :path, :string

      key_value do
        map "entry_id", to: :entry_id
        map "path", to: :path
      end
    end

    # One emission of a projection's OutputModel: artifact kind, layout,
    # destination, profile, path template, entry ids and the routes.
    class EmissionSummary < Lutaml::Model::Serializable
      attribute :kind, :string
      attribute :layout, :string
      attribute :destination, :string
      attribute :profile, :string
      attribute :path_template, :string
      attribute :entry_ids, :string, collection: true, default: -> { [] }
      attribute :routes, RouteSummary, collection: true, default: -> { [] }

      key_value do
        map "kind", to: :kind
        map "layout", to: :layout
        map "destination", to: :destination
        map "profile", to: :profile
        map "path_template", to: :path_template
        map "entry_ids", to: :entry_ids
        map "routes", to: :routes
      end

      def self.from_emission(emission)
        new(
          kind: emission.kind,
          layout: emission.layout,
          destination: emission.destination,
          profile: emission.profile,
          path_template: emission.path_template,
          entry_ids: emission.entry_ids,
          routes: Array(emission.routes).map do |route|
            RouteSummary.new(entry_id: route.entry_id, path: route.path)
          end,
        )
      end
    end

    # The typed summary of a projection Evaluator result: the OutputModel's
    # identity (name, checksum), its selected entries as node views, its
    # emissions, bound parameters, stages, label/presentation/fidelity
    # bindings and the evaluation lineage.
    class OutputModelSummary < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :name, :string
      attribute :checksum, :string
      attribute :entries, NodeView, collection: true, default: -> { [] }
      attribute :emissions, EmissionSummary, collection: true, default: -> { [] }
      attribute :parameters, :hash
      attribute :stages, :string, collection: true, default: -> { [] }
      attribute :label, :hash
      attribute :presentations, :hash, collection: true, default: -> { [] }
      attribute :fidelity, :hash
      attribute :lineage, :hash

      key_value do
        map "schema_version", to: :schema_version
        map "name", to: :name
        map "checksum", to: :checksum
        map "entries", to: :entries
        map "emissions", to: :emissions
        map "parameters", to: :parameters
        map "stages", to: :stages
        map "label", to: :label
        map "presentations", to: :presentations
        map "fidelity", to: :fidelity
        map "lineage", to: :lineage
      end

      def self.from_result(result, records: {})
        model = result.output_model
        new(
          schema_version: model.schema_version,
          name: model.name,
          checksum: model.checksum,
          entries: model.entries.map { |entry| NodeView.from_entry(entry, records: records) },
          emissions: model.emissions.map { |emission| EmissionSummary.from_emission(emission) },
          parameters: model.parameters,
          stages: model.stages,
          label: model.label,
          presentations: model.presentations,
          fidelity: model.fidelity,
          lineage: result.lineage,
        )
      end
    end
  end
end
