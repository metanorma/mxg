# frozen_string_literal: true

module NextGraph
  module Projection
    # The marker interface for derive transforms that contribute typed
    # OutputModel-level derived views (#39/#40): a transform implements
    # `derived_view(entries, context)` returning a DerivedViewResult.
    module DerivedViewTransform
    end

    # One OutputModel-level derived view produced by a transform: its kind
    # (`amendments`, `locale_variants`), the deterministic report attached to
    # the OutputModel and the typed diagnostics it contributed.
    class DerivedViewResult
      attr_reader :kind, :report, :diagnostics

      def initialize(kind:, report:, diagnostics: [])
        @kind = kind.to_s
        @report = report
        @diagnostics = Array(diagnostics)
      end

      def valid?
        @diagnostics.none?(&:error?)
      end

      def to_report
        {
          "kind" => kind,
          "report" => report,
          "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
        }.compact
      end
    end

    # The collected OutputModel-level derived views (#39/#40/#41): the
    # amendment state / Records of Updates / change package, the
    # locale-variant parity, capability and routing report, and the formula
    # evaluations at usage. Also a standalone entry point for corpus
    # fixtures carrying NodeContracts.
    class DerivedViews
      SCHEMA_VERSION = "1"

      attr_reader :amendments, :locale_variants, :formulas, :diagnostics

      def initialize(amendments: nil, locale_variants: nil, formulas: nil,
                     diagnostics: [])
        @amendments = amendments
        @locale_variants = locale_variants
        @formulas = formulas
        @diagnostics = Array(diagnostics)
      end

      def valid?
        @diagnostics.none?(&:error?)
      end

      def to_report
        {
          "schema_version" => SCHEMA_VERSION,
          "amendments" => amendments,
          "locale_variants" => locale_variants,
          "formulas" => formulas,
          "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
        }.compact
      end

      def self.from_results(results)
        diagnostics = []
        amendments = nil
        locale_variants = nil
        formulas = nil
        Array(results).compact.each do |result|
          diagnostics.concat(Array(result.diagnostics))
          case result.kind.to_s
          when "amendments" then amendments = result.report
          when "locale_variants" then locale_variants = result.report
          when "formulas" then formulas = result.report
          end
        end
        new(amendments: amendments, locale_variants: locale_variants,
            formulas: formulas, diagnostics: diagnostics)
      end

      # Builds derived views directly from nodes (NodeContract / Projection::Node
      # / graph nodes) or entries, using the same transform options as a
      # projection derive stage:
      #   amendment: {through:, edition:, identity:, per_page:, route_prefix:}
      #   locale_variants: {required_locales:, policy:, capabilities:, ...}
      #   formulas: {environment:, contract:, attribute:}
      def self.build(nodes: nil, entries: nil, amendment: nil,
                     locale_variants: nil, formulas: nil)
        context = TransformContext.new(nodes: Array(nodes),
                                       entries: Array(entries))
        results = []
        if amendment
          transform = AmendmentFold::Transform.new(
            parameters: stringify(amendment),
          )
          results << transform.derived_view(entries, context)
        end
        if locale_variants
          transform = LocaleVariants::Transform.new(
            parameters: stringify(locale_variants),
          )
          results << transform.derived_view(entries, context)
        end
        if formulas
          transform = Formula::Transform.new(parameters: stringify(formulas))
          results << transform.derived_view(entries, context)
        end
        from_results(results.compact)
      end

      def self.stringify(value)
        case value
        when Hash
          value.each_with_object({}) do |(key, item), map|
            map[key.to_s] = stringify(item)
          end
        when Array
          value.map { |item| stringify(item) }
        else
          value
        end
      end
    end
  end
end
