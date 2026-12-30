# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module FleetConversion
    # The resumable conversion status of one step: pending/done/skipped/
    # failed, the input digest that produced it, the output digest and the
    # relative output paths so a resumed run can skip a step whose inputs and
    # outputs still match.
    class StepState < Lutaml::Model::Serializable
      attribute :name, :string
      attribute :status, :string, default: "pending"
      attribute :detail, :string
      attribute :input_digest, :string
      attribute :output_digest, :string
      attribute :outputs, :string, collection: true, default: -> { [] }

      key_value do
        map "name", to: :name
        map "status", to: :status
        map "detail", to: :detail
        map "input_digest", to: :input_digest
        map "output_digest", to: :output_digest
        map "outputs", to: :outputs
      end

      def done?
        %w[done skipped].include?(status.to_s)
      end

      def failed?
        status.to_s == "failed"
      end

      def report
        {
          "name" => name,
          "status" => status,
          "detail" => detail,
          "input_digest" => input_digest,
          "output_digest" => output_digest,
          "outputs" => Array(outputs),
        }.compact
      end
    end
  end
end
