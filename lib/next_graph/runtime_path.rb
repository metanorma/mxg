# frozen_string_literal: true

module NextGraph
  # The runtime-independence path (#47): MXG's document outputs are produced
  # by two replaceable runtimes instead of a Java-only stack:
  #
  # - XSLT (`RuntimePath::Xslt`): presentation XML -> XSL-FO through the
  #   native Leptris XSLT engine (XSLT 1.0-3.0) or the pure-Ruby Moxml XSLT
  #   2.0/3.0 lane, with a data-driven conformance suite over the constructs
  #   Metanorma flavor stylesheets use (`XsltConformance`) and an audit of
  #   the real flavor XSLTs installed by the pinned flavor gems
  #   (`FlavorXsltAudit`: declared version, Java/Xalan/EXSLT extension
  #   dependencies, engine compile result).
  # - FO -> PDF (`RuntimePath::FoPdf`): an XSL-FO 1.1 document plus its
  #   assets/fonts rendered to PDF bytes through a pluggable backend (the
  #   Arrolio FO front end when the arrolio gem is installed), with typed
  #   unavailable-backend errors and an FO construct summary used by the
  #   interface fixture.
  #
  # The fixture payloads and the interface contract notes live under
  # `spec/next_graph/fixtures/runtime_path/`.
  module RuntimePath
    XSLT_NAMESPACE = "http://www.w3.org/1999/XSL/Transform"
    FO_NAMESPACE = "http://www.w3.org/1999/XSL/Format"

    # a runtime-path operation failed (unknown lane/backend, unavailable
    # backend, invalid FO, failed conformance case)
    class Error < GraphError
      DEFAULT_CODE = "mxg:runtime/error"
    end

    autoload :Xslt, "next_graph/runtime_path/xslt"
    autoload :XsltConformanceCase, "next_graph/runtime_path/xslt"
    autoload :XsltConformanceCaseFile, "next_graph/runtime_path/xslt"
    autoload :XsltCaseResult, "next_graph/runtime_path/xslt"
    autoload :XsltConformance, "next_graph/runtime_path/xslt"
    autoload :FlavorStylesheetAudit, "next_graph/runtime_path/flavor_xslt_audit"
    autoload :FlavorXsltAudit, "next_graph/runtime_path/flavor_xslt_audit"
    autoload :FoPdf, "next_graph/runtime_path/fo_pdf"
    autoload :FoPdfBackend, "next_graph/runtime_path/fo_pdf"
    autoload :ArrolioFoBackend, "next_graph/runtime_path/fo_pdf"
    autoload :FoSummary, "next_graph/runtime_path/fo_pdf"
  end
end
