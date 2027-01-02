# frozen_string_literal: true

module NextGraph
  module FleetConversion
    # One step of a conversion plan: the step name and its status (from the
    # persisted state when present, otherwise pending).
    class PlanStep
      attr_reader :name, :status, :detail

      def initialize(name:, status: "pending", detail: nil)
        @name = name.to_s
        @status = status.to_s
        @detail = detail
      end

      def done?
        %w[done skipped].include?(@status)
      end

      def failed?
        @status == "failed"
      end

      def report
        {
          "name" => @name,
          "status" => @status,
          "detail" => @detail,
        }.compact
      end
    end
  end
end
