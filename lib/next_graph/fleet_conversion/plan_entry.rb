# frozen_string_literal: true

module NextGraph
  module FleetConversion
    # One target of a conversion plan: the package identity, source,
    # mn-samples/config mapping, per-step status, completion and blockers
    # (missing source or incomplete package metadata).
    class PlanEntry
      attr_reader :target, :package_path, :steps, :blockers, :status, :detail,
                  :manifest_present, :manifest_path, :manifest_error,
                  :declarations, :layout_mapping, :legacy_mapping, :signature

      def initialize(target:, package_path: nil, steps: [], blockers: [],
                     status: "pending", detail: nil, manifest_present: false,
                     manifest_path: nil, manifest_error: nil,
                     declarations: nil, layout_mapping: nil,
                     legacy_mapping: nil, signature: nil)
        @target = target
        @package_path = package_path
        @steps = Array(steps)
        @blockers = Array(blockers)
        @status = status.to_s
        @detail = detail
        @manifest_present = manifest_present == true
        @manifest_path = manifest_path
        @manifest_error = manifest_error
        @declarations = declarations
        @layout_mapping = layout_mapping
        @legacy_mapping = legacy_mapping
        @signature = signature
      end

      def manifest_present?
        @manifest_present
      end

      def signed?
        signature.is_a?(TargetSignature) && signature.valid?
      end

      def packaged?
        @status == "packaged" || complete?
      end

      def id
        target.id.to_s
      end

      def package_id
        target.resolved_package_id
      end

      def source_present?
        !target.source.to_s.empty? && File.directory?(target.source.to_s)
      end

      def complete?
        @status == "complete"
      end

      def failed?
        @status == "failed"
      end

      def based_on_state?
        !@detail.nil? || @status != "pending" || @steps.any? { |step| step.status != "pending" }
      end

      def completed_steps
        @steps.count(&:done?)
      end

      def total_steps
        @steps.size
      end

      def completion
        return 0 if total_steps.zero?

        (completed_steps * 100 / total_steps)
      end

      def config_refs
        target.config_refs
      end

      def report
        {
          "id" => id,
          "kind" => target.kind,
          "package_id" => package_id,
          "gem" => target.gem,
          "name" => target.name,
          "version" => target.version,
          "base_flavor" => target.base_flavor,
          "source" => target.source,
          "source_kind" => target.source_kind,
          "source_present" => source_present?,
          "package_path" => package_path,
          "status" => status,
          "detail" => detail,
          "complete" => complete?,
          "packaged" => packaged?,
          "manifest_present" => manifest_present?,
          "manifest_path" => manifest_path,
          "manifest_error" => manifest_error,
          "signed" => signed?,
          "signature" => signature&.to_report,
          "declarations" => declarations,
          "layout_mapping" => layout_mapping,
          "legacy_mapping" => legacy_mapping,
          "completed_steps" => completed_steps,
          "total_steps" => total_steps,
          "completion" => completion,
          "samples" => Array(target.samples).map(&:report),
          "configs" => config_refs,
          "blockers" => blockers,
          "steps" => steps.map(&:report),
        }.compact
      end
    end
  end
end
