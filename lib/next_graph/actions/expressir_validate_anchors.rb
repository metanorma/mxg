# frozen_string_literal: true

module NextGraph
  # expressir.validate-anchors — the rendered schema-doc anchor gate (#94):
  # every schema cross-reference has an anchor in its HTML and every
  # in-page `href="#..."` hits an id. Writes the anchor report JSON and
  # optional SARIF diagnostics, and fails the step on dead links.
  class ExpressirValidateAnchors < GraphProcessAction
    include ValidationActionSupport
    method_name "validate-anchors"

    def call
      documents = model_path(inputs.fetch("documents"))
      outcome = Validation::AnchorValidation.new(schema_docs: documents).call
      path = write_report(outcome, "anchor_report.json")
      write_sarif(outcome)
      fail_on(outcome, "mxg:anchors/failed")
      report_model(outcome, path)
    end
  end
end
