# frozen_string_literal: true

require "thor"
require "json"
require "fileutils"

module NextGraph
  # `mxg validate ...` — the validation command group.
  #
  # The default task is `mxg validate CONFIG...`: type-check the composed
  # configuration and report diagnostics (text / JSON / SARIF / HTML).
  #
  # The EXPRESS corpus validation gates (#93–#96) are subcommands:
  #
  #   mxg validate closure SCHEMAS_MANIFEST [DOCUMENTS_PATH]
  #   mxg validate links SCHEMAS_FILE DOCUMENTS_PATH
  #   mxg validate anchors SCHEMA_DOCS_PATH
  #   mxg validate svgmap SCHEMAS_MANIFEST [--baseline FILE] [--write-baseline]
  #   mxg validate mappings DOCUMENTS_PATH [--baseline FILE] [--write-baseline]
  #   mxg validate load MANIFEST...
  #   mxg validate coverage MANIFEST [--threshold N] [--ignore-files FILE] ...
  #
  # Every gate emits the typed report model (json / yaml), the typed
  # GraphDiagnostic channels (json / sarif / html) and exits 1 on failure.
  class ValidateCommand < Thor
    namespace "validate"

    CONFIG_FORMATS = %w[text json sarif html].freeze
    GATE_FORMATS = %w[text terminal json yaml sarif html].freeze
    DIAGNOSTIC_FORMATS = %w[text json sarif html].freeze

    def self.exit_on_failure?
      true
    end

    default_task :config

    desc "config CONFIG...", "Type-check the composed configuration and report diagnostics"
    option :format, type: :string, default: "text",
                    desc: "diagnostics format: text | json | sarif | html"
    option :report, type: :string,
                    desc: "write the aggregated diagnostics report to FILE (format from extension unless --format is explicit)"
    option :strict, type: :boolean, default: false,
                    desc: "treat warnings as errors"
    def config(*configs)
      paths = expand_configs(configs)
      format = config_format(options[:format])
      resolver = nil
      begin
        resolver = GraphResolver.new(paths)
      rescue GraphError => e
        diagnostics = [GraphDiagnostic.from_error(e)]
        report = GraphDiagnosticReport.new(
          diagnostics: diagnostics, config_paths: paths,
          strict: options[:strict] == true,
        )
        emit_config_report(report, format: format, report_path: options[:report])
        raise e
      end

      validator = GraphValidator.new(resolver)
      diagnostics = validator.diagnostics
      strict = resolver.strict? || options[:strict] == true
      report = GraphDiagnosticReport.new(
        diagnostics: diagnostics, config_paths: paths, strict: strict
      )
      emit_config_report(report, format: format, report_path: options[:report])
      unless machine_config_format?(format)
        diagnostics.each { |diagnostic| puts diagnostic.to_s }
        if report.passed?
          puts "validate: ok (#{resolver.processes.size} steps, #{resolver.targets.size} targets)"
        end
      end
      return if report.passed?

      message = if diagnostics.none?(&:error?)
                  "validation failed: #{report.warnings.size} warning(s) under strict policy"
                else
                  "validation failed: #{diagnostics.count(&:error?)} error(s)"
                end
      error = GraphValidationError.new(message)
      error.diagnostics = diagnostics
      raise error
    end

    desc "closure SCHEMAS_MANIFEST [DOCUMENTS_PATH]",
         "Validate referential closure: every EXPRESS-internal reference " \
         "resolves; optionally merge documentation-layer link failures"
    option :format, type: :string, default: "text",
                    desc: "output format: text | terminal | json | yaml | sarif | html"
    option :report, type: :string,
                    desc: "write the typed diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the typed diagnostics report as SARIF to FILE"
    def closure(manifest, documents = nil)
      outcome = Validation::ClosureValidation.new(
        manifest: manifest, documents: documents,
      ).call
      finish_gate(outcome, "mxg:closure/failed")
    end

    desc "links SCHEMAS_FILE DOCUMENTS_PATH",
         "Validate documentation EXPRESS links: every <<express:...>> xref " \
         "resolves against the schema index through the citing schema's interfaces"
    option :format, type: :string, default: "text",
                    desc: "output format: text | terminal | json | yaml | sarif | html"
    option :report, type: :string,
                    desc: "write the typed diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the typed diagnostics report as SARIF to FILE"
    def links(manifest, documents)
      outcome = Validation::LinkValidation.new(
        manifest: manifest, documents: documents,
      ).call
      finish_gate(outcome, "mxg:links/failed")
    end

    desc "anchors SCHEMA_DOCS_PATH",
         "Validate rendered schema docs: every Expressir cross-reference " \
         "and in-page link resolves to an anchor in its HTML"
    option :format, type: :string, default: "text",
                    desc: "output format: text | terminal | json | yaml | sarif | html"
    option :report, type: :string,
                    desc: "write the typed diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the typed diagnostics report as SARIF to FILE"
    def anchors(schema_docs)
      outcome = Validation::AnchorValidation.new(
        schema_docs: schema_docs,
      ).call
      finish_gate(outcome, "mxg:anchors/failed")
    end

    desc "svgmap SCHEMAS_MANIFEST",
         "Source-layer svgmap gate: every `__expressg` [.svgmap] block's " \
         "image exists, and its ordinal markers match the SVG's " \
         "anchor-wrapped shapes (exit 1 on new violations)"
    option :baseline, type: :string,
                      desc: "baseline YAML path (default svgmap-baseline.yml beside the manifest)"
    option :write_baseline, type: :boolean, default: false,
                            desc: "write the scanned violations as the new baseline instead of checking"
    option :format, type: :string, default: "text",
                    desc: "output format: text | terminal | json | yaml | sarif | html"
    option :report, type: :string,
                    desc: "write the typed diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the typed diagnostics report as SARIF to FILE"
    def svgmap(manifest)
      outcome = Validation::SvgmapGate.new(
        manifest: manifest,
        baseline: options[:baseline],
        write_baseline: options[:write_baseline] == true,
      ).call
      finish_gate(outcome, "mxg:svgmap/failed")
    end

    desc "mappings DOCUMENTS_PATH",
         "Validate module mapping.yaml links and reference paths against " \
         "the parsed module corpus; only NEW drift (not in the baseline) fails"
    option :baseline, type: :string,
                      desc: "baseline YAML path (default mapping-drift-baseline.yml under DOCUMENTS_PATH)"
    option :write_baseline, type: :boolean, default: false,
                            desc: "write the scanned drift as the new baseline instead of checking"
    option :stepmod, type: :string,
                     desc: "STEPmod root for closure schema resolution (default DOCUMENTS_PATH)"
    option :format, type: :string, default: "text",
                    desc: "output format: text | terminal | json | yaml | sarif | html"
    option :report, type: :string,
                    desc: "write the typed diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the typed diagnostics report as SARIF to FILE"
    def mappings(documents)
      outcome = Validation::MappingDriftGate.new(
        documents: documents,
        baseline: options[:baseline],
        write_baseline: options[:write_baseline] == true,
        stepmod: options[:stepmod],
      ).call
      finish_gate(outcome, "mxg:mappings/failed")
    end

    desc "load MANIFEST...",
         "Expressir load validation: every schema in the manifest(s) parses " \
         "and declares a version string"
    option :format, type: :string, default: "text",
                    desc: "output format: text | terminal | json | yaml | sarif | html"
    option :report, type: :string,
                    desc: "write the typed diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the typed diagnostics report as SARIF to FILE"
    def load(*manifests)
      outcome = Validation::LoadValidation.new(manifests: manifests).call
      finish_gate(outcome, "mxg:expressir/load-failed")
    end

    desc "coverage MANIFEST",
         "Documentation coverage gate: expressir coverage with the gate's " \
         "exclusions, ignore list, threshold and PR-comment behaviour"
    option :exclude, type: :string,
                     default: Validation::COVERAGE_EXCLUDES.join(","),
                     desc: "comma-separated EXPRESS entity types to exclude from coverage"
    option :ignore_files, type: :string,
                          desc: "YAML array of file patterns ignored from the overall coverage score"
    option :threshold, type: :numeric, default: 100,
                       desc: "required coverage percentage (default 100)"
    option :max_files, type: :numeric, default: 20,
                       desc: "maximum number of files shown in the coverage comment"
    option :comment_style, type: :string, default: "detailed",
                           desc: "coverage comment style: detailed | summary | minimal"
    option :fail_on_low_coverage, type: :boolean, default: true,
                                  desc: "fail when coverage is below the threshold"
    option :out, type: :string, default: "coverage_report.json",
                 desc: "path of the coverage report (JSON, or YAML with a .yaml/.yml extension)"
    option :comment, type: :string,
                     desc: "write the coverage PR comment markdown to FILE"
    option :format, type: :string, default: "text",
                    desc: "diagnostics format: text | terminal | json | yaml | sarif | html"
    option :report, type: :string,
                    desc: "write the typed diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the typed diagnostics report as SARIF to FILE"
    def coverage(manifest)
      outcome = Validation::CoverageGate.new(
        manifest: manifest,
        exclude: options[:exclude],
        ignore_files: options[:ignore_files],
        threshold: options[:threshold],
        max_files: options[:max_files].to_i,
        comment_style: options[:comment_style],
        fail_on_low_coverage: options[:fail_on_low_coverage] != false,
      ).call
      write_coverage_report(outcome)
      write_comment(outcome)
      finish_gate(outcome, "mxg:coverage/below-threshold")
    end

    no_commands do
      def expand_configs(configs)
        Array(configs).map { |path| File.expand_path(path) }
      end

      # --- config task helpers (the `mxg validate CONFIG...` contract) -----

      def config_format(value)
        format = value.to_s.strip.downcase
        format = "text" if format.empty?
        return format if CONFIG_FORMATS.include?(format)

        raise GraphConfigError,
              "unknown diagnostics format #{value.inspect} (choose from #{CONFIG_FORMATS.join(', ')})"
      end

      def machine_config_format?(format)
        %w[json sarif html].include?(format.to_s)
      end

      def emit_config_report(report, format:, report_path: nil)
        if report_path
          target_format = machine_config_format?(format) ? format : format_from_path(report_path)
          content = render_config_report(report, target_format)
          path = File.expand_path(report_path)
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, content)
        end
        puts render_config_report(report, format) if machine_config_format?(format)
      end

      def render_config_report(report, format)
        case format.to_s
        when "json" then report.render_json
        when "sarif" then report.render_sarif
        when "html" then report.render_html
        else report.render_text
        end
      end

      # --- gate helpers -----------------------------------------------------

      def gate_format(value)
        format = value.to_s.strip.downcase
        format = "text" if format.empty?
        format = "text" if format == "terminal"
        return format if GATE_FORMATS.include?(format)

        raise Validation::Error,
              "unknown output format #{value.inspect} (choose from #{GATE_FORMATS.join(', ')})"
      end

      def finish_gate(outcome, code)
        format = gate_format(options[:format])
        write_gate_reports(outcome, format)
        emit_gate(outcome, format)
        return if outcome.passed?

        error = Validation::Error.new(
          outcome.failure_message || "validation failed",
          code: code,
        )
        error.diagnostics = outcome.diagnostics
        raise error
      end

      def write_gate_reports(outcome, format)
        if options[:report]
          target_format = if %w[json sarif html].include?(format)
                            format
                          else
                            format_from_path(options[:report])
                          end
          write_file(options[:report], render_diagnostics(outcome, target_format))
        end
        return unless options[:sarif]

        write_file(options[:sarif], diagnostics_report(outcome).render_sarif)
      end

      def emit_gate(outcome, format)
        case format
        when "json"
          puts outcome.report.render_json
        when "yaml"
          puts outcome.report.to_yaml
        when "sarif"
          puts diagnostics_report(outcome).render_sarif
        when "html"
          puts diagnostics_report(outcome).render_html
        else
          outcome.text_lines.each { |line| puts line }
          puts_coverage_comment(outcome)
        end
      end

      def puts_coverage_comment(outcome)
        return unless outcome.is_a?(Validation::CoverageOutcome)
        return if outcome.comment.nil?

        comment = outcome.comment.generate_comment
        puts comment if comment
      end

      def write_coverage_report(outcome)
        out = options[:out] || "coverage_report.json"
        content = if %w[.yaml .yml].include?(File.extname(out.to_s).downcase)
                    outcome.report.to_yaml
                  else
                    outcome.report.render_json
                  end
        write_file(out, content)
      end

      def write_comment(outcome)
        return if options[:comment].to_s.empty?

        comment = outcome.comment&.generate_comment
        write_file(options[:comment], comment) if comment
      end

      def diagnostics_report(outcome)
        GraphDiagnosticReport.new(diagnostics: outcome.diagnostics,
                                  config_paths: [])
      end

      def render_diagnostics(outcome, format)
        report = diagnostics_report(outcome)
        case format.to_s
        when "json" then report.render_json
        when "sarif" then report.render_sarif
        when "html" then report.render_html
        else report.render_text
        end
      end

      def format_from_path(path)
        name = path.to_s.downcase
        return "sarif" if name.end_with?(".sarif", ".sarif.json")
        return "json" if name.end_with?(".json")
        return "html" if name.end_with?(".html", ".htm")

        "text"
      end

      def write_file(path, content)
        expanded = File.expand_path(path)
        FileUtils.mkdir_p(File.dirname(expanded))
        File.write(expanded, content)
        expanded
      end
    end
  end
end
