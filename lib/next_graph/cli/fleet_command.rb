# frozen_string_literal: true

require "thor"
require "json"

module NextGraph
  # `mxg fleet ...` (#51): fleet conversion and rollout commands over the
  # flavor and taste sources — plan, convert (optionally signing every
  # converted package and publishing it to a local package registry),
  # report the rollout against the flavor roster, and verify the converted
  # signed packages.
  #
  #   mxg fleet plan   [ROOTS] [--manifest FILE] [--packages-root DIR] [--json]
  #   mxg fleet run    [ROOTS] --packages-root DIR [--state FILE]
  #                    [--trust-policy FILE] [--sign] [--signing-key ID]
  #                    [--signed-at TIME] [--registry DIR] [--json]
  #   mxg fleet status --state FILE [--roster FILE] [--json]
  #   mxg fleet verify [--state FILE] [ROOTS] --packages-root DIR
  #                    [--trust-policy FILE] [--json]
  #   mxg fleet roster [--roster FILE] [--state FILE] [--json]
  class FleetCommand < Thor
    namespace "fleet"

    def self.exit_on_failure?
      true
    end

    def self.root_options
      [
        [:flavors_root, { type: :string, repeatable: true,
                          desc: "directory holding flavor gem worktrees (repeatable)" }],
        [:tastes_root, { type: :string, repeatable: true,
                         desc: "directory holding taste data packages (repeatable)" }],
        [:samples_root, { type: :string, repeatable: true,
                          desc: "directory holding mn-samples-* repositories (repeatable)" }],
      ]
    end

    def self.shared_options
      root_options.each do |name, spec|
        option name, **spec
      end
      option :manifest, type: :string,
                        desc: "existing fleet conversion manifest JSON (skips discovery)"
    end

    desc "plan [ROOTS]",
         "Plan the fleet conversion: targets, steps, blockers and completion"
    shared_options
    option :packages_root, type: :string,
                           desc: "packages root directory (default: ./mxg-packages)"
    option :json, type: :boolean, desc: "output a JSON report"
    def plan
      manifest = build_manifest
      plan = FleetConversion.plan(
        manifest, packages_root: packages_root_default,
      )
      emit_json(plan.report) do
        summary = plan.summary
        puts "fleet plan: #{summary['targets']} target(s), " \
             "#{summary['packaged']} packaged, #{summary['with_blockers']} with blockers"
        plan.entries.each do |entry|
          blockers = entry.blockers.empty? ? "" :
            " blockers=#{entry.blockers.join('; ')}"
          puts "  #{entry.id}: #{entry.status} " \
               "(#{entry.completed_steps}/#{entry.total_steps} steps)#{blockers}"
        end
      end
    end

    desc "convert [ROOTS]",
         "Convert the fleet into data packages, optionally signing them and publishing to a registry"
    shared_options
    option :packages_root, type: :string,
                           desc: "packages root directory (default: ./mxg-packages)"
    option :state, type: :string,
                   desc: "conversion state file (default: PACKAGES_ROOT/fleet-state.json)"
    option :trust_policy, type: :string,
                          desc: "trust policy YAML (signs with --sign/--signing-key and verifies)"
    option :sign, type: :boolean, default: false,
                  desc: "sign converted packages with the policy's first usable key"
    option :signing_key, type: :string,
                         desc: "sign with this trusted key id from the policy (implies --sign)"
    option :signed_at, type: :string,
                       desc: "explicit signing timestamp (ISO 8601 or Time)"
    option :registry, type: :string,
                      desc: "publish complete packages into this local registry root"
    option :json, type: :boolean, desc: "output a JSON report"
    def convert
      manifest = build_manifest
      policy = trust_policy_option
      signer = signer_for(policy)
      root = packages_root_default
      state_path = state_path_option(root)
      state = FleetConversion::Runner.new(
        manifest: manifest, packages_root: root, state_path: state_path,
        signer: signer, trust_policy: policy,
        signed_at: options[:signed_at],
      ).run

      published = options[:registry].to_s.strip.empty? ? [] :
        publish_complete(manifest, state, registry_root, policy)
      report = {
        "summary" => state.summary,
        "state" => state.report,
      }
      report["published"] = published unless options[:registry].to_s.strip.empty?

      emit_json(report) do
        summary = state.summary
        puts "fleet run: #{summary['complete']}/#{summary['targets']} complete, " \
             "#{summary['failed']} failed"
        state.targets.each do |target|
          signature = target.signed? ?
            " signed=#{target.signature.key_id}" : " unsigned"
          puts "  #{target.id}: #{target.status}#{signature}"
          puts "    #{target.detail}" if target.detail
        end
        published.each do |entry|
          puts "  published #{entry['id']}@#{entry['version']} (#{entry['checksum']})"
        end
      end

      failed = state.failed_targets
      return if failed.empty?

      raise FleetConversion::Error.new(
        "fleet conversion failed for #{failed.size} target(s): " \
        "#{failed.map { |target| "#{target.id}: #{target.detail}" }.join('; ')}",
        code: "mxg:fleet/conversion-failed",
      )
    end
    map "run" => :convert

    desc "status",
         "Report the fleet conversion state and the rollout against the flavor roster"
    option :state, type: :string, required: true,
                   desc: "conversion state file"
    option :roster, type: :string,
                    desc: "flavor roster YAML (default: no roster report)"
    option :json, type: :boolean, desc: "output a JSON report"
    def status
      state = FleetConversion.load_state(File.expand_path(options[:state]))
      report = if options[:roster].to_s.strip.empty?
                 state.report
               else
                 FleetConversion::Rollout.new(
                   roster: FlavorRoster.load(File.expand_path(options[:roster])),
                   state: state,
                 ).report
               end
      emit_json(report) do
        if report.key?("entries") && report["entries"].all? { |e| e.key?("roster_status") }
          summary = report["summary"]
          puts "fleet rollout: #{summary['complete']}/#{summary['roster_entries']} complete, " \
               "#{summary['signed']} signed, #{summary['failed']} failed, " \
               "#{summary['unstarted']} unstarted"
          report["entries"].each do |entry|
            status = entry["conversion_status"] || "unstarted"
            signed = entry["signed"] ? " signed" : ""
            puts "  #{entry['ref']}: #{status}#{signed}"
          end
        else
          summary = report["summary"]
          puts "fleet state: #{summary['complete']}/#{summary['targets']} complete, " \
               "#{summary['failed']} failed"
          Array(report["targets"]).each do |target|
            puts "  #{target['id']}: #{target['status']}"
          end
        end
      end
    end

    desc "verify",
         "Verify converted packages (manifest, integrity and signature) against the trust policy"
    shared_options
    option :packages_root, type: :string,
                           desc: "packages root directory (default: ./mxg-packages)"
    option :state, type: :string,
                   desc: "conversion state file (default: all manifest targets)"
    option :trust_policy, type: :string,
                          desc: "trust policy YAML for signature verification"
    option :json, type: :boolean, desc: "output a JSON report"
    def verify
      policy = trust_policy_option
      root = packages_root_default
      targets = verify_targets(root)
      entries = targets.map do |id, package_id, package_path|
        verify_package(id: id, package_id: package_id,
                       package_path: package_path, policy: policy)
      end
      report = {
        "valid" => entries.all? { |entry| entry["valid"] },
        "summary" => {
          "targets" => entries.size,
          "valid" => entries.count { |entry| entry["valid"] },
          "invalid" => entries.count { |entry| !entry["valid"] },
          "signed" => entries.count { |entry| entry["signed"] },
        },
        "targets" => entries,
      }
      emit_json(report) do
        summary = report["summary"]
        puts "fleet verify: #{summary['valid']}/#{summary['targets']} valid, " \
             "#{summary['signed']} signed"
        entries.each do |entry|
          state = entry["valid"] ? "ok" : "failed"
          puts "  #{entry['id']}: #{state} (#{entry['package_path']})"
          Array(entry["diagnostics"]).each do |diagnostic|
            puts "    #{diagnostic['code']}: #{diagnostic['message']}"
          end
        end
      end
      return if report["valid"]

      invalid = entries.reject { |entry| entry["valid"] }
      raise FleetConversion::Error.new(
        "fleet verify failed for #{invalid.size} package(s): " \
        "#{invalid.map { |entry| "#{entry['id']} (#{entry['diagnostics'].map { |d| d['code'] }.join(', ')})" }.join('; ')}",
        code: "mxg:fleet/verification-failed",
      )
    end

    desc "roster",
         "Validate the flavor roster and report its conversion/rollout status"
    option :roster, type: :string,
                    desc: "flavor roster YAML (default: flavor-roster.yml)"
    option :state, type: :string,
                   desc: "conversion state file (optional)"
    option :json, type: :boolean, desc: "output a JSON report"
    def roster
      path = options[:roster].to_s.strip.empty? ?
        File.join(NextGraph::ROOT, FlavorRoster::ROSTER_FILE) :
        File.expand_path(options[:roster])
      loaded = FlavorRoster.load(path)
      diagnostics = loaded.validation_diagnostics
      state = options[:state].to_s.strip.empty? ?
        nil : FleetConversion.load_state(File.expand_path(options[:state]))
      report = {
        "valid" => diagnostics.none?(&:error?),
        "source_path" => loaded.source_path,
        "summary" => {
          "entries" => loaded.entries.size,
          "flavors" => loaded.flavors.size,
          "tastes" => loaded.tastes.size,
          "reference" => loaded.entries.count { |entry| entry.status == "reference" },
          "in_progress" => loaded.entries.count { |entry| entry.status == "in_progress" },
          "planned" => loaded.entries.count { |entry| entry.status == "planned" },
        },
        "diagnostics" => diagnostics.map do |diagnostic|
          { "severity" => diagnostic.severity, "code" => diagnostic.code,
            "message" => diagnostic.message }
        end,
      }
      report["rollout"] = FleetConversion::Rollout.new(
        roster: loaded, state: state,
      ).report if state

      emit_json(report) do
        summary = report["summary"]
        puts "flavor roster: #{summary['entries']} target(s) " \
             "(#{summary['flavors']} flavors, #{summary['tastes']} tastes; " \
             "#{summary['reference']} reference, #{summary['in_progress']} in progress, " \
             "#{summary['planned']} planned)"
        diagnostics.each { |diagnostic| puts "  #{diagnostic.code}: #{diagnostic.message}" }
        if report.key?("rollout")
          rollout = report["rollout"]["summary"]
          puts "rollout: #{rollout['complete']}/#{rollout['roster_entries']} complete, " \
               "#{rollout['signed']} signed, #{rollout['failed']} failed, " \
               "#{rollout['unstarted']} unstarted"
        end
      end
      return unless diagnostics.any?(&:error?)

      raise FleetConversion::Error.new(
        "flavor roster #{path} is invalid: " \
        "#{diagnostics.select(&:error?).map(&:message).join('; ')}",
        code: diagnostics.find(&:error?).code,
      ).tap { |error| error.diagnostics = diagnostics.select(&:error?) }
    end

    no_commands do
      def build_manifest
        manifest_path = options[:manifest].to_s.strip
        unless manifest_path.empty?
          return FleetConversion.load_manifest(File.expand_path(manifest_path))
        end

        roots = root_list(:flavors_root) + root_list(:tastes_root) +
                root_list(:samples_root)
        if roots.empty?
          raise FleetConversion::Error.new(
            "fleet: give --manifest FILE or at least one --flavors-root / " \
            "--tastes-root / --samples-root",
            code: "mxg:fleet/missing-input",
          )
        end
        FleetConversion::Discovery.new(
          samples_roots: root_list(:samples_root),
          flavors_roots: root_list(:flavors_root),
          tastes_roots: root_list(:tastes_root),
        ).mapping
      end

      def root_list(name)
        Array(options[name]).flatten.compact.map(&:to_s)
                            .reject(&:empty?)
      end

      def packages_root_default
        value = options[:packages_root].to_s.strip
        value = "./mxg-packages" if value.empty?
        File.expand_path(value)
      end

      def state_path_option(root)
        value = options[:state].to_s.strip
        value = File.join(root, "fleet-state.json") if value.empty?
        File.expand_path(value)
      end

      def registry_root
        File.expand_path(options[:registry].to_s)
      end

      def trust_policy_option
        path = options[:trust_policy].to_s.strip
        return nil if path.empty?

        SignedPackage::TrustPolicy.load_file(File.expand_path(path))
      end

      def signing_requested?
        options[:sign] == true || !options[:signing_key].to_s.strip.empty?
      end

      def signer_for(policy)
        return nil unless signing_requested?

        if policy.nil?
          raise FleetConversion::Error.new(
            "fleet run: signing requires --trust-policy with the signing key material",
            code: "mxg:fleet/missing-trust-policy",
          )
        end
        at = nil
        signed_at = options[:signed_at].to_s.strip
        at = SignedPackage.parse_timestamp(signed_at) unless signed_at.empty?
        if !signed_at.empty? && at.nil?
          raise FleetConversion::Error.new(
            "fleet run: invalid --signed-at timestamp #{options[:signed_at].inspect}",
            code: "mxg:fleet/invalid-timestamp",
          )
        end
        key_id = options[:signing_key].to_s.strip
        policy.signer(key_id: key_id.empty? ? nil : key_id, at: at)
      end

      def publish_complete(manifest, state, root, policy)
        registry = PackageRegistry.new(root)
        state.targets.select(&:complete?).map do |target_state|
          target = Array(manifest.targets).find do |item|
            item.id.to_s == target_state.id.to_s
          end
          package_id = target ? target.resolved_package_id : target_state.id
          version = target&.version.to_s
          entry = registry.publish(
            target_state.package_path,
            id: package_id,
            version: version,
            kind: target&.kind || "flavor",
            lifecycle: target&.lifecycle,
            trust_policy: policy,
          )
          {
            "id" => entry.id,
            "version" => entry.version,
            "checksum" => entry.checksum,
            "signed" => entry.signed,
            "manifest_checksum" => entry.manifest_checksum,
          }
        end
      end

      def verify_targets(root)
        state_path = options[:state].to_s.strip
        unless state_path.empty?
          state = FleetConversion.load_state(File.expand_path(state_path))
          return Array(state.targets).filter_map do |target|
            path = target.package_path.to_s
            path = File.join(root, target.id.to_s) if path.empty?
            [target.id.to_s, target.id.to_s, path]
          end
        end

        manifest = build_manifest
        Array(manifest.targets).map do |target|
          package_id = target.resolved_package_id
          [target.id.to_s, package_id, File.join(root, package_id)]
        end
      end

      def verify_package(id:, package_id:, package_path:, policy:)
        diagnostics = []
        manifest_valid = false
        begin
          FlavorPackage.load(package_path)
          manifest_valid = true
        rescue FlavorPackageError, SystemCallError => e
          diagnostics << { "code" => "mxg:fleet/manifest-invalid",
                           "message" => e.message }
        end
        verification = if policy
                         SignedPackage.verify(package_path,
                                              trust_policy: policy)
                       elsif File.file?(File.join(package_path,
                                                  SignedPackage::ENVELOPE_FILENAME))
                         SignedPackage.verify_integrity(package_path)
                       end
        if verification
          diagnostics.concat(
            verification.errors.map do |diagnostic|
              { "code" => diagnostic.code, "message" => diagnostic.message }
            end,
          )
        else
          diagnostics << { "code" => "mxg:fleet/unsigned",
                           "message" => "package #{package_id} has no signature envelope" }
        end
        signed = verification.is_a?(SignedPackage::Verification) &&
                 !verification.signature.nil?
        valid = manifest_valid && verification.is_a?(SignedPackage::Verification) &&
                verification.valid?
        {
          "id" => id,
          "package_id" => package_id,
          "package_path" => package_path,
          "valid" => valid,
          "signed" => signed,
          "key_id" => verification.is_a?(SignedPackage::Verification) ? verification.signature&.key_id : nil,
          "manifest_digest" => verification.is_a?(SignedPackage::Verification) ? verification.manifest&.digest : nil,
          "diagnostics" => diagnostics,
        }
      end

      def emit_json(report)
        if options[:json]
          puts JSON.pretty_generate(report)
        else
          yield
        end
      end
    end
  end
end
