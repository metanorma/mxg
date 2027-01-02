# frozen_string_literal: true

require "json"
require "fileutils"

module NextGraph
  # Fleet conversion (#51): the manifest/runner converting every flavor and
  # taste source (a flavor gem's `data/<flavor>` directory or a
  # metanorma-taste `data/<taste>` directory) into the v1 data package
  # layout (#32): inputs, model, validation, ladl, presentation, i18n,
  # boilerplate and outputs, with a generated `flavor.yaml` manifest.
  #
  # `Discovery` enumerates the flavor/taste sources and the mn-samples
  # repositories (mapping samples to packages and their MXG config files) and
  # produces a ConversionManifest. `Runner` executes the conversion steps
  # into a packages root, persisting per-target/per-step status in a
  # ConversionState so an interrupted run resumes at the first unfinished
  # step. `ConversionPlan` reports the mapping, steps and per-package
  # completion status. Code-bearing gems are never deleted; the state tracks
  # which packages are complete so shims can be retired deliberately.
  module FleetConversion
    SCHEMA_VERSION = "1"

    # a fleet conversion/verification command failed (failed targets,
    # invalid signed packages, invalid roster)
    class Error < GraphError
      DEFAULT_CODE = "mxg:fleet/error"
    end

    STEPS = %w[
      ladl i18n boilerplate presentation outputs inputs model validation
      manifest sign verify
    ].freeze

    COPY_STEPS = %w[
      ladl i18n boilerplate presentation outputs inputs model validation
    ].freeze

    TARGET_STATUSES = %w[pending complete failed].freeze
    STEP_STATUSES = %w[pending done skipped failed].freeze

    StepOutcome = Struct.new(:status, :detail, :outputs, :output_digest,
                             keyword_init: true)

    autoload :SampleMapping, "next_graph/fleet_conversion/sample_mapping"
    autoload :Target, "next_graph/fleet_conversion/target"
    autoload :ConversionManifest, "next_graph/fleet_conversion/conversion_manifest"
    autoload :StepState, "next_graph/fleet_conversion/step_state"
    autoload :TargetSignature, "next_graph/fleet_conversion/target_state"
    autoload :TargetState, "next_graph/fleet_conversion/target_state"
    autoload :ConversionState, "next_graph/fleet_conversion/conversion_state"
    autoload :Converter, "next_graph/fleet_conversion/converter"
    autoload :LayoutMapping, "next_graph/fleet_conversion/layout_mapping"
    autoload :LegacyLayoutMapping, "next_graph/fleet_conversion/legacy_layout_mapping"
    autoload :Discovery, "next_graph/fleet_conversion/discovery"
    autoload :PlanStep, "next_graph/fleet_conversion/plan_step"
    autoload :PlanEntry, "next_graph/fleet_conversion/plan_entry"
    autoload :ConversionPlan, "next_graph/fleet_conversion/conversion_plan"
    autoload :Runner, "next_graph/fleet_conversion/runner"
    autoload :RolloutEntry, "next_graph/fleet_conversion/rollout"
    autoload :Rollout, "next_graph/fleet_conversion/rollout"

    class << self
      def load_manifest(path)
        ConversionManifest.from_json(File.read(path))
      rescue JSON::ParserError, Lutaml::Model::Error => e
        raise GraphConfigError.new(
          "fleet manifest #{path} is malformed: #{e.message}",
          code: "mxg:fleet/manifest-malformed",
        )
      end

      def load_state(path)
        return ConversionState.new(schema_version: SCHEMA_VERSION, targets: []) unless path && File.file?(path)

        ConversionState.from_json(File.read(path))
      rescue JSON::ParserError, Lutaml::Model::Error => e
        raise GraphConfigError.new(
          "fleet state #{path} is malformed: #{e.message}",
          code: "mxg:fleet/state-malformed",
        )
      end

      def write_json(path, model)
        FileUtils.mkdir_p(File.dirname(File.expand_path(path)))
        File.write(path, "#{JSON.pretty_generate(JSON.parse(model.to_json))}\n")
        path
      end

      def plan(manifest, state: nil, packages_root: nil)
        ConversionPlan.new(manifest: manifest, state: state,
                           packages_root: packages_root)
      end

      def source_files(dir)
        base = File.expand_path(dir)
        return [] unless File.directory?(base)

        GraphCanonical.directory_files(base)
      end

      # The signed-package record of a converted package directory, when it
      # carries a signature envelope: integrity facts from the envelope and
      # its manifest (nil for an unsigned package).
      def signature_state(package_dir)
        envelope = File.join(package_dir.to_s,
                             SignedPackage::ENVELOPE_FILENAME)
        return nil unless File.file?(envelope)

        verification = SignedPackage.verify_integrity(package_dir)
        manifest = verification.manifest
        return nil if manifest.nil?

        signature = verification.signature
        TargetSignature.new(
          valid: verification.valid?,
          key_id: signature&.key_id,
          algorithm: signature&.algorithm,
          signed_at: signature&.signed_at,
          manifest_digest: manifest.digest,
          payload_sha256: manifest.payload_sha256,
          lineage_sha256: manifest.lineage_sha256,
        )
      end
    end
  end
end
