# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module NextGraph
  # Compares two versions of an EXPRESS schema through the selected diff
  # engine and writes the `.changes.yaml` change file.
  #
  # Engines:
  #   auto    — eengine when it is available on PATH, else the native differ
  #   eengine — the external eengine binary (raises when unavailable)
  #   native  — Expressir's structural SchemaCompare differ
  #
  # Resource/module modes and the stepmod roots are passed to eengine; the
  # native differ accepts them for parity.
  class SchemaDiff
    ENGINES = %w[auto eengine native].freeze
    MODES = %w[resource module].freeze

    attr_reader :trial_schema, :reference_schema, :version, :engine, :mode,
                :trial_stepmod, :reference_stepmod, :output

    def initialize(trial_schema:, reference_schema:, version:, output: nil,
                   engine: "auto", mode: "resource", trial_stepmod: nil,
                   reference_stepmod: nil)
      @trial_schema = trial_schema
      @reference_schema = reference_schema
      @version = version
      @output = output
      @engine = engine.to_s
      @mode = mode.to_s
      @trial_stepmod = trial_stepmod
      @reference_stepmod = reference_stepmod
    end

    # The engine the diff runs on (resolves `auto`).
    def engine_used
      return "native" if engine == "native"
      return "eengine" if engine == "eengine"

      Eengine.available? ? "eengine" : "native"
    end

    # Compare the schemas and write the `.changes.yaml` change file.
    #
    # @return [String, nil] the change file path, or nil when no changes
    #   were detected (nothing written)
    def run
      validate!
      change = compute_change
      return nil if change.nil? || empty_change?(change)

      path = output_path
      FileUtils.mkdir_p(File.dirname(path))
      change.to_file(path)
      path
    end

    # The default output path: <schema>.changes.yaml beside the trial
    # schema.
    def output_path
      output || File.join(File.dirname(File.expand_path(trial_schema)),
                          "#{schema_name}.changes.yaml")
    end

    def schema_name
      NativeSchemaDiffer.schema_name(trial_schema)
    end

    private

    def validate!
      unless ENGINES.include?(engine)
        raise GraphConfigError,
              "[mxg] unknown diff engine #{engine.inspect} " \
              "(known: #{ENGINES.join(', ')})"
      end
      unless MODES.include?(mode)
        raise GraphConfigError,
              "[mxg] unknown comparison mode #{mode.inspect} " \
              "(known: #{MODES.join(', ')})"
      end
      unless File.file?(trial_schema)
        raise GraphExecutionError, "trial schema not found: #{trial_schema}"
      end
      unless File.file?(reference_schema)
        raise GraphExecutionError,
              "reference schema not found: #{reference_schema}"
      end
    end

    def compute_change
      case engine_used
      when "eengine" then eengine_change
      else native_change
      end
    end

    def native_change
      differ = NativeSchemaDiffer.new(trial_schema, reference_schema)
      return nil unless differ.changed?

      differ.to_schema_change(version: version, existing_change_schema: existing_change)
    end

    def eengine_change
      out_dir = Dir.mktmpdir("mxg-eengine-compare-")
      result = Eengine.compare(
        trial_schema, reference_schema,
        mode: mode, trial_stepmod: trial_stepmod,
        reference_stepmod: reference_stepmod, out_dir: out_dir,
      )
      return nil unless result[:has_changes]

      xml_path = result[:xml_path]
      unless xml_path && File.file?(xml_path)
        raise GraphExecutionError, "eengine comparison produced no XML output"
      end

      EengineConverter.new(schema_name, File.read(xml_path))
        .convert(version: version, existing_change_schema: existing_change)
    ensure
      FileUtils.rm_rf(out_dir) if out_dir && File.directory?(out_dir)
    end

    def existing_change
      path = output_path
      return nil unless File.file?(path)

      require "expressir/changes"

      Expressir::Changes::SchemaChange.from_file(path)
    end

    def empty_change?(change)
      versions = Array(change.versions)
      selected = versions.find { |item| item.version == version.to_i } ||
        versions.last
      return true if selected.nil?

      [selected.additions, selected.modifications, selected.deletions,
       selected.mappings, selected.changes]
        .all? { |items| Array(items).empty? }
    end
  end
end
