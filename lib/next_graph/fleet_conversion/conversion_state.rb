# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module FleetConversion
    # The persisted fleet conversion state: one TargetState per conversion
    # target, with per-package status, completion and resumable step records.
    class ConversionState < Lutaml::Model::Serializable
      attribute :schema_version, :string, default: FleetConversion::SCHEMA_VERSION
      attribute :targets, TargetState, collection: true, default: -> { [] }

      key_value do
        map "schema_version", to: :schema_version
        map "targets", to: :targets
      end

      def self.load(path)
        return new(schema_version: FleetConversion::SCHEMA_VERSION, targets: []) unless path && File.file?(path)

        from_json(File.read(path))
      end

      def target(id)
        Array(targets).find { |target| target.id.to_s == id.to_s }
      end

      def ensure_target(id, kind: nil)
        existing = target(id)
        if existing
          existing.kind = kind.to_s if existing.kind.to_s.empty? && !kind.to_s.empty?
          return existing
        end

        created = TargetState.new(id: id.to_s, kind: kind&.to_s,
                                  status: "pending", steps: [])
        targets << created
        created
      end

      def complete_targets
        Array(targets).select(&:complete?)
      end

      def failed_targets
        Array(targets).select(&:failed?)
      end

      def summary
        entries = Array(targets)
        {
          "targets" => entries.size,
          "complete" => entries.count(&:complete?),
          "failed" => entries.count(&:failed?),
          "pending" => entries.count do |entry|
            !entry.complete? && !entry.failed?
          end,
          "steps_done" => entries.sum(&:completed_steps),
          "steps_total" => entries.sum(&:total_steps),
        }
      end

      def report
        {
          "schema_version" => schema_version,
          "summary" => summary,
          "targets" => Array(targets).map(&:report),
        }
      end
    end
  end
end
