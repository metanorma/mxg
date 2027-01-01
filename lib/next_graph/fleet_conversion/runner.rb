# frozen_string_literal: true

module NextGraph
  module FleetConversion
    # The resumable fleet conversion runner: executes the conversion steps of
    # every manifest target into the packages root and persists per-target,
    # per-step state after each step. A run resumed from the state skips
    # completed steps whose input and output digests still match, retries
    # failed/pending steps and updates per-package status and completion.
    # With a signer the converted packages are signed (#49) and verified
    # against the trust policy; without one the sign step is skipped.
    class Runner
      attr_reader :manifest, :packages_root, :state_path, :state, :signer,
                  :trust_policy, :signed_at

      def initialize(manifest:, packages_root:, state_path: nil, state: nil,
                     signer: nil, trust_policy: nil, signed_at: nil)
        @manifest = manifest
        @packages_root = File.expand_path(packages_root.to_s)
        @state_path = state_path
        @state = state || FleetConversion.load_state(state_path)
        @signer = signer
        @trust_policy = trust_policy
        @signed_at = signed_at
      end

      def run
        Array(manifest.targets).each do |target|
          run_target(target)
        end
        save_state
        state
      end

      def plan
        ConversionPlan.new(manifest: manifest, state: state,
                           packages_root: packages_root)
      end

      private

      def run_target(target)
        target_state = state.ensure_target(target.id, kind: target.kind)
        STEPS.each do |step|
          ensure_step_state(target_state, step)
        end
        source_dir = target.source.to_s
        unless File.directory?(source_dir)
          fail_target(target_state, "source directory missing: #{source_dir}")
          save_state
          return
        end

        package_dir = File.join(packages_root, target.resolved_package_id)
        converter = Converter.new(target: target, source_dir: source_dir,
                                  package_dir: package_dir, signer: signer,
                                  trust_policy: trust_policy,
                                  signed_at: signed_at)
        failure = nil
        STEPS.each do |step|
          step_state = ensure_step_state(target_state, step)
          digest = converter.input_digest(step)
          next if resumable?(converter, step_state, digest)

          step_state.input_digest = digest
          begin
            outcome = converter.execute(step)
            step_state.status = outcome.status
            step_state.detail = outcome.detail
            step_state.outputs = Array(outcome.outputs).map(&:to_s)
            step_state.output_digest = outcome.output_digest
          rescue GraphError, SystemCallError, ArgumentError => e
            step_state.status = "failed"
            step_state.detail = e.message
            failure = "#{step} failed: #{e.message}"
            save_state
            break
          end
          save_state
        end

        target_state.package_path = package_dir
        target_state.package_checksum = if File.directory?(package_dir)
                                          GraphCanonical.directory_sha256(package_dir)
                                        end
        target_state.signature = FleetConversion.signature_state(package_dir)
        if failure
          target_state.status = "failed"
          target_state.detail = failure
        else
          target_state.status = "complete"
          target_state.detail = "converted #{STEPS.size} step(s)"
        end
        save_state
      end

      def fail_target(target_state, message)
        target_state.status = "failed"
        target_state.detail = message
        target_state.package_checksum = nil
      end

      def ensure_step_state(target_state, name)
        existing = target_state.step(name)
        return existing if existing

        created = StepState.new(name: name.to_s, status: "pending",
                                outputs: [])
        target_state.steps << created
        created
      end

      # a completed step resumes when its inputs still match and its recorded
      # outputs still exist with the recorded content digest
      def resumable?(converter, step_state, digest)
        return false unless step_state.done?
        return false unless step_state.input_digest.to_s == digest.to_s

        outputs = Array(step_state.outputs).map(&:to_s)
        return true if outputs.empty?

        rows = outputs.map do |relative|
          path = File.join(converter.package_dir, relative)
          return false unless File.file?(path)

          [relative, GraphCanonical.file_sha256(path)]
        end
        GraphCanonical.digest(rows) == step_state.output_digest.to_s
      end

      def save_state
        return unless state_path

        FleetConversion.write_json(state_path, state)
      end
    end
  end
end
