# frozen_string_literal: true

module NextGraph
  module Terminology
    # The STANDOC_27 term-reference integrity gate: metanorma exits 0 even
    # when term references fail to resolve, so the compile log is scanned
    # for the unresolved-reference rows. The deduplicated dataset baselines
    # at 1 residual miss; the flood class is four orders of magnitude
    # above, so the gate fails when the count exceeds 100
    # (`count > max`).
    class TermReferenceGate
      GATE_NAME = "term-reference"
      DEFAULT_BASELINE = 1
      DEFAULT_MAX = 100

      # Literal from the metanorma compile log (STANDOC_27 message).
      UNRESOLVED_PATTERN = /Term reference to .* is not defined in document/

      attr_reader :log_file, :baseline, :max

      def initialize(log_file, baseline: DEFAULT_BASELINE, max: DEFAULT_MAX)
        @log_file = log_file
        @baseline = baseline
        @max = max
      end

      # @return [GateReport]
      def check
        unless File.file?(log_file.to_s)
          raise Error, "term-reference-gate: compile log not found: #{log_file}"
        end

        count = count_unresolved
        violations = if count > max
                       ["term-reference flood: #{count} unresolved references " \
                        "(baseline #{baseline}, gate > #{max}; STANDOC_27)"]
                     else
                       []
                     end
        GateReport.new(
          gate: GATE_NAME,
          passed: violations.empty?,
          count: count,
          baseline: baseline,
          max: max,
          violations: violations,
        )
      end

      private

      def count_unresolved
        File.read(log_file.to_s, encoding: "UTF-8")
          .each_line.count { |line| line.match?(UNRESOLVED_PATTERN) }
      end
    end
  end
end
