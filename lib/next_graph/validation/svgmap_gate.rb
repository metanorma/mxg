# frozen_string_literal: true

require "pathname"

module NextGraph
  module Validation
    # The source-layer svgmap gate (`validate svgmap`): every `__expressg`
    # `[.svgmap]` block's image exists, and its ordinal markers match the
    # SVG's anchor-wrapped shapes. The committed `svgmap-baseline.yml`
    # floors the standing violations; only NEW violations fail.
    class SvgmapGate
      DIAGNOSTIC_CODES = {
        "missing_image" => "mxg:svgmap/missing-image",
        "missing_shape" => "mxg:svgmap/missing-shape",
        "unlisted_shape" => "mxg:svgmap/unlisted-shape",
        "unreadable_file" => "mxg:svgmap/unreadable-file",
      }.freeze

      attr_reader :manifest, :baseline_path, :write_baseline

      def initialize(manifest:, baseline: nil, write_baseline: false)
        @manifest = File.expand_path(manifest.to_s)
        @baseline_path = if baseline
                           File.expand_path(baseline.to_s)
                         else
                           File.join(File.dirname(@manifest), "svgmap-baseline.yml")
                         end
        @write_baseline = write_baseline == true
      end

      def call
        result = SvgmapValidator.new.validate_manifest(manifest)
        return write_baseline_outcome(result) if write_baseline

        check_outcome(result)
      end

      private

      def write_baseline_outcome(result)
        write_baseline_file(result.violations)
        report = report_for(result, result.violations, written: true)
        Outcome.new(
          report: report,
          summary: "svgmap baseline written: #{result.violations.size} entrie(s) -> #{baseline_path}",
        )
      end

      def check_outcome(result)
        unless File.file?(baseline_path)
          raise Error, "no svgmap baseline at #{baseline_path} - generate one " \
                       "with --write-baseline and commit it"
        end

        fresh = fresh_violations(result)
        diagnostics = fresh.map { |violation| diagnostic_for(violation) }
        report = report_for(result, fresh, written: false)
        Outcome.new(
          report: report,
          diagnostics: diagnostics,
          summary: "svgmap: #{result.checked_schemas} schemas, " \
                   "#{result.checked_blocks} blocks checked, " \
                   "#{result.violations.size} violations",
          details: fresh.map { |violation| "#{violation.file}: #{violation.detail}" },
          failure_message: fresh.empty? ? nil : "#{fresh.size} new svgmap violation(s) vs #{baseline_path}",
        )
      end

      def fresh_violations(result)
        known = KeyBaseline.load(baseline_path).keys
        result.violations
              .reject { |violation| known.include?(violation.key) }
              .uniq(&:key)
      end

      def write_baseline_file(violations)
        keys = violations.map(&:key)
        File.write(baseline_path, KeyBaseline.from_keys(keys).to_yaml)
      end

      def report_for(result, violations, written:)
        SvgmapReport.new(
          checked_schemas: result.checked_schemas,
          checked_blocks: result.checked_blocks,
          total: result.violations.size,
          baseline: baseline_path,
          baseline_written: written,
          violations: violations.map { |violation| SvgmapFinding.from_violation(violation) },
        )
      end

      def diagnostic_for(violation)
        GraphDiagnostic.error(
          "[#{violation.type}] #{violation.file}: #{violation.detail}",
          code: DIAGNOSTIC_CODES.fetch(violation.type, "mxg:svgmap/violation"),
          channel: "svgmap",
          origin: GraphOrigin.new(path: violation.file.to_s),
          params: GraphRecord.from(
            "file" => violation.file,
            "type" => violation.type,
            "detail" => violation.detail,
            "key" => violation.key,
          ),
        )
      end
    end
  end
end
