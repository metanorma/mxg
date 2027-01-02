# frozen_string_literal: true

require "fileutils"

module NextGraph
  # delivery.verify — verify a built delivery site against the delivery
  # contract (#72): the link/fragment/svgmap-hotspot census, the diagnostic
  # census, site inventory, page-shape census and per-page inventory,
  # held against an expectations manifest and (optionally) a page-inventory
  # baseline. Writes the verify report JSON (the `out` arg, or
  # `<step_dir>/verify_report.json`) and an optional SARIF diagnostics
  # report, and fails the step with the typed GraphDiagnostic findings when
  # the gate is not met.
  class DeliveryVerify < GraphProcessAction
    method_name "verify"

    def call
      model = inputs.fetch("site")
      site_dir = site_dir_of(model)
      expectations = load_expectations
      baseline = load_baseline
      outcome = Delivery::Verifier.new(
        site_dir,
        expectations: expectations,
        check_fragments: check_fragments,
        inventory_baseline: baseline,
      ).verify
      report_path = write_report(outcome)
      write_sarif(outcome)
      fail_on(outcome) unless outcome.passed?

      GraphModel.new(
        id: result_id, kind: result_kind, path: report_path,
        content: outcome.report,
        attributes: GraphRecord.new([
                                      ["report_path", report_path],
                                      ["passed", outcome.passed?]
                                    ]),
        provenance: provenance,
      )
    end

    private

    # the built site directory the input model carries
    def site_dir_of(model)
      candidates = [model.root, model.path].compact.map(&:to_s)
      directory = candidates.find { |path| File.directory?(path) }
      return directory if directory

      raise GraphActionError,
            "delivery.verify: site model #{model.id} (#{model.kind}) has no site directory"
    end

    def check_fragments
      arg = process.args["check_fragments"]
      arg.nil? ? true : arg == true
    end

    def load_expectations
      arg = process.args["expectations"]
      return nil if arg.to_s.empty?

      Delivery::Expectations.load(workspace.resolve_data_path(arg, nil, workspace.sample))
    end

    def load_baseline
      arg = process.args["inventory_baseline"]
      return nil if arg.to_s.empty?

      path = workspace.resolve_data_path(arg, nil, workspace.sample)
      Delivery::PageInventory.load_baseline(File.read(path))
    rescue SystemCallError => e
      raise GraphActionError,
            "delivery.verify: inventory baseline cannot be read: #{arg}: #{e.message}"
    end

    def report_path
      arg = process.args["out"]
      return File.join(step_dir, "verify_report.json") if arg.to_s.empty?

      File.expand_path(arg, workspace.sample)
    end

    def write_report(outcome)
      path = report_path
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, outcome.report.render_json)
      path
    end

    def write_sarif(outcome)
      arg = process.args["sarif"]
      return if arg.to_s.empty?

      path = File.expand_path(arg, workspace.sample)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, diagnostics_report(outcome).render_sarif)
    end

    def diagnostics_report(outcome)
      GraphDiagnosticReport.new(diagnostics: outcome.diagnostics,
                                config_paths: [])
    end

    def fail_on(outcome)
      error = GraphActionError.new(outcome.failure_message,
                                   code: "mxg:delivery/verify-failed")
      error.diagnostics = outcome.diagnostics
      raise error
    end
  end
end
