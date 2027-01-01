# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module RuntimePath
    # The XSLT runtime lanes and the data-driven conformance suite over the
    # constructs Metanorma flavor stylesheets use.
    #
    # Two lanes share the transform surface:
    #
    # - `:leptris`  — the native Leptris XSLT engine
    #   (`Leptris::XML::XSLT.parse/parse_file`, XSLT 1.0-3.0). It evaluates
    #   XSLT 3.0 instructions (`xsl:sequence`, `xsl:perform-sort`, FLWOR,
    #   `for-each-group`, keys, attribute sets, modes) but does not register
    #   host extension functions used by legacy Metanorma 1.0 stylesheets
    #   (`xalan:nodeset`, `xalan:evaluate`, `java:*`), does not compile
    #   `xsl:function` in the bundled engine (leptris/leptris#2703), and its
    #   `parse_file` does not resolve relative `xsl:import` hrefs (profile
    #   stylesheets such as a flavor's `outputs/pdf/pdf.xsl`).
    # - `:portable` — the pure-Ruby Moxml XSLT 2.0/3.0 lane over the XPath
    #   2.0/3.1 engine (`Moxml::XSLT.compile`), no native processor. It
    #   supports `xsl:function`, grouping, keys and relative imports; it does
    #   not support every 3.0 instruction (`xsl:perform-sort`) or XPath 3.1
    #   arrow expressions in the bundled moxml.
    module Xslt
      LANES = %i[leptris portable].freeze
      XSL_NAMESPACE = RuntimePath::XSLT_NAMESPACE

      class << self
        def lanes
          LANES
        end

        # Transform +source+ (XML string) with +stylesheet+ (XSLT source
        # string or file path) on +lane+. Returns the serialized result.
        def transform(stylesheet, source, lane: :leptris, base_uri: nil,
                      params: nil)
          case lane.to_sym
          when :leptris
            transform_leptris(stylesheet, source, params: params)
          when :portable
            transform_portable(stylesheet, source, base_uri: base_uri,
                                                 params: params)
          else
            raise Error.new(
              "unknown XSLT lane #{lane.inspect} (use #{LANES.join(', ')})",
              code: "mxg:runtime/unknown-xslt-lane",
            )
          end
        end

        # The XSLT version declared by a stylesheet (`version` attribute of
        # the xsl:stylesheet / xsl:transform root), or nil.
        def declared_version(stylesheet)
          text = stylesheet_text(stylesheet)
          match = text.match(
            /<(?:xsl:)?(?:stylesheet|transform)\b[^>]*\bversion\s*=\s*["']([^"']+)["']/m,
          )
          match && match[1]
        end

        # The stylesheet text: a readable file path is read, anything else
        # is treated as the stylesheet source.
        def stylesheet_text(stylesheet)
          return stylesheet.to_s unless stylesheet.is_a?(String)

          File.file?(stylesheet) ? File.read(stylesheet) : stylesheet
        end

        def transform_leptris(stylesheet, source, params: nil)
          require "leptris"

          sheet = if stylesheet.is_a?(String) && File.file?(stylesheet)
                    ::Leptris::XML::XSLT.parse_file(stylesheet)
                  else
                    ::Leptris::XML::XSLT.parse(stylesheet_text(stylesheet))
                  end
          document = ::Leptris::XML::Document.parse(source.to_s)
          result = if params.nil? || params.empty?
                     sheet.apply_to(document)
                   else
                     sheet.apply_to(document, params: params)
                   end
          result.to_s
        end

        def transform_portable(stylesheet, source, base_uri: nil, params: nil)
          require "moxml"

          context = ::Moxml.new(:leptris)
          uri = base_uri
          uri ||= stylesheet if stylesheet.is_a?(String) && File.file?(stylesheet)
          compiled = ::Moxml::XSLT.compile(
            stylesheet_text(stylesheet), context: context, base_uri: uri,
          )
          document = context.parse(source.to_s)
          if params.nil? || params.empty?
            compiled.apply_to_string(document)
          else
            compiled.apply_to_string(document, params: params)
          end
        end
      end

      # One conformance case: a stylesheet exercising a construct Metanorma
      # flavor stylesheets use, its source document, the expected output
      # fragment and whether the lane is expected to support it (`supported`)
      # or to report the documented blocker (`blocked`, with the expected
      # error fragment and the tracking issue).
      class XsltConformanceCase < Lutaml::Model::Serializable
        attribute :id, :string
        attribute :description, :string
        attribute :lane, :string
        attribute :stylesheet, :string
        attribute :source, :string
        attribute :expect, :string
        attribute :status, :string, default: "supported"
        attribute :error, :string
        attribute :issue, :string

        key_value do
          map "id", to: :id
          map "description", to: :description
          map "lane", to: :lane
          map "stylesheet", to: :stylesheet
          map "source", to: :source
          map "expect", to: :expect
          map "status", to: :status
          map "error", to: :error
          map "issue", to: :issue
        end
      end

      # The conformance fixture file: a list of cases.
      class XsltConformanceCaseFile < Lutaml::Model::Serializable
        attribute :schema_version, :string, default: "1"
        attribute :cases, XsltConformanceCase, collection: true,
                                               default: -> { [] }

        key_value do
          map "schema_version", to: :schema_version
          map "cases", to: :cases
        end
      end

      # The result of one conformance case: whether the lane produced the
      # expected output, reported the documented blocker, or the engine
      # advanced and now passes a previously blocked case ("fixed").
      class XsltCaseResult
        attr_reader :case_id, :lane, :declared_status, :outcome, :output,
                    :error, :issue

        def initialize(case_id:, lane:, declared_status:, outcome:,
                       output: nil, error: nil, issue: nil)
          @case_id = case_id.to_s
          @lane = lane.to_s
          @declared_status = declared_status.to_s
          @outcome = outcome.to_s
          @output = output
          @error = error
          @issue = issue
        end

        def passed?
          %w[supported blocked fixed].include?(outcome)
        end

        def fixed?
          outcome == "fixed"
        end

        def blocked?
          outcome == "blocked"
        end

        def failed?
          outcome == "failed"
        end

        def to_report
          {
            "id" => case_id,
            "lane" => lane,
            "declared_status" => declared_status,
            "outcome" => outcome,
            "passed" => passed?,
            "error" => error,
            "issue" => issue,
          }.compact
        end
      end

      # Run the conformance cases against the engine lanes. A `supported`
      # case must produce output containing its expected fragment; a
      # `blocked` case passes when the lane still raises the documented
      # error, and reports `fixed` when it now produces the expected output
      # (so upgrading the engine turns the case green without editing the
      # fixture).
      class XsltConformance
        attr_reader :cases

        def self.load(path)
          file = XsltConformanceCaseFile.from_yaml(File.read(path))
          new(file.cases)
        end

        def initialize(cases)
          @cases = Array(cases)
        end

        def run
          cases.map { |item| run_case(item) }
        end

        def report
          results = run
          {
            "schema_version" => "1",
            "summary" => summary(results),
            "cases" => results.map(&:to_report),
          }
        end

        private

        def run_case(item)
          output = Xslt.transform(item.stylesheet, item.source,
                                  lane: item.lane.to_sym)
          if item.status == "blocked"
            outcome = output.to_s.include?(item.expect.to_s) ? "fixed" : "failed"
            XsltCaseResult.new(
              case_id: item.id, lane: item.lane,
              declared_status: item.status, outcome: outcome,
              output: output, issue: item.issue,
              error: outcome == "failed" ? "expected blocked error, got output" : nil,
            )
          else
            matches = output.to_s.include?(item.expect.to_s)
            XsltCaseResult.new(
              case_id: item.id, lane: item.lane,
              declared_status: item.status,
              outcome: matches ? "supported" : "failed",
              output: output,
              error: matches ? nil : "expected #{item.expect.inspect} in output",
            )
          end
        rescue StandardError => e
          if item.status == "blocked" && documented_blocker?(item, e)
            XsltCaseResult.new(
              case_id: item.id, lane: item.lane,
              declared_status: item.status, outcome: "blocked",
              error: e.message.to_s.lines.first.to_s.strip,
              issue: item.issue,
            )
          else
            XsltCaseResult.new(
              case_id: item.id, lane: item.lane,
              declared_status: item.status, outcome: "failed",
              error: "#{e.class}: #{e.message.to_s.lines.first.to_s.strip}",
              issue: item.issue,
            )
          end
        end

        def documented_blocker?(item, error)
          expected = item.error.to_s
          return true if expected.empty?

          error.message.to_s.include?(expected)
        end

        def summary(results)
          {
            "cases" => results.size,
            "supported" => results.count { |item| item.outcome == "supported" },
            "blocked" => results.count(&:blocked?),
            "fixed" => results.count(&:fixed?),
            "failed" => results.count(&:failed?),
          }
        end
      end
    end
  end
end

module NextGraph
  module RuntimePath
    XsltConformanceCase = Xslt::XsltConformanceCase
    XsltConformanceCaseFile = Xslt::XsltConformanceCaseFile
    XsltCaseResult = Xslt::XsltCaseResult
    XsltConformance = Xslt::XsltConformance
  end
end
