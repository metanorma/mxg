# frozen_string_literal: true

module NextGraph
  # expressir.validate-svgmap — the source-layer svgmap gate (#95): every
  # `__expressg` `[.svgmap]` block's image exists, and its ordinal markers
  # match the SVG's anchor-wrapped shapes, with the committed baseline
  # flooring standing violations (only new ones fail).
  class ExpressirValidateSvgmap < GraphProcessAction
    include ValidationActionSupport
    method_name "validate-svgmap"

    def call
      manifest = manifest_path(inputs.fetch("manifest"))
      write_baseline = process.args["write_baseline"] == true
      outcome = Validation::SvgmapGate.new(
        manifest: manifest,
        baseline: arg_path("baseline"),
        write_baseline: write_baseline,
      ).call
      path = write_report(outcome, "svgmap_report.json")
      write_sarif(outcome)
      fail_on(outcome, "mxg:svgmap/failed")
      report_model(outcome, path)
    end
  end
end
