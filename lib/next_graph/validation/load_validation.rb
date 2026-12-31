# frozen_string_literal: true

require "expressir"
require "pathname"
require "lutaml/model"

module NextGraph
  module Validation
    # One `expressir validate load` finding: a schema that failed to parse
    # or carries no version string.
    class LoadIssue < Lutaml::Model::Serializable
      attribute :file, :string
      attribute :code, :string
      attribute :message, :string

      key_value do
        map "file", to: :file
        map "code", to: :code
        map "message", to: :message
      end
    end

    # The load-validation gate report.
    class LoadReport < Lutaml::Model::Serializable
      include PrettyJson

      attribute :manifests, :string, collection: true
      attribute :checked, :integer
      attribute :issues, LoadIssue, collection: true

      key_value do
        map "manifests", to: :manifests, value_map: EMPTY
        map "checked", to: :checked
        map "issues", to: :issues, value_map: EMPTY
      end
    end

    # `expressir validate load` parity (#96): over the schema manifests
    # (`schemas-srl.yml`, `schemas_module.yml`, `schemas_bom.yml`), every
    # schema parses and declares a version string. The verdict matches the
    # expressir command: failed parses and missing version strings are
    # errors.
    class LoadValidation
      def initialize(manifests:)
        @manifests = Array(manifests).map { |path| File.expand_path(path.to_s) }
      end

      attr_reader :manifests

      def call
        issues = []
        checked = 0
        manifests.each do |manifest|
          schema_paths_for(manifest).each do |schema_path|
            checked += 1
            issues.concat(issues_for(schema_path))
          end
        end

        report = LoadReport.new(manifests: manifests, checked: checked,
                                issues: issues)
        Outcome.new(
          report: report,
          diagnostics: issues.map { |issue| diagnostic_for(issue) },
          summary: summary_for(issues),
          details: issues.map(&:message),
          failure_message: issues.empty? ? nil : "Schema validation failed: #{issues.size} error(s)",
        )
      end

      private

      def schema_paths_for(path)
        if [".yml", ".yaml"].include?(File.extname(path).downcase)
          manifest_paths(path)
        else
          [path]
        end
      end

      def manifest_paths(path)
        manifest = Expressir::SchemaManifest.from_file(path)
        paths = manifest.schemas.map(&:path).reject do |candidate|
          candidate.nil? || candidate.to_s.empty?
        end
        if paths.empty?
          raise Error, "No valid schema paths found in manifest: #{path}"
        end

        paths
      end

      def issues_for(schema_path)
        repository = parse(schema_path)
        if repository.nil?
          return [LoadIssue.new(
            file: schema_path,
            code: "failed_to_parse",
            message: "Failed to parse: #{display_path(schema_path)}",
          )]
        end

        repository.schemas.filter_map do |schema|
          next if schema.version&.value

          LoadIssue.new(
            file: schema_path,
            code: "missing_version_string",
            message: "Missing version string: schema `#{schema.id}` | #{display_path(schema_path)}",
          )
        end
      end

      def parse(schema_path)
        Expressir::Express::Parser.from_file(schema_path)
      rescue StandardError
        nil
      end

      def display_path(path)
        Pathname.new(path).realpath.relative_path_from(Dir.pwd).to_s
      rescue StandardError
        path
      end

      def summary_for(issues)
        if issues.empty?
          "Validation passed for all EXPRESS schemas."
        else
          "Schema validation failed: #{issues.size} error(s)"
        end
      end

      def diagnostic_for(issue)
        code = if issue.code == "failed_to_parse"
                 "mxg:expressir/load-failed"
               else
                 "mxg:expressir/missing-version"
               end
        GraphDiagnostic.error(
          issue.message,
          code: code,
          channel: "expressir",
          origin: GraphOrigin.new(path: issue.file.to_s),
          params: GraphRecord.from("file" => issue.file, "kind" => issue.code),
        )
      end
    end
  end
end
