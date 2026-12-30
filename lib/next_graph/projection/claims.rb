# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Projection
    # Typed obligation/permission claims and conformance mapping (#42):
    # typed normative statements (obligation, recommendation, permission,
    # prohibition, conformance assertion) attached to source nodes or edges;
    # conformance classes, requirements, tests and evidence as typed nodes;
    # typed requirement ↔ test ↔ evidence edges; a conformance evaluator
    # that computes the compliance mapping with typed diagnostics; and a
    # checklist/navigator projection driven by the normative statements.
    module Claims
      CHANNEL = "conformance"
      SCHEMA_VERSION = "1"

      MODALITIES = %w[
        obligation recommendation permission prohibition conformance-assertion
      ].freeze
      MODALITY_KEYWORDS = {
        "obligation" => "shall",
        "recommendation" => "should",
        "permission" => "may",
        "prohibition" => "shall not",
        "conformance-assertion" => "asserts",
      }.freeze
      MODALITY_ALIASES = {
        "obligation" => "obligation",
        "shall" => "obligation",
        "must" => "obligation",
        "mandatory" => "obligation",
        "required" => "obligation",
        "recommendation" => "recommendation",
        "should" => "recommendation",
        "recommended" => "recommendation",
        "permission" => "permission",
        "may" => "permission",
        "permitted" => "permission",
        "optional" => "permission",
        "allowed" => "permission",
        "prohibition" => "prohibition",
        "shall not" => "prohibition",
        "prohibited" => "prohibition",
        "forbidden" => "prohibition",
        "conformance-assertion" => "conformance-assertion",
        "conformance" => "conformance-assertion",
        "assertion" => "conformance-assertion",
        "conforms" => "conformance-assertion",
      }.freeze

      LINK_TYPES = %w[
        class-requirement requirement-test test-evidence requirement-evidence
      ].freeze
      LINK_ENDPOINTS = {
        "class-requirement" => %w[class requirement],
        "requirement-test" => %w[requirement test],
        "test-evidence" => %w[test evidence],
        "requirement-evidence" => %w[requirement evidence],
      }.freeze
      EVIDENCE_RESULTS = %w[pass fail partial not-applicable unknown].freeze
      TEST_METHODS = %w[test inspection analysis demonstration review].freeze
      TEST_STATUSES = %w[passed failed partial unverified not-applicable].freeze
      REQUIREMENT_STATUSES = %w[
        conformant nonconformant partial unverified not-applicable
      ].freeze
      NAVIGATOR_KINDS = %w[conformance-class requirement test evidence].freeze

      # One typed normative statement: the actor, modality (norm), action,
      # object, condition, optional norm identifier and the source node or
      # edge it is attached to.
      class NormativeStatement < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :id, :string
        attribute :modality, :string
        attribute :norm, :string
        attribute :actor, :string
        attribute :action, :string
        attribute :object, :string
        attribute :condition, :string
        attribute :text, :string
        attribute :concept, :string
        attribute :source_node, :string
        attribute :source_edge, :string

        key_value do
          map "id", to: :id
          map "modality", to: :modality
          map "norm", to: :norm
          map "actor", to: :actor
          map "action", to: :action
          map "object", to: :object
          map "condition", to: :condition
          map "text", to: :text
          map "concept", to: :concept
          map "source_node", to: :source_node
          map "source_edge", to: :source_edge
        end

        def self.modality_for(term)
          key = term.to_s.strip.downcase
          MODALITY_ALIASES.fetch(key) { key }
        end

        def keyword
          MODALITY_KEYWORDS.fetch(modality.to_s) { modality.to_s }
        end

        def wording
          core = [actor, keyword, action, object]
                 .map { |part| part.to_s.strip }
                 .reject(&:empty?)
                 .join(" ")
          core = text.to_s.strip if core.empty?
          condition_text = condition.to_s.strip
          core = "#{core} when #{condition_text}" unless condition_text.empty?
          core
        end

        def on_node?
          !source_node.to_s.strip.empty?
        end

        def on_edge?
          !source_edge.to_s.strip.empty?
        end

        def obligation?
          modality.to_s == "obligation"
        end

        def permission?
          modality.to_s == "permission"
        end

        def validation_errors
          errors = []
          if id.to_s.strip.empty?
            errors << "normative statement requires an id"
          end
          unless MODALITIES.include?(modality.to_s)
            errors << "normative statement modality must be one of " \
              "#{MODALITIES.join(', ')}, got #{modality.inspect}"
          end
          if source_node.to_s.strip.empty? && source_edge.to_s.strip.empty?
            errors << "normative statement must reference a source node or edge"
          end
          errors
        end
      end

      # A typed conformance class node.
      class ConformanceClass < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :id, :string
        attribute :address, :string
        attribute :name, :string
        attribute :level, :string
        attribute :description, :string

        key_value do
          map "id", to: :id
          map "address", to: :address
          map "name", to: :name
          map "level", to: :level
          map "description", to: :description
        end

        def label
          name.to_s.strip.empty? ? id.to_s : name.to_s
        end

        def validation_errors
          errors = []
          if id.to_s.strip.empty?
            errors << "conformance class requires an id"
          end
          errors
        end
      end

      # A typed requirement node; its normative statement drives projection.
      class Requirement < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :id, :string
        attribute :address, :string
        attribute :title, :string
        attribute :description, :string
        attribute :statement, NormativeStatement
        attribute :statement_id, :string
        attribute :source_node, :string

        key_value do
          map "id", to: :id
          map "address", to: :address
          map "title", to: :title
          map "description", to: :description
          map "statement", to: :statement
          map "statement_id", to: :statement_id
          map "source_node", to: :source_node
        end

        def resolved_statement(statements_index)
          return statement if statement
          return nil if statement_id.to_s.strip.empty?

          statements_index[statement_id.to_s]
        end

        def validation_errors
          errors = []
          if id.to_s.strip.empty?
            errors << "requirement requires an id"
          end
          if statement
            statement.validation_errors.each do |message|
              errors << "statement #{statement.id.inspect}: #{message}"
            end
          end
          errors
        end
      end

      # A typed test node (conformance test).
      class ConformanceTest < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :id, :string
        attribute :address, :string
        attribute :title, :string
        attribute :verification_method, :string, default: "test"
        attribute :description, :string
        attribute :source_node, :string

        key_value do
          map "id", to: :id
          map "address", to: :address
          map "title", to: :title
          map "method", to: :verification_method
          map "description", to: :description
          map "source_node", to: :source_node
        end

        def validation_errors
          errors = []
          if id.to_s.strip.empty?
            errors << "test requires an id"
          end
          unless TEST_METHODS.include?(verification_method.to_s)
            errors << "test method must be one of #{TEST_METHODS.join(', ')}, " \
              "got #{verification_method.inspect}"
          end
          errors
        end
      end

      # A typed evidence node.
      class ConformanceEvidence < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :id, :string
        attribute :address, :string
        attribute :title, :string
        attribute :result, :string, default: "unknown"
        attribute :artifact, :string
        attribute :description, :string
        attribute :source_node, :string

        key_value do
          map "id", to: :id
          map "address", to: :address
          map "title", to: :title
          map "result", to: :result
          map "artifact", to: :artifact
          map "description", to: :description
          map "source_node", to: :source_node
        end

        def validation_errors
          errors = []
          if id.to_s.strip.empty?
            errors << "evidence requires an id"
          end
          unless EVIDENCE_RESULTS.include?(result.to_s)
            errors << "evidence result must be one of " \
              "#{EVIDENCE_RESULTS.join(', ')}, got #{result.inspect}"
          end
          errors
        end
      end

      # A typed requirement ↔ test ↔ evidence (or class ↔ requirement) edge.
      class ConformanceLink < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :id, :string
        attribute :type, :string
        attribute :source, :string
        attribute :target, :string
        attribute :role, :string
        attribute :order, :integer

        key_value do
          map "id", to: :id
          map "type", to: :type
          map "source", to: :source
          map "target", to: :target
          map "role", to: :role
          map "order", to: :order
        end

        def validation_errors
          errors = []
          unless LINK_TYPES.include?(type.to_s)
            errors << "conformance link type must be one of " \
              "#{LINK_TYPES.join(', ')}, got #{type.inspect}"
          end
          if source.to_s.strip.empty? || target.to_s.strip.empty?
            errors << "conformance link requires a source and a target"
          end
          errors
        end
      end

      # The declared conformance model: statements, classes, requirements,
      # tests, evidence and typed links.
      class ConformanceModel < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :schema_version, :string, default: "1"
        attribute :statements, NormativeStatement, collection: true,
                                                   default: -> { [] }
        attribute :classes, ConformanceClass, collection: true,
                                              default: -> { [] }
        attribute :requirements, Requirement, collection: true,
                                              default: -> { [] }
        attribute :tests, ConformanceTest, collection: true,
                                           default: -> { [] }
        attribute :evidence, ConformanceEvidence, collection: true,
                                                  default: -> { [] }
        attribute :links, ConformanceLink, collection: true,
                                           default: -> { [] }

        key_value do
          map "schema_version", to: :schema_version
          map "statements", to: :statements
          map "classes", to: :classes
          map "requirements", to: :requirements
          map "tests", to: :tests
          map "evidence", to: :evidence
          map "links", to: :links
        end

        def self.from_nodes(nodes)
          NodeExtractor.new(nodes).model
        end

        def statements_index
          index = {}
          Array(statements).each do |statement|
            id = statement.id.to_s
            index[id] = statement unless id.strip.empty?
          end
          Array(requirements).each do |requirement|
            statement = requirement.statement
            next unless statement

            id = statement.id.to_s
            index[id] = statement unless id.strip.empty?
          end
          index
        end

        def validation_errors
          errors = []
          Array(statements).each do |statement|
            statement.validation_errors.each do |message|
              errors << "statement #{statement.id.inspect}: #{message}"
            end
          end
          Array(classes).each do |klass|
            klass.validation_errors.each do |message|
              errors << "class #{klass.id.inspect}: #{message}"
            end
          end
          Array(requirements).each do |requirement|
            requirement.validation_errors.each do |message|
              errors << "requirement #{requirement.id.inspect}: #{message}"
            end
          end
          Array(tests).each do |test|
            test.validation_errors.each do |message|
              errors << "test #{test.id.inspect}: #{message}"
            end
          end
          Array(evidence).each do |item|
            item.validation_errors.each do |message|
              errors << "evidence #{item.id.inspect}: #{message}"
            end
          end
          Array(links).each do |link|
            link.validation_errors.each do |message|
              errors << "link #{link.id.inspect}: #{message}"
            end
          end
          errors
        end
      end

      # One test in a conformance check, with its evidence verdict.
      class TestCheck < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :test_id, :string
        attribute :title, :string
        attribute :verification_method, :string
        attribute :status, :string
        attribute :evidence_ids, :string, collection: true, default: -> { [] }
        attribute :passing_evidence_ids, :string, collection: true,
                                                  default: -> { [] }
        attribute :failing_evidence_ids, :string, collection: true,
                                                  default: -> { [] }
        attribute :pending_evidence_ids, :string, collection: true,
                                                  default: -> { [] }

        key_value do
          map "test_id", to: :test_id
          map "title", to: :title
          map "method", to: :verification_method
          map "status", to: :status
          map "evidence_ids", to: :evidence_ids
          map "passing_evidence_ids", to: :passing_evidence_ids
          map "failing_evidence_ids", to: :failing_evidence_ids
          map "pending_evidence_ids", to: :pending_evidence_ids
        end
      end

      # The conformance check result for one requirement: the normative
      # statement, the traversed tests and evidence, and the computed status.
      class ConformanceCheckResult < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :requirement_id, :string
        attribute :address, :string
        attribute :title, :string
        attribute :status, :string
        attribute :statement, NormativeStatement
        attribute :tests, TestCheck, collection: true, default: -> { [] }
        attribute :test_ids, :string, collection: true, default: -> { [] }
        attribute :direct_evidence_ids, :string, collection: true,
                                                default: -> { [] }
        attribute :evidence_ids, :string, collection: true,
                                          default: -> { [] }

        key_value do
          map "requirement_id", to: :requirement_id
          map "address", to: :address
          map "title", to: :title
          map "status", to: :status
          map "statement", to: :statement
          map "tests", to: :tests
          map "test_ids", to: :test_ids
          map "direct_evidence_ids", to: :direct_evidence_ids
          map "evidence_ids", to: :evidence_ids
        end
      end

      # The compliance mapping: every requirement's conformance check result
      # plus the typed diagnostics of the traversal.
      class ComplianceMapping
        attr_reader :checks, :diagnostics, :model

        def initialize(checks:, diagnostics:, model: nil)
          @checks = Array(checks)
          @diagnostics = Array(diagnostics)
          @model = model
        end

        def valid?
          @diagnostics.none?(&:error?)
        end

        def conformant?
          valid? && @checks.all? do |check|
            %w[conformant not-applicable].include?(check.status)
          end
        end

        def check(requirement_id)
          @checks.find do |check|
            check.requirement_id.to_s == requirement_id.to_s
          end
        end

        def status_for(requirement_id)
          check(requirement_id)&.status
        end

        def summary
          REQUIREMENT_STATUSES.each_with_object({}) do |status, map|
            map[status] = @checks.count { |check| check.status.to_s == status }
          end
        end

        def to_report
          {
            "schema_version" => SCHEMA_VERSION,
            "checks" => @checks.map(&:to_hash),
            "summary" => summary,
            "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          }
        end
      end

      # A bidirectional conformance query result: every requirement, test and
      # evidence node reachable from the start node.
      class ConformanceTrace < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :start_id, :string
        attribute :found, :boolean, default: false
        attribute :requirement_ids, :string, collection: true, default: -> { [] }
        attribute :test_ids, :string, collection: true, default: -> { [] }
        attribute :evidence_ids, :string, collection: true, default: -> { [] }
        attribute :statement_ids, :string, collection: true, default: -> { [] }

        key_value do
          map "start_id", to: :start_id
          map "found", to: :found
          map "requirement_ids", to: :requirement_ids
          map "test_ids", to: :test_ids
          map "evidence_ids", to: :evidence_ids
          map "statement_ids", to: :statement_ids
        end

        def found?
          found == true
        end
      end

      # The conformance navigator: traverses requirement ↔ test ↔ evidence
      # (and class ↔ requirement) links bidirectionally.
      class Navigator
        EDGE_TYPES = LINK_TYPES

        attr_reader :model

        def initialize(model:)
          @model = model
          @classes = index_by_ref(Array(model.classes))
          @requirements = index_by_ref(Array(model.requirements))
          @tests = index_by_ref(Array(model.tests))
          @evidence = index_by_ref(Array(model.evidence))
          @statements = model.statements_index
        end

        def trace(id)
          key = id.to_s
          start = find_any(key)
          unless start
            return ConformanceTrace.new(
              start_id: key, found: false,
              requirement_ids: [], test_ids: [], evidence_ids: [],
              statement_ids: [],
            )
          end

          found = traverse(start)
          requirements = found.select { |(kind, _), _| kind == "requirement" }.values
          tests = found.select { |(kind, _), _| kind == "test" }.values
          evidence = found.select { |(kind, _), _| kind == "evidence" }.values
          statement_ids = requirements.filter_map do |requirement|
            statement = requirement.resolved_statement(@statements)
            statement&.id&.to_s
          end.map(&:to_s).reject(&:empty?).uniq.sort
          ConformanceTrace.new(
            start_id: start.id.to_s,
            found: true,
            requirement_ids: requirements.map { |item| item.id.to_s }.uniq.sort,
            test_ids: tests.map { |item| item.id.to_s }.uniq.sort,
            evidence_ids: evidence.map { |item| item.id.to_s }.uniq.sort,
            statement_ids: statement_ids,
          )
        end

        private

        def index_by_ref(collection)
          collection.each_with_object({}) do |item, map|
            id = item.id.to_s
            map[id] = item unless id.strip.empty?
            address = item.address.to_s
            map[address] ||= item unless address.strip.empty?
          end
        end

        def find_any(ref)
          @requirements[ref] || @tests[ref] || @evidence[ref] || @classes[ref]
        end

        def kind_of(object)
          case object
          when Requirement then "requirement"
          when ConformanceTest then "test"
          when ConformanceEvidence then "evidence"
          when ConformanceClass then "class"
          end
        end

        def traverse(start)
          queue = [[kind_of(start), start]]
          seen = {}
          found = {}
          until queue.empty?
            kind, object = queue.shift
            key = [kind, object.id.to_s]
            next if seen[key]

            seen[key] = true
            found[key] = object
            neighbors(object).each do |neighbor_kind, neighbor|
              next_key = [neighbor_kind, neighbor.id.to_s]
              queue << [neighbor_kind, neighbor] unless seen[next_key]
            end
          end
          found
        end

        def neighbors(object)
          results = []
          Array(@model.links).each do |link|
            endpoints = LINK_ENDPOINTS[link.type.to_s]
            next unless endpoints

            source_kind, target_kind = endpoints
            source = endpoint(link.source, source_kind)
            target = endpoint(link.target, target_kind)
            next unless source && target

            if source.equal?(object)
              results << [target_kind, target]
            elsif target.equal?(object)
              results << [source_kind, source]
            end
          end
          results.uniq { |kind, item| [kind, item.id.to_s] }
        end

        def endpoint(ref, kind)
          key = ref.to_s
          case kind
          when "class" then @classes[key]
          when "requirement" then @requirements[key]
          when "test" then @tests[key]
          when "evidence" then @evidence[key]
          end
        end
      end

      # The conformance evaluator: validates the conformance model, computes
      # each requirement's compliance mapping by traversing requirements →
      # tests → evidence, and reports typed diagnostics.
      class ConformanceEvaluator
        attr_reader :model

        def initialize(model: nil, nodes: nil)
          @model = model ||
            (nodes ? ConformanceModel.from_nodes(nodes) : ConformanceModel.new)
        end

        def evaluate
          diagnostics = []
          build_indexes(diagnostics)
          validate_model(diagnostics)
          checks = sorted_requirements.map do |requirement|
            check_requirement(requirement, diagnostics)
          end
          emit_orphan_diagnostics(diagnostics)
          ComplianceMapping.new(
            checks: checks, diagnostics: diagnostics, model: @model
          )
        end

        def trace(id)
          Navigator.new(model: @model).trace(id)
        end

        def navigator
          Navigator.new(model: @model)
        end

        private

        def error(message, code:, params: nil, remediation: nil)
          GraphDiagnostic.error(
            message, code: code, params: params, remediation: remediation,
            channel: Claims::CHANNEL,
          )
        end

        def warning(message, code:, params: nil, remediation: nil)
          GraphDiagnostic.warning(
            message, code: code, params: params, remediation: remediation,
            channel: Claims::CHANNEL,
          )
        end

        # --- indexes and validation -----------------------------------------

        def build_indexes(diagnostics)
          @requirements_index = {}
          @tests_index = {}
          @evidence_index = {}
          @classes_index = {}
          @all_ids = {}
          index_collection(@model.requirements, @requirements_index,
                           "requirement", diagnostics)
          index_collection(@model.tests, @tests_index, "test", diagnostics)
          index_collection(@model.evidence, @evidence_index, "evidence",
                           diagnostics)
          index_collection(@model.classes, @classes_index, "class", diagnostics)
          Array(@model.statements).each do |statement|
            id = statement.id.to_s
            next if id.strip.empty?

            register_id(id, statement, "statement", diagnostics)
          end
        end

        def index_collection(collection, map, kind, diagnostics)
          Array(collection).each do |object|
            id = object.id.to_s
            next if id.strip.empty?

            register_id(id, object, kind, diagnostics)
            map[id] ||= object
            address = object.address.to_s
            map[address] ||= object unless address.strip.empty?
          end
        end

        def register_id(id, object, kind, diagnostics)
          if @all_ids.key?(id) && !@all_ids[id].equal?(object)
            diagnostics << error(
              "conformance id #{id.inspect} is used by more than one object",
              code: "mxg:conformance/duplicate-id",
              params: { "id" => id, "kind" => kind },
            )
          else
            @all_ids[id] = object
          end
        end

        def validate_model(diagnostics)
          Array(@model.classes).each do |klass|
            if klass.id.to_s.strip.empty?
              diagnostics << error(
                "conformance class requires an id",
                code: "mxg:conformance/invalid-class",
                params: { "kind" => "class" },
              )
            end
          end

          Array(@model.requirements).each do |requirement|
            if requirement.id.to_s.strip.empty?
              diagnostics << error(
                "requirement requires an id",
                code: "mxg:conformance/invalid-requirement",
                params: { "kind" => "requirement" },
              )
            end
          end

          Array(@model.tests).each do |test|
            test.validation_errors.each do |message|
              diagnostics << error(
                message, code: "mxg:conformance/invalid-test",
                params: { "id" => test.id.to_s },
              )
            end
          end

          Array(@model.evidence).each do |item|
            item.validation_errors.each do |message|
              diagnostics << error(
                message, code: "mxg:conformance/invalid-evidence",
                params: { "id" => item.id.to_s },
              )
            end
          end

          all_statements.each do |statement|
            validate_statement(statement, diagnostics)
          end

          Array(@model.requirements).each do |requirement|
            next unless resolved_statement(requirement).nil?

            diagnostics << warning(
              "requirement #{requirement.id.inspect} has no normative statement",
              code: "mxg:conformance/requirement-statement-missing",
              params: { "requirement" => requirement.id.to_s },
              remediation: "attach a typed normative statement to the requirement",
            )
          end

          Array(@model.links).each do |link|
            validate_link(link, diagnostics)
          end
        end

        def validate_statement(statement, diagnostics)
          id = statement.id.to_s
          if id.strip.empty?
            diagnostics << error(
              "normative statement requires an id",
              code: "mxg:conformance/invalid-statement",
              params: { "id" => id },
            )
          end
          unless MODALITIES.include?(statement.modality.to_s)
            diagnostics << error(
              "normative statement #{id.inspect} has invalid modality " \
              "#{statement.modality.inspect}",
              code: "mxg:conformance/invalid-modality",
              params: { "statement" => id,
                        "modality" => statement.modality.to_s },
              remediation: "use one of #{MODALITIES.join(', ')}",
            )
          end
          return unless statement.source_node.to_s.strip.empty? &&
            statement.source_edge.to_s.strip.empty?

          diagnostics << warning(
            "normative statement #{id.inspect} is not attached to a source " \
            "node or edge",
            code: "mxg:conformance/statement-unsourced",
            params: { "statement" => id },
          )
        end

        def validate_link(link, diagnostics)
          id = link.id.to_s
          params = {
            "link" => id,
            "type" => link.type.to_s,
            "source" => link.source.to_s,
            "target" => link.target.to_s,
          }
          unless LINK_TYPES.include?(link.type.to_s)
            diagnostics << error(
              "conformance link has invalid type #{link.type.inspect}",
              code: "mxg:conformance/invalid-link",
              params: params,
              remediation: "use one of #{LINK_TYPES.join(', ')}",
            )
            return
          end
          if link.source.to_s.strip.empty? || link.target.to_s.strip.empty?
            diagnostics << error(
              "conformance link #{id.inspect} requires a source and a target",
              code: "mxg:conformance/invalid-link",
              params: params,
            )
            return
          end

          source_kind, target_kind = LINK_ENDPOINTS.fetch(link.type.to_s)
          source = find_any(link.source)
          target = find_any(link.target)
          missing = []
          missing << "source" unless source
          missing << "target" unless target
          unless missing.empty?
            diagnostics << error(
              "conformance link #{id.inspect} references missing " \
              "#{missing.join(' and ')}",
              code: "mxg:conformance/link-target-missing",
              params: params,
            )
            return
          end

          if object_kind(source) != source_kind
            diagnostics << error(
              "conformance link #{id.inspect} of type #{link.type.inspect} " \
              "requires a #{source_kind} source",
              code: "mxg:conformance/invalid-link",
              params: params,
            )
          end
          return unless object_kind(target) != target_kind

          diagnostics << error(
            "conformance link #{id.inspect} of type #{link.type.inspect} " \
            "requires a #{target_kind} target",
            code: "mxg:conformance/invalid-link",
            params: params,
          )
        end

        def all_statements
          list = Array(@model.statements) +
            Array(@model.requirements).filter_map(&:statement)
          list.uniq(&:object_id)
        end

        # --- compliance mapping ---------------------------------------------

        def sorted_requirements
          Array(@model.requirements).sort_by { |requirement| requirement.id.to_s }
        end

        def check_requirement(requirement, diagnostics)
          statement = resolved_statement(requirement)
          tests = tests_for_requirement(requirement).sort_by { |test| test.id.to_s }
          direct_evidence = evidence_for_requirement(requirement)
                            .sort_by { |item| item.id.to_s }
          test_checks = tests.map do |test|
            check_test(requirement, test, diagnostics)
          end
          status = requirement_status(test_checks, direct_evidence)

          if tests.empty? && direct_evidence.empty?
            diagnostics << warning(
              "requirement #{requirement.id.inspect} has no tests or evidence",
              code: "mxg:conformance/requirement-untested",
              params: { "requirement" => requirement.id.to_s },
              remediation: "link the requirement to a conformance test",
            )
          elsif status == "nonconformant"
            diagnostics << warning(
              "requirement #{requirement.id.inspect} is nonconformant",
              code: "mxg:conformance/requirement-nonconformant",
              params: { "requirement" => requirement.id.to_s },
            )
          elsif status == "partial"
            diagnostics << warning(
              "requirement #{requirement.id.inspect} is partially verified",
              code: "mxg:conformance/requirement-partial",
              params: { "requirement" => requirement.id.to_s },
            )
          end

          direct_ids = direct_evidence.map { |item| item.id.to_s }.uniq.sort
          evidence_ids = (test_checks.flat_map(&:evidence_ids) + direct_ids)
                           .uniq.sort
          ConformanceCheckResult.new(
            requirement_id: requirement.id.to_s,
            address: requirement.address.to_s.empty? ? requirement.id.to_s : requirement.address.to_s,
            title: requirement.title.to_s,
            status: status,
            statement: statement,
            tests: test_checks,
            test_ids: tests.map { |test| test.id.to_s }.uniq.sort,
            direct_evidence_ids: direct_ids,
            evidence_ids: evidence_ids,
          )
        end

        def check_test(requirement, test, diagnostics)
          evidence = evidence_for_test(test).sort_by { |item| item.id.to_s }
          status = test_status(evidence)
          if evidence.empty?
            diagnostics << warning(
              "test #{test.id.inspect} for requirement " \
              "#{requirement.id.inspect} has no evidence",
              code: "mxg:conformance/test-unverified",
              params: { "requirement" => requirement.id.to_s,
                        "test" => test.id.to_s },
              remediation: "link evidence to the test",
            )
          end

          passing = evidence.select { |item| item.result.to_s == "pass" }
                            .map { |item| item.id.to_s }.uniq.sort
          failing = evidence.select { |item| item.result.to_s == "fail" }
                            .map { |item| item.id.to_s }.uniq.sort
          pending = evidence
                    .reject do |item|
                      %w[pass fail not-applicable].include?(item.result.to_s)
                    end
                    .map { |item| item.id.to_s }.uniq.sort
          TestCheck.new(
            test_id: test.id.to_s,
            title: test.title.to_s,
            verification_method: test.verification_method.to_s,
            status: status,
            evidence_ids: evidence.map { |item| item.id.to_s }.uniq.sort,
            passing_evidence_ids: passing,
            failing_evidence_ids: failing,
            pending_evidence_ids: pending,
          )
        end

        def test_status(evidence)
          results = evidence.map { |item| item.result.to_s }
          return "unverified" if results.empty?
          return "not-applicable" if results.all?("not-applicable")

          active = results.reject { |result| result == "not-applicable" }
          return "failed" if active.include?("fail")
          return "passed" if active.all?("pass")
          if active.include?("pass") || active.include?("partial")
            return "partial"
          end

          "unverified"
        end

        def requirement_status(test_checks, direct_evidence)
          outcomes = test_checks.map(&:status) +
            direct_evidence.map { |item| evidence_outcome(item.result) }
          return "unverified" if outcomes.empty?
          return "not-applicable" if outcomes.all? { |outcome| outcome == "not-applicable" }

          active = outcomes.reject { |outcome| outcome == "not-applicable" }
          return "nonconformant" if active.include?("failed")
          return "conformant" if active.all? { |outcome| outcome == "passed" }
          if active.include?("passed") || active.include?("partial")
            return "partial"
          end

          "unverified"
        end

        def evidence_outcome(result)
          case result.to_s
          when "pass" then "passed"
          when "fail" then "failed"
          when "partial" then "partial"
          when "not-applicable" then "not-applicable"
          else "unverified"
          end
        end

        def emit_orphan_diagnostics(diagnostics)
          linked_tests = {}
          links_of("requirement-test").each do |link|
            test = find_test(link.target)
            linked_tests[test.id.to_s] = true if test
          end
          Array(@model.tests).reject do |test|
            linked_tests.key?(test.id.to_s)
          end.sort_by { |test| test.id.to_s }.each do |test|
            diagnostics << warning(
              "test #{test.id.inspect} is not linked to any requirement",
              code: "mxg:conformance/orphan-test",
              params: { "test" => test.id.to_s },
            )
          end

          linked_evidence = {}
          Array(@model.links).each do |link|
            next unless %w[test-evidence requirement-evidence].include?(link.type.to_s)

            item = find_evidence(link.target)
            linked_evidence[item.id.to_s] = true if item
          end
          Array(@model.evidence).reject do |item|
            linked_evidence.key?(item.id.to_s)
          end.sort_by { |item| item.id.to_s }.each do |item|
            diagnostics << warning(
              "evidence #{item.id.inspect} is not linked to any test or requirement",
              code: "mxg:conformance/orphan-evidence",
              params: { "evidence" => item.id.to_s },
            )
          end
        end

        # --- lookups --------------------------------------------------------

        def resolved_statement(requirement)
          requirement.resolved_statement(@model.statements_index)
        end

        def links_of(type)
          Array(@model.links).select { |link| link.type.to_s == type }
        end

        def tests_for_requirement(requirement)
          links_of("requirement-test").filter_map do |link|
            next unless refs_object?(link.source, requirement)

            find_test(link.target)
          end.uniq(&:object_id)
        end

        def evidence_for_test(test)
          links_of("test-evidence").filter_map do |link|
            next unless refs_object?(link.source, test)

            find_evidence(link.target)
          end.uniq(&:object_id)
        end

        def evidence_for_requirement(requirement)
          links_of("requirement-evidence").filter_map do |link|
            next unless refs_object?(link.source, requirement)

            find_evidence(link.target)
          end.uniq(&:object_id)
        end

        def refs_object?(ref, object)
          text = ref.to_s
          text == object.id.to_s ||
            (!object.address.to_s.empty? && text == object.address.to_s)
        end

        def find_any(ref)
          key = ref.to_s
          @requirements_index[key] || @tests_index[key] ||
            @evidence_index[key] || @classes_index[key]
        end

        def find_requirement(ref)
          @requirements_index[ref.to_s]
        end

        def find_test(ref)
          @tests_index[ref.to_s]
        end

        def find_evidence(ref)
          @evidence_index[ref.to_s]
        end

        def object_kind(object)
          case object
          when Requirement then "requirement"
          when ConformanceTest then "test"
          when ConformanceEvidence then "evidence"
          when ConformanceClass then "class"
          end
        end
      end

      # Builds a ConformanceModel from node contracts carrying claims: typed
      # requirement, test, evidence, class and normative-statement nodes,
      # with their link fields and explicit links.
      class NodeExtractor
        NODE_KINDS = {
          "requirement" => :requirement,
          "conformance-requirement" => :requirement,
          "test" => :test,
          "conformance-test" => :test,
          "evidence" => :evidence,
          "conformance-evidence" => :evidence,
          "conformance-class" => :class,
          "normative-statement" => :statement,
          "statement" => :statement,
          "claim" => :statement,
        }.freeze

        def initialize(nodes)
          @contracts = Array(nodes).map { |node| contract_for(node) }.compact
        end

        def model
          statements = []
          classes = []
          requirements = []
          tests = []
          evidence = []
          links = []
          @contracts
            .sort_by { |contract| [contract.address.to_s, contract.id.to_s] }
            .each do |contract|
              attrs = attributes_of(contract)
              id = attrs["id"].to_s.strip.empty? ? contract.id.to_s : attrs["id"].to_s
              case NODE_KINDS[contract.kind.to_s]
              when :requirement
                requirements << build_requirement(contract, attrs, id)
                links.concat(id_links("requirement-test", id, attrs["tests"]))
                links.concat(id_links("requirement-evidence", id, attrs["evidence"]))
              when :test
                tests << build_test(contract, attrs, id)
                links.concat(id_links("test-evidence", id, attrs["evidence"]))
              when :evidence
                evidence << build_evidence(contract, attrs, id)
              when :class
                classes << build_class(contract, attrs, id)
                links.concat(id_links("class-requirement", id, attrs["requirements"]))
              when :statement
                statements << build_statement(contract, attrs, id)
              end
              links.concat(explicit_links(attrs["links"]))
            end
          ConformanceModel.new(
            schema_version: SCHEMA_VERSION,
            statements: statements,
            classes: classes,
            requirements: requirements,
            tests: tests,
            evidence: evidence,
            links: links,
          )
        end

        private

        def contract_for(node)
          case node
          when NextGraph::NodeContract
            node
          when NextGraph::Projection::Node
            node.contract
          else
            raise ArgumentError,
                  "conformance nodes must be NodeContract or " \
                  "Projection::Node instances, got #{node.class}"
          end
        end

        def attributes_of(contract)
          normalize(contract.attributes || {})
        end

        def normalize(value)
          case value
          when GraphRecord
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = normalize(item)
            end
          when Hash
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = normalize(item)
            end
          when Array
            value.map { |item| normalize(item) }
          else
            value
          end
        end

        def explicit_links(raw)
          Array(raw).filter_map do |item|
            case item
            when ConformanceLink then item
            when Hash then ConformanceLink.from_hash(normalize(item))
            end
          end
        end

        def id_links(type, source, refs)
          Array(refs).filter_map do |ref|
            target = ref.to_s
            next if target.strip.empty?

            ConformanceLink.new(
              id: "link:#{source}:#{type}:#{target}",
              type: type,
              source: source,
              target: target,
            )
          end
        end

        def address_of(contract, id)
          address = contract.address.to_s
          address.strip.empty? ? id : address
        end

        def build_requirement(contract, attrs, id)
          statement = embedded_statement(contract, attrs, id)
          Requirement.new(
            id: id,
            address: address_of(contract, id),
            title: attrs["title"].to_s.empty? ? contract.title.to_s : attrs["title"].to_s,
            description: attrs["description"],
            statement: statement,
            statement_id: attrs["statement_id"],
            source_node: attrs["source_node"].to_s.empty? ? contract.address.to_s : attrs["source_node"].to_s,
          )
        end

        def embedded_statement(contract, attrs, id)
          raw = attrs["statement"]
          if raw.is_a?(NormativeStatement)
            return raw
          elsif raw.is_a?(Hash)
            hash = raw.dup
            hash["id"] = "#{id}:statement" if hash["id"].to_s.strip.empty?
            if hash["source_node"].to_s.strip.empty? &&
                hash["source_edge"].to_s.strip.empty? &&
                !contract.address.to_s.strip.empty?
              hash["source_node"] = contract.address.to_s
            end
            if hash["modality"].to_s.strip.empty?
              hash["modality"] = NormativeStatement.modality_for(
                attrs["modality"] || attrs["obligation"] || attrs["modal"]
              )
            else
              hash["modality"] = NormativeStatement.modality_for(hash["modality"])
            end
            return NormativeStatement.from_hash(hash)
          end
          return nil unless flat_statement?(attrs)

          statement_from_attrs(contract, attrs, id)
        end

        def flat_statement?(attrs)
          %w[modality obligation modal actor action object condition].any? do |key|
            !attrs[key].to_s.strip.empty?
          end
        end

        def statement_from_attrs(contract, attrs, id, fallback_id: nil)
          statement_id = attrs["statement_id"].to_s.strip.empty? ? nil : attrs["statement_id"].to_s
          statement_id = fallback_id if statement_id.nil? && fallback_id
          statement_id ||= "#{id}:statement"
          source_node = attrs["source_node"].to_s
          if source_node.strip.empty? && attrs["source_edge"].to_s.strip.empty?
            source_node = contract.address.to_s
          end
          NormativeStatement.new(
            id: statement_id,
            modality: NormativeStatement.modality_for(
              attrs["modality"] || attrs["obligation"] || attrs["modal"]
            ),
            norm: attrs["norm"],
            actor: attrs["actor"],
            action: attrs["action"],
            object: attrs["object"],
            condition: attrs["condition"],
            text: attrs["text"].to_s.empty? ? contract.title.to_s : attrs["text"].to_s,
            concept: attrs["concept"],
            source_node: source_node,
            source_edge: attrs["source_edge"],
          )
        end

        def build_statement(contract, attrs, id)
          statement_from_attrs(contract, attrs, id, fallback_id: id)
        end

        def build_test(contract, attrs, id)
          verification_method = attrs["method"].to_s.strip.empty? ? attrs["verification_method"].to_s : attrs["method"].to_s
          verification_method = "test" if verification_method.strip.empty?
          ConformanceTest.new(
            id: id,
            address: address_of(contract, id),
            title: attrs["title"].to_s.empty? ? contract.title.to_s : attrs["title"].to_s,
            verification_method: verification_method,
            description: attrs["description"],
            source_node: attrs["source_node"].to_s.empty? ? contract.address.to_s : attrs["source_node"].to_s,
          )
        end

        def build_evidence(contract, attrs, id)
          ConformanceEvidence.new(
            id: id,
            address: address_of(contract, id),
            title: attrs["title"].to_s.empty? ? contract.title.to_s : attrs["title"].to_s,
            result: attrs["result"].to_s.empty? ? "unknown" : attrs["result"].to_s,
            artifact: attrs["artifact"],
            description: attrs["description"],
            source_node: attrs["source_node"].to_s.empty? ? contract.address.to_s : attrs["source_node"].to_s,
          )
        end

        def build_class(contract, attrs, id)
          ConformanceClass.new(
            id: id,
            address: address_of(contract, id),
            name: attrs["name"].to_s.empty? ? contract.title.to_s : attrs["name"].to_s,
            level: attrs["level"],
            description: attrs["description"],
          )
        end
      end

      # One checklist item: the requirement's conformance check projected
      # through its typed normative statement.
      class ChecklistItem < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :requirement_id, :string
        attribute :title, :string
        attribute :status, :string
        attribute :modality, :string
        attribute :keyword, :string
        attribute :wording, :string
        attribute :norm, :string
        attribute :source_node, :string
        attribute :source_edge, :string
        attribute :statement, NormativeStatement
        attribute :test_ids, :string, collection: true, default: -> { [] }
        attribute :evidence_ids, :string, collection: true, default: -> { [] }

        key_value do
          map "requirement_id", to: :requirement_id
          map "title", to: :title
          map "status", to: :status
          map "modality", to: :modality
          map "keyword", to: :keyword
          map "wording", to: :wording
          map "norm", to: :norm
          map "source_node", to: :source_node
          map "source_edge", to: :source_edge
          map "statement", to: :statement
          map "test_ids", to: :test_ids
          map "evidence_ids", to: :evidence_ids
        end
      end

      # One conformance-class section of the checklist.
      class ChecklistSection < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :class_id, :string
        attribute :name, :string
        attribute :level, :string
        attribute :description, :string
        attribute :items, ChecklistItem, collection: true, default: -> { [] }

        key_value do
          map "class_id", to: :class_id
          map "name", to: :name
          map "level", to: :level
          map "description", to: :description
          map "items", to: :items
        end
      end

      # One flat navigator entry; parent_id reconstructs the tree.
      class NavigatorEntry < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :id, :string
        attribute :parent_id, :string
        attribute :kind, :string
        attribute :label, :string
        attribute :status, :string
        attribute :depth, :integer
        attribute :order, :integer
        attribute :statement_id, :string
        attribute :requirement_id, :string

        key_value do
          map "id", to: :id
          map "parent_id", to: :parent_id
          map "kind", to: :kind
          map "label", to: :label
          map "status", to: :status
          map "depth", to: :depth
          map "order", to: :order
          map "statement_id", to: :statement_id
          map "requirement_id", to: :requirement_id
        end
      end

      # The projected conformance checklist + navigator.
      class Checklist < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :schema_version, :string, default: "1"
        attribute :name, :string
        attribute :sections, ChecklistSection, collection: true,
                                               default: -> { [] }
        attribute :items, ChecklistItem, collection: true, default: -> { [] }
        attribute :navigator, NavigatorEntry, collection: true,
                                              default: -> { [] }

        key_value do
          map "schema_version", to: :schema_version
          map "name", to: :name
          map "sections", to: :sections
          map "items", to: :items
          map "navigator", to: :navigator
        end
      end

      # The checklist projection result: the checklist, the compliance
      # mapping it was built from, and the typed diagnostics.
      class ChecklistResult
        attr_reader :checklist, :mapping, :diagnostics

        def initialize(checklist:, mapping:, diagnostics:)
          @checklist = checklist
          @mapping = mapping
          @diagnostics = Array(diagnostics)
        end

        def valid?
          @diagnostics.none?(&:error?)
        end

        def to_report
          {
            "schema_version" => SCHEMA_VERSION,
            "checklist" => @checklist.to_hash,
            "mapping" => @mapping.to_report,
            "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          }
        end
      end

      # Projects the conformance model into a checklist and navigator, driven
      # by each requirement's typed normative statement.
      class ChecklistProjection
        def self.call(model:, name: "conformance-checklist")
          new(model: model, name: name).call
        end

        def initialize(model:, name: "conformance-checklist")
          @model = model
          @name = name
          @statements = model.statements_index
          @requirements_by_ref = index_by_ref(Array(model.requirements))
          @tests_by_id = Array(model.tests).each_with_object({}) do |test, map|
            map[test.id.to_s] = test
          end
          @evidence_by_id = Array(model.evidence).each_with_object({}) do |item, map|
            map[item.id.to_s] = item
          end
        end

        def call
          mapping = ConformanceEvaluator.new(model: @model).evaluate
          checks = mapping.checks.each_with_object({}) do |check, map|
            map[check.requirement_id.to_s] = check
          end

          sections = Array(@model.classes).sort_by { |klass| klass.id.to_s }.map do |klass|
            requirements = class_requirements(klass)
            items = requirements.map do |requirement|
              item_for(requirement, checks[requirement.id.to_s])
            end
            ChecklistSection.new(
              class_id: klass.id.to_s,
              name: klass.label,
              level: klass.level,
              description: klass.description,
              items: items,
            )
          end

          classified = {}
          sections.each do |section|
            section.items.each do |item|
              classified[item.requirement_id.to_s] = true
            end
          end
          unclassified = Array(@model.requirements)
                         .reject { |requirement| classified.key?(requirement.id.to_s) }
                         .sort_by { |requirement| requirement.id.to_s }
                         .map { |requirement| item_for(requirement, checks[requirement.id.to_s]) }

          navigator = build_navigator(sections, unclassified, checks)
          checklist = Checklist.new(
            schema_version: SCHEMA_VERSION,
            name: @name,
            sections: sections,
            items: unclassified,
            navigator: navigator,
          )
          ChecklistResult.new(
            checklist: checklist, mapping: mapping,
            diagnostics: mapping.diagnostics
          )
        end

        private

        def index_by_ref(collection)
          collection.each_with_object({}) do |item, map|
            id = item.id.to_s
            map[id] = item unless id.strip.empty?
            address = item.address.to_s
            map[address] ||= item unless address.strip.empty?
          end
        end

        def class_requirements(klass)
          refs = Array(@model.links).filter_map do |link|
            next unless link.type.to_s == "class-requirement"
            next unless refs_object?(link.source, klass)

            requirement = @requirements_by_ref[link.target.to_s]
            requirement&.id&.to_s
          end
          refs.uniq.sort.filter_map do |id|
            @requirements_by_ref[id]
          end
        end

        def refs_object?(ref, object)
          text = ref.to_s
          text == object.id.to_s ||
            (!object.address.to_s.empty? && text == object.address.to_s)
        end

        def item_for(requirement, check)
          statement = check&.statement ||
            requirement.resolved_statement(@statements)
          ChecklistItem.new(
            requirement_id: requirement.id.to_s,
            title: requirement.title.to_s.empty? ? (statement&.id || requirement.id).to_s : requirement.title.to_s,
            status: check&.status || "unverified",
            modality: statement&.modality,
            keyword: statement&.keyword,
            wording: statement&.wording,
            norm: statement&.norm,
            source_node: statement&.source_node,
            source_edge: statement&.source_edge,
            statement: statement,
            test_ids: Array(check&.test_ids),
            evidence_ids: Array(check&.evidence_ids),
          )
        end

        def build_navigator(sections, unclassified, checks)
          entries = []
          order = 0
          add = lambda do |attributes|
            entries << NavigatorEntry.new(**attributes, order: order)
            order += 1
          end

          sections.each do |section|
            add.call(
              id: section.class_id, parent_id: nil,
              kind: "conformance-class", label: section.name,
              status: aggregate_status(section.items.map(&:status)),
              depth: 0, statement_id: nil, requirement_id: nil,
            )
            section.items.each do |item|
              add_requirement_entry(add, item, checks, depth: 1,
                                                       parent_id: section.class_id)
            end
          end

          unclassified.each do |item|
            add_requirement_entry(add, item, checks, depth: 0, parent_id: nil)
          end
          entries
        end

        def add_requirement_entry(add, item, checks, depth:, parent_id:)
          add.call(
            id: item.requirement_id, parent_id: parent_id,
            kind: "requirement", label: item.title, status: item.status,
            depth: depth, statement_id: item.statement&.id,
            requirement_id: item.requirement_id,
          )
          check = checks[item.requirement_id.to_s]
          Array(check&.tests).each do |test_check|
            test = @tests_by_id[test_check.test_id.to_s]
            title = test && !test.title.to_s.empty? ? test.title.to_s : test_check.test_id.to_s
            add.call(
              id: test_check.test_id.to_s, parent_id: item.requirement_id,
              kind: "test", label: title, status: test_check.status,
              depth: depth + 1, statement_id: nil,
              requirement_id: item.requirement_id,
            )
            test_check.evidence_ids.each do |evidence_id|
              evidence = @evidence_by_id[evidence_id.to_s]
              evidence_title = evidence && !evidence.title.to_s.empty? ? evidence.title.to_s : evidence_id.to_s
              add.call(
                id: evidence_id.to_s, parent_id: test_check.test_id.to_s,
                kind: "evidence", label: evidence_title,
                status: evidence ? evidence_status(evidence.result) : "unverified",
                depth: depth + 2, statement_id: nil,
                requirement_id: item.requirement_id,
              )
            end
          end
        end

        def aggregate_status(statuses)
          return "unverified" if statuses.empty?
          return "not-applicable" if statuses.all? { |status| status == "not-applicable" }

          active = statuses.reject { |status| status == "not-applicable" }
          return "nonconformant" if active.include?("nonconformant")
          return "conformant" if active.all? { |status| status == "conformant" }

          "partial"
        end

        def evidence_status(result)
          case result.to_s
          when "pass" then "passed"
          when "fail" then "failed"
          when "partial" then "partial"
          when "not-applicable" then "not-applicable"
          else "unverified"
          end
        end
      end
    end
  end
end
