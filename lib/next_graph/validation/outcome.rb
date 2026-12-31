# frozen_string_literal: true

module NextGraph
  module Validation
    # The outcome of one validation gate: its typed report model, the
    # GraphDiagnostic findings, a one-line summary, the detail lines the
    # terminal channel prints, and the failure message when the gate does
    # not pass.
    class Outcome
      attr_reader :report, :diagnostics, :summary, :failure_message, :details

      def initialize(report:, diagnostics: [], summary: nil,
                     failure_message: nil, details: [])
        @report = report
        @diagnostics = Array(diagnostics)
        @summary = summary
        @failure_message = failure_message
        @details = Array(details)
      end

      def passed?
        diagnostics.none?(&:error?)
      end

      def text_lines
        [summary, *details].compact
      end
    end
  end
end
