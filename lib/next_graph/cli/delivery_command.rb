# frozen_string_literal: true

require "thor"
require "json"
require "fileutils"

module NextGraph
  # `mxg delivery ...` (#72): the delivery verification commands over a
  # built site directory — `verify` holds the site's link/fragment/shape
  # census against an expectations manifest and (optionally) a page
  # inventory baseline; `verify-published` runs the same verification over
  # an already-published artifact (a site directory or the shipped zip)
  # with no rebuild of the corpus.
  #
  # The verify report JSON (`--out`) has the delivery report shape the
  # expectations manifests (`srl-expectations.yaml`,
  # `part2-expectations.yaml`, `smol-expectations.yaml`) are stated
  # against; the same run's findings ride the typed GraphDiagnostic model
  # and its JSON / SARIF channels (`--format`, `--report`, `--sarif`).
  class DeliveryCommand < Thor
    namespace "delivery"

    def self.exit_on_failure?
      true
    end

    desc "verify SITE_DIR",
         "Verify a built delivery site: cross-file links and fragments " \
         "resolve, the diagnostic census, site inventory, page-shape " \
         "census, svgmap hotspots and the per-page inventory; enforces an " \
         "expectations manifest when given and fails on violations"
    option :expectations, type: :string,
                          desc: "YAML expectations manifest (thresholds)"
    option :out, type: :string,
                 desc: "write the verification report as JSON to this path"
    option :fragments, type: :boolean, default: true,
                       desc: "check cross-file fragments (--no-fragments: file existence only)"
    option :inventory_baseline, type: :string,
                                desc: "YAML per-page inventory baseline (page => imgs/links)"
    option :format, type: :string, default: "text",
                    desc: "diagnostics format: text | json | sarif | html"
    option :report, type: :string,
                    desc: "write the diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the diagnostics report as SARIF to FILE"
    option :json, type: :boolean,
                  desc: "print the verification report JSON on stdout"
    def verify(site_dir)
      path = File.expand_path(site_dir)
      raise Delivery::Error, "site directory not found: #{site_dir}" unless File.directory?(path)

      run_verify(path)
    end

    desc "verify-published ARTIFACT",
         "Verify the last published delivery artifact (a site directory or " \
         "the shipped zip) against an expectations manifest without " \
         "rebuilding the corpus (expectations-only change gate)"
    option :expectations, type: :string,
                          desc: "YAML expectations manifest (thresholds)"
    option :out, type: :string,
                 desc: "write the verification report as JSON to this path"
    option :fragments, type: :boolean, default: true,
                       desc: "check cross-file fragments (--no-fragments: file existence only)"
    option :inventory_baseline, type: :string,
                                desc: "YAML per-page inventory baseline (page => imgs/links)"
    option :format, type: :string, default: "text",
                    desc: "diagnostics format: text | json | sarif | html"
    option :report, type: :string,
                    desc: "write the diagnostics report to FILE (format from extension)"
    option :sarif, type: :string,
                   desc: "write the diagnostics report as SARIF to FILE"
    option :json, type: :boolean,
                  desc: "print the verification report JSON on stdout"
    def verify_published(artifact)
      Delivery::PublishedArtifact.with_site(artifact) do |site_dir|
        run_verify(site_dir)
      end
    end

    no_commands do
      def self.format_names
        %w[text json sarif html]
      end

      def run_verify(site_dir)
        outcome = build_outcome(site_dir)
        write_reports(outcome)
        emit(outcome)
        fail_on(outcome)
      end

      def build_outcome(site_dir)
        Delivery::Verifier.new(
          site_dir,
          expectations: load_expectations,
          check_fragments: options[:fragments] != false,
          inventory_baseline: load_baseline,
        ).verify
      end

      def load_expectations
        return unless options[:expectations]

        Delivery::Expectations.load(options[:expectations])
      end

      def load_baseline
        return unless options[:inventory_baseline]

        Delivery::PageInventory.load_baseline(
          File.read(File.expand_path(options[:inventory_baseline]))
        )
      rescue SystemCallError => e
        raise Delivery::Error,
              "inventory baseline cannot be read: #{options[:inventory_baseline]}: #{e.message}"
      end

      def write_reports(outcome)
        if options[:out]
          write_file(options[:out], outcome.report.render_json)
        end
        write_file(options[:sarif], diagnostics_report(outcome).render_sarif) if options[:sarif]
        if options[:report]
          format = machine_format?(options[:format]) ? options[:format] : format_from_path(options[:report])
          write_file(options[:report], render_diagnostics(outcome, format))
        end
      end

      def emit(outcome)
        if options[:json]
          puts outcome.report.render_json
          return
        end
        format = format_or_error(options[:format])
        if machine_format?(format)
          puts render_diagnostics(outcome, format)
          return
        end
        puts outcome.summary
        outcome.diagnostics.each { |diagnostic| puts diagnostic.to_s }
        puts "verify: ok" if outcome.passed?
      end

      def fail_on(outcome)
        return if outcome.passed?

        error = Delivery::Error.new(outcome.failure_message,
                                    code: "mxg:delivery/verify-failed")
        error.diagnostics = outcome.diagnostics
        raise error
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

      def format_or_error(value)
        format = value.to_s.strip.downcase
        format = "text" if format.empty?
        return format if self.class.format_names.include?(format)

        raise Delivery::Error,
              "unknown diagnostics format #{value.inspect} (choose from #{self.class.format_names.join(', ')})"
      end

      def format_from_path(path)
        name = path.to_s.downcase
        return "sarif" if name.end_with?(".sarif", ".sarif.json")
        return "json" if name.end_with?(".json")
        return "html" if name.end_with?(".html", ".htm")

        "text"
      end

      def machine_format?(format)
        %w[json sarif html].include?(format.to_s)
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
