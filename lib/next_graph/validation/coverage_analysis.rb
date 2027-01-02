# frozen_string_literal: true

require "expressir"
require "yaml"
require "pathname"

module NextGraph
  module Validation
    # The documentation coverage analysis (#96): parse the schema manifest
    # into an Expressir repository, apply the coverage exclusions and the
    # ignore-file patterns exactly as `expressir coverage` does, and build
    # the typed CoverageReport in the command's JSON shape.
    class CoverageAnalysis
      attr_reader :manifest, :exclude, :ignore_files, :warnings

      def initialize(manifest:, exclude: COVERAGE_EXCLUDES, ignore_files: nil)
        @manifest = File.expand_path(manifest.to_s)
        @exclude = exclude
        @ignore_files = ignore_files
        @warnings = []
      end

      def call
        schema_manifest = Expressir::SchemaManifest.from_file(manifest)
        schema_files = schema_manifest.schemas.map(&:path).reject do |path|
          path.to_s.empty?
        end
        if schema_files.empty?
          raise Error, "No valid EXPRESS files were processed. Nothing to report."
        end

        repository = Expressir::Express::Parser.from_files(schema_files)
        ignored = parse_ignore_files
        report = Expressir::Coverage::Report.from_repository(
          repository, skip_types, ignored,
        )
        build_report(report)
      end

      # The normalized exclusion list (uppercased TYPE / FUNCTION subtypes).
      def skip_types
        @skip_types ||= Array(exclude)
                        .flat_map { |value| value.to_s.split(",") }
                        .map(&:strip).reject(&:empty?).map(&:upcase)
                        .tap { |list| list.each { |type| validate_skip_type(type) } }
      end

      private

      def validate_skip_type(type)
        if type.include?(":")
          main_type, subtype = type.split(":", 2)
          validate_subtype(type, main_type, subtype)
        elsif !Expressir::Coverage::ENTITY_TYPE_MAP.key?(type)
          raise Error, "Invalid entity type: #{type}"
        end
      end

      def validate_subtype(type, main_type, subtype)
        unless Expressir::Coverage::ENTITY_TYPE_MAP.key?(main_type)
          raise Error, "Invalid entity type: #{main_type}"
        end
        if main_type == "TYPE"
          unless Expressir::Coverage::TYPE_SUBTYPES.include?(subtype)
            raise Error, "Invalid TYPE subtype: #{subtype}"
          end
        elsif main_type == "FUNCTION"
          raise Error, "Invalid FUNCTION subtype: #{subtype}" unless subtype == "INNER"
        else
          raise Error, "Subtype syntax (#{type}) is only supported for TYPE " \
                       "and FUNCTION entities"
        end
      end

      # Parse and expand ignore files from YAML, resolving each pattern
      # relative to the YAML file's directory (the expressir command's
      # contract).
      def parse_ignore_files
        return {} if ignore_files.to_s.empty?

        path = File.expand_path(ignore_files.to_s)
        unless File.exist?(path)
          @warnings << "Ignore files YAML not found: #{ignore_files}"
          return {}
        end

        patterns = YAML.load_file(path)
        unless patterns.is_a?(Array)
          @warnings << "Invalid ignore files YAML format. Expected an array of file patterns."
          return {}
        end

        expand_ignore_patterns(patterns, File.dirname(path))
      rescue StandardError => e
        @warnings << "Error processing ignore files YAML #{ignore_files}: #{e.message}"
        {}
      end

      def expand_ignore_patterns(patterns, base_dir)
        patterns.each_with_object({}) do |pattern, expanded_files|
          matched = Dir.glob(File.expand_path(pattern.to_s, base_dir))
          if matched.empty?
            @warnings << "No files matched pattern: #{pattern}"
          else
            matched.each do |file|
              expanded_files[File.expand_path(file)] = pattern
            end
          end
        end
      end

      def build_report(report)
        ignored_reports = report.ignored_file_reports
        overall = build_overall(report, ignored_reports)
        CoverageReport.new(
          overall: overall,
          files: report.file_reports.map { |row| CoverageFileReport.from_hash(row) },
          directories: report.directory_reports.map do |row|
            CoverageDirectoryReport.from_hash(row)
          end,
          ignored_files: if ignored_reports.empty?
                           nil
                         else
                           ignored_reports.map { |row| CoverageFileReport.from_hash(row) }
                         end,
        )
      end

      def build_overall(report, ignored_reports)
        total = report.total_entities.size
        documented = report.documented_entities.size
        coverage_percentage = total.positive? ? (documented.to_f / total * 100).round(2) : 100.0
        attributes = {
          total_entities: total,
          documented_entities: documented,
          undocumented_entities: report.undocumented_entities.size,
          coverage_percentage: coverage_percentage,
        }
        if ignored_reports.any?
          attributes[:ignored_files_count] = ignored_reports.size
          attributes[:ignored_entities_count] = ignored_reports.sum { |row| row["total"] }
        end
        CoverageOverall.new(**attributes)
      end
    end
  end
end
