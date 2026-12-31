# frozen_string_literal: true

require "json"

module NextGraph
  # The EXPRESS corpus validation gates (#93–#96), ported from Suma's
  # `validate` family and Expressir's load/coverage gates:
  #
  #   Validation::CorpusGraph          the declared-element graph of a schema
  #                                    collection (schema, declarations,
  #                                    USE/REFERENCE interfaces, visibility)
  #   Validation::ClosureValidator     referential closure over the corpus
  #                                    graph (`validate closure`)
  #   Validation::ClosureValidation    the closure gate (report, diagnostics,
  #                                    optional documentation-layer merge)
  #   Validation::SchemaIndex          repository index with interface-scoped
  #                                    element lookup
  #   Validation::LinkValidator        documentation `<<express:...>>` link
  #                                    resolution (`validate links`)
  #   Validation::LinkValidation       the link gate orchestrator
  #   Validation::AnchorValidator      rendered schema-doc anchor checks
  #                                    (`validate anchors`)
  #   Validation::AnchorValidation     the anchor gate
  #   Validation::SvgmapValidator      source svgmap block checks
  #                                    (`validate svgmap`)
  #   Validation::SvgmapGate           the svgmap baseline ratchet gate
  #   Validation::MappingDrift         module mapping.yaml drift
  #                                    (`validate mappings`)
  #   Validation::MappingDriftGate     the mapping baseline ratchet gate
  #   Validation::LoadValidation       `expressir validate load` parity
  #   Validation::CoverageGate         `expressir coverage` + threshold/comment
  #                                    gate parity
  #   Validation::KeyBaseline          the committed `entries: [{key}]` baseline
  #                                    consumed by the svgmap and mapping gates
  #                                    through the lutaml-model serializer
  #
  # Every gate returns a Validation::Outcome: a typed report model, typed
  # GraphDiagnostic findings (JSON / SARIF channels) and a pass/fail verdict.
  module Validation
    # a validation gate could not run (missing baseline, unreadable manifest)
    class Error < GraphError
      DEFAULT_CODE = "mxg:validation/error"
    end

    # the JSON value-map that keeps empty collections in serialized models
    EMPTY = { to: { empty: :empty } }.freeze

    # Pretty-print a lutaml model's JSON through the model framework's own
    # serialization (never a hand-written serializer).
    module PrettyJson
      def render_json
        JSON.pretty_generate(JSON.parse(to_json))
      end
    end

    autoload :Outcome,            "next_graph/validation/outcome"
    autoload :CorpusGraph,        "next_graph/validation/corpus_graph"
    autoload :UnresolvedReference, "next_graph/validation/closure_validator"
    autoload :ClosureReport,      "next_graph/validation/closure_validator"
    autoload :ClosureValidator,   "next_graph/validation/closure_validator"
    autoload :ClosureValidation,  "next_graph/validation/closure_validation"
    autoload :SchemaIndex,        "next_graph/validation/schema_index"
    autoload :LinkIssue,          "next_graph/validation/link_validator"
    autoload :LinkReport,         "next_graph/validation/link_validator"
    autoload :LinkValidator,      "next_graph/validation/link_validator"
    autoload :LinkValidation,     "next_graph/validation/link_validation"
    autoload :AnchorReport,       "next_graph/validation/anchor_validator"
    autoload :AnchorValidator,    "next_graph/validation/anchor_validator"
    autoload :AnchorValidation,   "next_graph/validation/anchor_validator"
    autoload :KeyEntry,           "next_graph/validation/key_baseline"
    autoload :KeyBaseline,        "next_graph/validation/key_baseline"
    autoload :SvgmapFinding,      "next_graph/validation/svgmap_validator"
    autoload :SvgmapReport,       "next_graph/validation/svgmap_validator"
    autoload :SvgmapViolation,    "next_graph/validation/svgmap_validator"
    autoload :SvgmapValidator,    "next_graph/validation/svgmap_validator"
    autoload :SvgmapGate,         "next_graph/validation/svgmap_gate"
    autoload :MappingDriftEntry,  "next_graph/validation/mapping_drift"
    autoload :MappingDriftReport, "next_graph/validation/mapping_drift"
    autoload :MappingDrift,       "next_graph/validation/mapping_drift"
    autoload :MappingDriftGate,   "next_graph/validation/mapping_drift_gate"
    autoload :LoadIssue,          "next_graph/validation/load_validation"
    autoload :LoadReport,         "next_graph/validation/load_validation"
    autoload :LoadValidation,     "next_graph/validation/load_validation"
    autoload :CoverageElement,    "next_graph/validation/coverage_report"
    autoload :CoverageFileReport, "next_graph/validation/coverage_report"
    autoload :CoverageDirectoryReport, "next_graph/validation/coverage_report"
    autoload :CoverageOverall,    "next_graph/validation/coverage_report"
    autoload :CoverageReport,     "next_graph/validation/coverage_report"
    autoload :CoverageAnalysis,   "next_graph/validation/coverage_analysis"
    autoload :CoverageComment,    "next_graph/validation/coverage_comment"
    autoload :CoverageOutcome,    "next_graph/validation/coverage_gate"
    autoload :CoverageGate,       "next_graph/validation/coverage_gate"

    # The default exclusion list the documentation-coverage gate applies
    # (`documentation-coverage.yml`): SELECT and ENUMERATION types, subtype
    # constraints, variables and inner functions are not documentation-
    # scored.
    COVERAGE_EXCLUDES = %w[
      TYPE:SELECT TYPE:ENUMERATION SUBTYPE_CONSTRAINT VARIABLE FUNCTION:INNER
    ].freeze
  end
end
