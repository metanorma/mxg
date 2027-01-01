# frozen_string_literal: true

module NextGraph
  module FleetConversion
    # The fleet conversion plan: every manifest target with its package and
    # config mapping, the conversion steps (with persisted status when a
    # ConversionState is supplied), blockers and per-package completion.
    class ConversionPlan
      attr_reader :manifest, :state, :packages_root, :entries

      def initialize(manifest:, state: nil, packages_root: nil)
        @manifest = manifest
        @state = state
        @packages_root = packages_root ? File.expand_path(packages_root.to_s) : nil
        @entries = Array(manifest.targets).map { |target| plan_entry(target) }
      end

      def complete?
        entries.all?(&:complete?)
      end

      def entry(id)
        @entries.find { |item| item.id == id.to_s }
      end

      def summary
        {
          "targets" => entries.size,
          "complete" => entries.count(&:complete?),
          "failed" => entries.count(&:failed?),
          "pending" => entries.count { |item| !item.complete? && !item.failed? },
          "packaged" => entries.count(&:manifest_present?),
          "with_blockers" => entries.count { |item| !item.blockers.empty? },
        }
      end

      def report
        {
          "schema_version" => SCHEMA_VERSION,
          "packages_root" => @packages_root,
          "summary" => summary,
          "targets" => entries.map(&:report),
          "unmapped_samples" => Array(manifest.unmapped_samples).map(&:report),
        }.compact
      end

      private

      def plan_entry(target)
        package_path = @packages_root ?
          File.join(@packages_root, target.resolved_package_id) :
          nil
        target_state = @state&.target(target.id)
        steps = if target_state
                  planned_state_steps(target_state)
                elsif target.manifest?
                  manifest_steps(target)
                else
                  STEPS.map { |name| PlanStep.new(name: name) }
                end
        status = if target_state
                   target_state.status
                 elsif target.manifest?
                   "packaged"
                 else
                   "pending"
                 end
        detail = target_state&.detail || target.manifest_error
        layout_mapping = if target.manifest?
                           LayoutMapping.new(target: target,
                                             source_dir: target.source).report
                         end
        legacy_mapping = if !target.manifest? &&
                            File.directory?(target.legacy_source.to_s)
                           LegacyLayoutMapping.new(
                             source_dir: target.legacy_source,
                             id: target.resolved_package_id,
                           ).report
                         end
        PlanEntry.new(
          target: target,
          package_path: package_path,
          steps: steps,
          blockers: blockers_for(target),
          status: status,
          detail: detail,
          manifest_present: target.manifest?,
          manifest_path: target.manifest_path,
          manifest_error: target.manifest_error,
          declarations: target.declaration_report,
          layout_mapping: layout_mapping,
          legacy_mapping: legacy_mapping,
          signature: target_state&.signature,
        )
      end

      def planned_state_steps(target_state)
        STEPS.map do |name|
          step_state = target_state.step(name)
          PlanStep.new(
            name: name,
            status: step_state ? step_state.status : "pending",
            detail: step_state&.detail,
          )
        end
      end

      # A source that already carries a flavor.yaml manifest: the steps its
      # declarations cover are reported done, the rest remain pending.
      def manifest_steps(target)
        flags = manifest_step_flags(target)
        STEPS.map do |name|
          if flags[name]
            PlanStep.new(name: name, status: "done",
                         detail: "declared in existing flavor.yaml")
          else
            PlanStep.new(name: name)
          end
        end
      end

      def manifest_step_flags(target)
        declarations = target.declarations
        paths = if declarations.is_a?(FlavorDeclarations)
                  declarations.declared_paths.to_h
                else
                  {}
                end
        labels = if declarations.is_a?(FlavorDeclarations)
                   Array(declarations.labels)
                 else
                   []
                 end
        manifest_valid = target.manifest? && target.manifest_error.to_s.empty?
        {
          "ladl" => !paths["ladl"].to_s.empty? || !labels.empty?,
          "i18n" => !paths["i18n"].to_s.empty?,
          "boilerplate" => !paths["boilerplate"].to_s.empty?,
          "presentation" => !paths["presentation"].to_s.empty?,
          "outputs" => %w[site theme docx sts pdf epub assets].any? do |key|
            !paths[key].to_s.empty?
          end,
          "inputs" => !paths["inputs"].to_s.empty?,
          "model" => !paths["model"].to_s.empty?,
          "validation" => !paths["validation"].to_s.empty?,
          "manifest" => manifest_valid,
          "sign" => File.file?(File.join(target.source.to_s,
                                         SignedPackage::ENVELOPE_FILENAME)),
          "verify" => manifest_valid,
        }
      end

      def blockers_for(target)
        blockers = []
        unless !target.source.to_s.empty? && File.directory?(target.source.to_s)
          blockers << "source directory missing: #{target.source}"
        end
        if target.manifest? && !target.manifest_error.to_s.empty?
          blockers << "source manifest invalid: #{target.manifest_error}"
        end
        blockers << "missing package version" if target.version.to_s.strip.empty?
        blockers << "missing package name" if target.name.to_s.strip.empty?
        blockers << "missing package authors" if Array(target.authors).empty?
        blockers << "missing package license" if target.license.to_s.strip.empty?
        blockers << "missing package capabilities" if Array(target.capabilities).empty?
        blockers
      end
    end
  end
end
