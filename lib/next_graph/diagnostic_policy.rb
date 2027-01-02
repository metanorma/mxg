# frozen_string_literal: true

module NextGraph
  # Evaluate diagnostics against an ExecutionProfile and optional suppression
  # config. Suppression rules run before the profile; every diagnostic stays
  # in the evaluation (suppressed ones carry policy "suppressed" plus an
  # audit record). Actions: abort / fallback / warn / report / ignore.
  class DiagnosticPolicy
    EXIT_OK = 0
    EXIT_DIAGNOSTIC = 1
    EXIT_USAGE = 2
    EXIT_INTERNAL = 3

    Decision = Struct.new(:diagnostic, :action, :audit, keyword_init: true) do
      def abort?
        action == "abort"
      end

      def fallback?
        action == "fallback"
      end

      def warn?
        action == "warn"
      end

      def report?
        action == "report"
      end

      def ignore?
        action == "ignore"
      end

      def suppressed?
        diagnostic.suppressed? || !audit.nil?
      end
    end

    class Evaluation
      attr_reader :profile, :decisions, :audit, :suppression

      def initialize(profile:, decisions:, audit: [], suppression: nil)
        @profile = profile
        @decisions = decisions
        @audit = audit
        @suppression = suppression
        @max_errors_exceeded = compute_max_errors_exceeded
      end

      def diagnostics
        @decisions.map(&:diagnostic)
      end

      def empty?
        @decisions.empty?
      end

      def internal?
        diagnostics.any?(&:internal?)
      end

      def aborted?
        return true if @max_errors_exceeded

        @decisions.any?(&:abort?)
      end
      alias abort? aborted?

      def fallback?
        @decisions.any?(&:fallback?)
      end

      def direction(action)
        @decisions.select { |decision| decision.action == action }
      end

      def errors
        diagnostics.select { |diagnostic| diagnostic.error? && !diagnostic.suppressed? }
      end

      def warnings
        diagnostics.select { |diagnostic| diagnostic.warning? && !diagnostic.suppressed? }
      end

      def infos
        diagnostics.select { |diagnostic| diagnostic.info? && !diagnostic.suppressed? }
      end

      def suppressed
        diagnostics.select(&:suppressed?)
      end

      def max_errors_exceeded?
        @max_errors_exceeded
      end

      def exit_code
        return EXIT_INTERNAL if internal?
        return EXIT_DIAGNOSTIC if aborted? || fallback?

        EXIT_OK
      end

      def passed?
        exit_code.zero?
      end

      def counts
        {
          "fatal" => diagnostics.count { |d| d.level == "fatal" },
          "error" => diagnostics.count { |d| d.level == "error" },
          "warning" => diagnostics.count { |d| d.level == "warning" },
          "info" => diagnostics.count { |d| d.level == "info" },
          "suppressed" => suppressed.size,
          "total" => diagnostics.size,
        }
      end

      def counts_by_level
        diagnostics.group_by(&:level).transform_values(&:size)
      end

      def counts_by_code
        diagnostics.group_by(&:rule_id).transform_values(&:size)
      end

      def summary
        {
          "profile" => @profile.name,
          "exit_code" => exit_code,
          "aborted" => aborted?,
          "fallback" => fallback?,
          "counts" => counts,
          "by_level" => counts_by_level,
          "by_code" => counts_by_code,
          "audit" => @audit,
        }
      end

      private

      def compute_max_errors_exceeded
        limit = @profile.max_errors.to_i
        return false if limit <= 0

        count = @decisions.count do |decision|
          !decision.suppressed? && !decision.ignore? &&
            decision.diagnostic.severity.to_i <= 1
        end
        count > limit
      end
    end

    class << self
      def evaluate(profile_or_name, diagnostics, suppression: nil)
        profile = resolve_profile(profile_or_name)
        suppression = DiagnosticSuppression.from_config_value(suppression) if suppression.is_a?(String) || suppression.is_a?(Hash)
        decisions = []
        audit = []
        Array(diagnostics).each do |item|
          diagnostic = coerce(item)
          diagnostic, audit_entry = suppression ? suppression.apply(diagnostic) : [diagnostic, nil]
          audit << audit_entry if audit_entry
          action = action_for(profile, diagnostic)
          if action == "info" && !diagnostic.suppressed?
            diagnostic = diagnostic.copy(severity: 3, policy: "info")
            action = "report"
          end
          action = "ignore" if diagnostic.suppressed?
          decisions << Decision.new(diagnostic: diagnostic, action: action,
                                    audit: audit_entry)
        end
        Evaluation.new(profile: profile, decisions: decisions, audit: audit,
                       suppression: suppression)
      end

      def action_for(profile, diagnostic)
        profile.action_for(diagnostic)
      rescue StandardError
        "abort"
      end

      def coerce(item)
        return item if item.is_a?(Diagnostic)
        return Diagnostic.from_graph(item) if item.respond_to?(:code)

        raise ArgumentError, "not a diagnostic: #{item.class}"
      end

      def resolve_profile(profile_or_name)
        return profile_or_name if profile_or_name.is_a?(ExecutionProfile)

        ExecutionProfile.builtin((profile_or_name || "release").to_s)
      end
    end
  end
end
