# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Projection
    # A named registered transform declaration (derive stage): the transform
    # name and its typed parameters (validated against the transform's
    # parameter schema).
    class TransformDeclaration < Lutaml::Model::Serializable
      include NextGraph::Config::Originated

      attribute :name, :string
      attribute :parameters, :hash

      key_value do
        map "name", to: :name
        map "parameters", to: :parameters
      end
    end

    # The compose stage: ordered spine traversal, include/exclude kinds,
    # derived context (ancestors / address / title) and subtree collapse.
    class Compose < Lutaml::Model::Serializable
      ORDERS = %w[source spine].freeze

      attribute :order, :string, default: "source"
      attribute :context, :boolean, default: true
      attribute :include_kinds, :string, collection: true, default: -> { [] }
      attribute :exclude_kinds, :string, collection: true, default: -> { [] }
      attribute :collapse_kinds, :string, collection: true, default: -> { [] }

      key_value do
        map "order", to: :order
        map "context", to: :context
        map "include_kinds", to: :include_kinds
        map "exclude_kinds", to: :exclude_kinds
        map "collapse_kinds", to: :collapse_kinds
      end

      def context_enabled?
        context != false
      end

      def report
        {
          "order" => order,
          "context" => context_enabled?,
          "include_kinds" => Array(include_kinds),
          "exclude_kinds" => Array(exclude_kinds),
          "collapse_kinds" => Array(collapse_kinds),
        }
      end
    end

    # A profile binding: a profile reference for label (LADL label style) or
    # present (presentation profile per output kind).
    class ProfileBinding < Lutaml::Model::Serializable
      attribute :profile, :string
      attribute :kind, :string
      attribute :style, :string

      key_value do
        map "profile", to: :profile
        map "kind", to: :kind
        map "style", to: :style
      end

      def report
        {
          "profile" => profile,
          "kind" => kind,
          "style" => style,
        }.compact
      end
    end

    # The emit stage: artifact kind + layout + destination (+ optional
    # profile and path template); one emit per artifact kind emitted from
    # the same entries.
    class Emit < Lutaml::Model::Serializable
      attribute :kind, :string
      attribute :layout, :string, default: "one-entry-per-route"
      attribute :destination, :string
      attribute :profile, :string
      attribute :path_template, :string, default: "{slug}.html"
      attribute :group_by, :string

      key_value do
        map "kind", to: :kind
        map "layout", to: :layout
        map "destination", to: :destination
        map "profile", to: :profile
        map "path_template", to: :path_template
        map "group_by", to: :group_by
      end

      def report
        {
          "kind" => kind,
          "layout" => layout,
          "destination" => destination,
          "profile" => profile,
          "path_template" => path_template,
          "group_by" => group_by,
        }.compact
      end
    end

    # A projection's fidelity contract: what node identities, anchors, links,
    # text and semantics it preserves, and what reshaping it allows — parity
    # is declared rather than assumed.
    class Fidelity < Lutaml::Model::Serializable
      # the declared preservation dimensions and allowed reshapings
      PRESERVES = %w[ids addresses anchors links titles variants semantics].freeze
      ALLOWS = %w[route-splitting context-duplication subtree-collapse
                  reordering field-projection].freeze

      attribute :preserves, :string, collection: true, default: -> { [] }
      attribute :allows, :string, collection: true, default: -> { [] }
      attribute :description, :string

      key_value do
        map "preserves", to: :preserves
        map "allows", to: :allows
        map "description", to: :description
      end

      def preserves?(dimension)
        Array(preserves).map(&:to_s).include?(dimension.to_s)
      end

      def allows?(reshape)
        Array(allows).map(&:to_s).include?(reshape.to_s)
      end

      def report
        {
          "preserves" => Array(preserves),
          "allows" => Array(allows),
          "description" => description,
        }.compact
      end
    end

    # The projection definition — every stage declared as data: select
    # (typed query), compose, derive (registered transforms), label (LADL
    # binding), present (presentation profile bindings), emit (artifact
    # kinds/layouts/destinations) and the fidelity contract.
    class Definition < Lutaml::Model::Serializable
      include NextGraph::Config::Originated

      attribute :schema_version, :string, default: "1"
      attribute :name, :string
      attribute :description, :string
      attribute :parameters, Parameter, collection: true, default: -> { [] }
      attribute :select, Query
      attribute :compose, Compose
      attribute :derives, TransformDeclaration, collection: true, default: -> { [] }
      attribute :label, ProfileBinding
      attribute :present, ProfileBinding, collection: true, default: -> { [] }
      attribute :emits, Emit, collection: true, default: -> { [] }
      attribute :fidelity, Fidelity

      key_value do
        map "schema_version", to: :schema_version
        map "name", to: :name
        map "description", to: :description
        map "parameters", to: :parameters
        map "select", to: :select
        map "compose", to: :compose
        map "derive", to: :derives
        map "label", to: :label
        map "present", to: :present
        map "emit", to: :emits
        map "fidelity", to: :fidelity
      end

      # the declarative definition as data (used for lineage/digests)
      def report
        {
          "schema_version" => schema_version,
          "name" => name,
          "description" => description,
          "parameters" => Array(parameters).map { |parameter| parameter_report(parameter) },
          "select" => query_report(select),
          "compose" => compose&.report,
          "derive" => Array(derives).map do |derive|
            {
              "name" => derive.name,
              "parameters" => GraphCanonical.value(derive.parameters || {}),
            }
          end,
          "label" => label&.report,
          "present" => Array(present).map(&:report),
          "emit" => Array(emits).map(&:report),
          "fidelity" => fidelity&.report,
        }.compact
      end

      private

      def parameter_report(parameter)
        {
          "name" => parameter.name,
          "type" => parameter.type,
          "default" => parameter.default,
          "values" => Array(parameter.allowed_values),
          "description" => parameter.description,
        }.compact
      end

      def query_report(query)
        return nil unless query

        {
          "kind" => query.kind,
          "ids" => Array(query.ids),
          "ancestor_kinds" => Array(query.ancestor_kinds),
          "depth" => query.depth,
          "metadata" => GraphCanonical.value(query.metadata || {}),
          "predicates" => Array(query.predicates).map do |predicate|
            {
              "field" => predicate.field,
              "operator" => predicate.operator,
              "value" => predicate.value,
              "values" => Array(predicate.values),
            }.compact
          end,
          "variant" => query.variant_filter,
        }.compact
      end
    end
  end
end
