# frozen_string_literal: true

module NextGraph
  module Validation
    # The module mapping-drift gate (`validate mappings`): validate every
    # module mapping.yaml's links and reference paths against the parsed
    # module corpus. The committed `mapping-drift-baseline.yml` floors the
    # standing drift; only NEW drift fails.
    class MappingDriftGate
      DIAGNOSTIC_CODES = {
        "closure" => "mxg:mappings/closure-gap",
        "unknown_link" => "mxg:mappings/unknown-link",
        "refpath" => "mxg:mappings/refpath",
        "load" => "mxg:mappings/load-failed",
      }.freeze

      attr_reader :documents, :baseline_path, :write_baseline, :stepmod

      def initialize(documents:, baseline: nil, write_baseline: false,
                     stepmod: nil)
        @documents = File.expand_path(documents.to_s)
        @baseline_path = if baseline
                           File.expand_path(baseline.to_s)
                         else
                           File.join(@documents, "mapping-drift-baseline.yml")
                         end
        @write_baseline = write_baseline == true
        @stepmod = stepmod && File.expand_path(stepmod.to_s)
        @drift = MappingDrift.new(@documents, stepmod: @stepmod)
      end

      def call
        unless File.directory?(documents)
          raise Error, "documents path not found: #{documents}"
        end
        return write_baseline_outcome if write_baseline

        check_outcome
      end

      private

      def write_baseline_outcome
        report = @drift.scan
        File.write(baseline_path,
                   KeyBaseline.from_keys(report.keys).to_yaml)
        Outcome.new(
          report: report,
          summary: "baseline written: #{baseline_path} (#{report.entries.size} entries)",
        )
      end

      def check_outcome
        unless File.file?(baseline_path)
          raise Error, "no baseline at #{baseline_path} — generate one with " \
                       "--write-baseline and commit it"
        end

        report, fresh = @drift.check(baseline_path)
        diagnostics = fresh.map { |entry| diagnostic_for(entry) }
        Outcome.new(
          report: report,
          diagnostics: diagnostics,
          summary: "#{report.entries.size} drift entr(ies), " \
                   "#{fresh.size} new vs #{baseline_path}",
          details: fresh.map(&:key),
          failure_message: fresh.empty? ? nil : "#{fresh.size} new mapping drift",
        )
      end

      def diagnostic_for(entry)
        GraphDiagnostic.error(
          "[#{entry.kind}] #{entry.file}: #{entry.detail}",
          code: DIAGNOSTIC_CODES.fetch(entry.kind, "mxg:mappings/drift"),
          channel: "mappings",
          origin: GraphOrigin.new(path: entry.file.to_s),
          params: GraphRecord.from(
            "file" => entry.file,
            "kind" => entry.kind,
            "detail" => entry.detail,
            "key" => entry.key,
          ),
        )
      end
    end
  end
end
