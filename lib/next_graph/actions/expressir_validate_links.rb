# frozen_string_literal: true

module NextGraph
  # expressir.validate-links — documentation EXPRESS link validation (#94)
  # over a schema manifest and its documents: every `<<express:...>>` link
  # resolves against the interface-scoped schema index. Writes the link
  # report JSON and optional SARIF diagnostics, and fails the step with the
  # typed findings on unresolved links.
  class ExpressirValidateLinks < GraphProcessAction
    include ValidationActionSupport
    method_name "validate-links"

    def call
      manifest = manifest_path(inputs.fetch("manifest"))
      documents = model_path(inputs.fetch("documents"))
      outcome = Validation::LinkValidation.new(
        manifest: manifest, documents: documents,
      ).call
      path = write_report(outcome, "link_report.json")
      write_sarif(outcome)
      fail_on(outcome, "mxg:links/failed")
      report_model(outcome, path)
    end
  end
end
