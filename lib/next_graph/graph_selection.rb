# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # One selected or omitted target of a build: its target name, model kind
  # and the reason it is part of (or out of) the build.
  class GraphSelectionNode < Lutaml::Model::Serializable
    attribute :target, :string
    attribute :kind, :string
    attribute :source, :boolean, default: false
    attribute :reason, :string

    key_value do
      map "target", to: :target
      map "kind", to: :kind
      map "source", to: :source
      map "reason", to: :reason
    end
  end

  # One artifact (output.yml entry) selected for or omitted from a build.
  class GraphSelectionOutput < Lutaml::Model::Serializable
    attribute :id, :string
    attribute :kind, :string
    attribute :destination, :string
    attribute :reason, :string

    key_value do
      map "id", to: :id
      map "kind", to: :kind
      map "destination", to: :destination
      map "reason", to: :reason
    end
  end

  # The build selection: the requested outputs/targets, the selected DAG
  # nodes (with the reason each is included), the omitted targets (with the
  # reason each is left out) and the selected/omitted artifacts. Typed via
  # lutaml-model so the report serializes it without hand-written code.
  class GraphSelection < Lutaml::Model::Serializable
    SCHEMA_VERSION = "1"

    attribute :schema_version, :string
    attribute :requested, :string, collection: true
    attribute :selected, GraphSelectionNode, collection: true
    attribute :omitted, GraphSelectionNode, collection: true
    attribute :outputs_selected, GraphSelectionOutput, collection: true
    attribute :outputs_omitted, GraphSelectionOutput, collection: true

    key_value do
      map "schema_version", to: :schema_version
      map "requested", to: :requested
      map "selected", to: :selected
      map "omitted", to: :omitted
      map "outputs_selected", to: :outputs_selected
      map "outputs_omitted", to: :outputs_omitted
    end

    class << self
      # derive the selection from the resolved DAG and the full resolver
      # target/output sets; targets is the requested filter (nil/empty =
      # all artifacts)
      def build(resolver:, dag:, targets: nil)
        requested = Array(targets).map(&:to_s).reject(&:empty?)
        selected_ids = dag.order.map(&:to_s)
        roots = if requested.empty?
                  resolver.outputs.flat_map do |output|
                    output.required_targets.map(&:to_s)
                  end.uniq
                else
                  requested_roots(resolver, requested)
                end
        selected = dag.nodes.map do |node|
          selected_node(node, requested, roots)
        end
        omitted = resolver.targets.reject do |target|
          selected_ids.include?(target.id.to_s)
        end.map do |target|
          GraphSelectionNode.new(
            target: target.id.to_s, kind: target.kind.to_s,
            source: target.source?, reason: omitted_reason(requested),
          )
        end
        outputs_selected, outputs_omitted = outputs(resolver, requested)
        new(
          schema_version: SCHEMA_VERSION, requested: requested,
          selected: selected, omitted: omitted,
          outputs_selected: outputs_selected, outputs_omitted: outputs_omitted,
        )
      end

      private

      def selected_node(node, requested, roots)
        id = node.id.to_s
        reason = if requested.include?(id)
                   "requested"
                 elsif roots.include?(id)
                   "required-by-output"
                 else
                   "dependency"
                 end
        GraphSelectionNode.new(
          target: id, kind: node.kind.to_s, source: node.source?, reason: reason,
        )
      end

      def requested_roots(resolver, requested)
        requested.flat_map do |name|
          if (output = resolver.output(name))
            output.required_targets.map(&:to_s)
          elsif resolver.target(name)
            [name]
          else
            []
          end
        end.uniq
      end

      def omitted_reason(requested)
        requested.empty? ? "unreferenced" : "not-requested"
      end

      def outputs(resolver, requested)
        filter = requested.empty? ? nil : requested
        selected = []
        omitted = []
        resolver.outputs.each do |output|
          selected_entry = output_selection(output, filter)
          if selected_entry.nil?
            omitted << GraphSelectionOutput.new(
              id: output.id.to_s, kind: output.output_kind.to_s,
              destination: output.args["destination"].to_s,
              reason: "not-requested",
            )
          else
            selected << selected_entry
          end
        end
        [selected, omitted]
      end

      def output_selection(output, filter)
        id = output.id.to_s
        reason = if filter.nil?
                   "default"
                 elsif filter.include?(id)
                   "requested"
                 elsif (output.required_targets.map(&:to_s) & filter).any?
                   "required-target"
                 end
        return nil if reason.nil?

        GraphSelectionOutput.new(
          id: id, kind: output.output_kind.to_s,
          destination: output.args["destination"].to_s, reason: reason,
        )
      end
    end
  end
end
