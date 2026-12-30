# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module FleetConversion
    # The conversion status of one target package: its overall status, the
    # package directory and checksum, and the per-step states.
    class TargetState < Lutaml::Model::Serializable
      attribute :id, :string
      attribute :status, :string, default: "pending"
      attribute :detail, :string
      attribute :package_path, :string
      attribute :package_checksum, :string
      attribute :steps, StepState, collection: true, default: -> { [] }

      key_value do
        map "id", to: :id
        map "status", to: :status
        map "detail", to: :detail
        map "package_path", to: :package_path
        map "package_checksum", to: :package_checksum
        map "steps", to: :steps
      end

      def step(name)
        Array(steps).find { |item| item.name.to_s == name.to_s }
      end

      def complete?
        status.to_s == "complete"
      end

      def failed?
        status.to_s == "failed"
      end

      def completed_steps
        Array(steps).count(&:done?)
      end

      def total_steps
        Array(steps).size
      end

      def completion
        return 0 if total_steps.zero?

        (completed_steps * 100 / total_steps)
      end

      def report
        {
          "id" => id,
          "status" => status,
          "detail" => detail,
          "package_path" => package_path,
          "package_checksum" => package_checksum,
          "completed_steps" => completed_steps,
          "total_steps" => total_steps,
          "completion" => completion,
          "steps" => Array(steps).map(&:report),
        }.compact
      end
    end
  end
end
