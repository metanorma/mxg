# frozen_string_literal: true

require "lutaml/model"
require "bigdecimal"

module NextGraph
  module Projection
    # Formula evaluation (#41): typed, Lutaml-model declarations for a
    # formula node — its presentation and semantic expression tree, the
    # numeric semantics (exact rationals or IEEE 754), and the evaluation
    # contract (operators/constants, UnitsML quantities, versioned domain
    # vocabulary symbols bound to Glossarist concepts, instance bindings).
    #
    # The `Evaluate` operation resolves a formula against a parameter/variable
    # environment and evaluates its semantic tree with Plurimath (numeric
    # semantics and strict exact rational arithmetic) and UnitsML (unit
    # construction, dimension checks and conversion). Its result is a typed
    # `Result` carrying a canonical `FormulaValue`, typed `GraphDiagnostic`
    # findings and a deterministic report. Evaluation is pure: the same
    # formula, environment and contract always produce the same value and
    # report.
    module Formula
      CHANNEL = "formula"
      SCHEMA_VERSION = "1"

      OPERATORS = %w[+ - * / ^].freeze
      FUNCTIONS = %w[sqrt sin cos exp ln abs].freeze
      NOTATIONS = %w[asciimath latex mathml unicode].freeze
      NOTATION_TYPES = {
        "asciimath" => :asciimath,
        "latex" => :latex,
        "mathml" => :mathml,
        "unicode" => :unicode,
      }.freeze
      TYPES = %w[number quantity boolean].freeze
      DECIMAL = /\A[+-]?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)\z/.freeze
      INTEGER = /\A[+-]?[0-9]+\z/.freeze
      IDENTIFIER = /\A[A-Za-z_][A-Za-z0-9_]*\z/.freeze
      ASSIGNMENT = /\A\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.+?)\s*\z/m.freeze
      MAX_DEPTH = 64
      MAX_MESSAGE = 2000
      ROUNDING_MODES = {
        "half-even" => BigDecimal::ROUND_HALF_EVEN,
        "half-up" => BigDecimal::ROUND_HALF_UP,
        "half-down" => BigDecimal::ROUND_HALF_DOWN,
        "toward-zero" => BigDecimal::ROUND_DOWN,
      }.freeze

      WARN_SYMBOL_CONCEPT_MISSING = "mxg:formula/symbol-concept-missing"

      # The formula declaration fields carried directly by a formula node
      # payload (or nested under `formula:`).
      PAYLOAD_FIELDS = %w[
        id address source_node target presentation semantic type dimension
        unit numeric_semantics symbols contract
      ].freeze

      class << self
        # Extracts a typed FormulaNode from a node/entry payload: an explicit
        # `formula:` attribute (FormulaNode or hash) or the formula fields
        # carried directly by a formula node. Returns nil when the payload is
        # not a formula. Shared by the evaluate-formulas derive transform and
        # the revision pin resolver.
        def extract_node(attributes, id: nil, address: nil, kind: nil)
          attrs = normalize_payload(attributes)
          candidate = attrs["formula"]
          if candidate.is_a?(FormulaNode)
            return candidate
          elsif candidate.is_a?(Hash)
            formula = coerce_node(candidate)
            return formula if formula
          end
          return nil unless payload?(attrs, kind)

          data = attrs.each_with_object({}) do |(key, value), map|
            map[key.to_s] = value if PAYLOAD_FIELDS.include?(key.to_s)
          end
          data["id"] = id.to_s if data["id"].to_s.empty? && !id.to_s.empty?
          if data["address"].to_s.empty? && !address.to_s.empty?
            data["address"] = address.to_s
          end
          coerce_node(data)
        end

        def payload?(attributes, kind = nil)
          attrs = normalize_payload(attributes)
          return true if kind.to_s.match?(/formula/i)
          return true if attrs.key?("presentation") || attrs.key?("semantic")

          attrs.key?("contract") &&
            (attrs.key?("symbols") || attrs.key?("source_node"))
        end

        def coerce_node(value)
          return value if value.is_a?(FormulaNode)
          return nil unless value.is_a?(Hash)

          FormulaNode.from_hash(value)
        rescue Lutaml::Model::Error, ArgumentError
          nil
        end

        def normalize_payload(attributes)
          case attributes
          when nil then {}
          when Hash
            attributes.each_with_object({}) do |(key, value), map|
              map[key.to_s] = value
            end
          else
            converted = GraphCanonical.value(attributes)
            converted.is_a?(Hash) ? converted : {}
          end
        end
      end

      # Typed formula evaluation errors. Each maps to one namespaced
      # GraphDiagnostic on the formula channel.
      class EvaluationError < StandardError
        DEFAULT_CODE = "mxg:formula/evaluation-error"

        attr_reader :code, :params, :remediation

        def initialize(message = nil, code: nil, params: nil, remediation: nil)
          @code = code || self.class::DEFAULT_CODE
          @params = params
          @remediation = remediation
          super(message || default_message)
        end

        def default_message
          self.class.name.to_s.split("::").last
        end

        def diagnostic
          GraphDiagnostic.error(
            message, code: code, params: params, remediation: remediation,
            channel: Formula::CHANNEL,
          )
        end
      end

      class InvalidSemanticsError < EvaluationError
        DEFAULT_CODE = "mxg:formula/invalid-numeric-semantics"
      end

      class InvalidContractError < EvaluationError
        DEFAULT_CODE = "mxg:formula/invalid-contract"
      end

      class InvalidSymbolError < EvaluationError
        DEFAULT_CODE = "mxg:formula/invalid-symbol"
      end

      class DuplicateSymbolError < EvaluationError
        DEFAULT_CODE = "mxg:formula/duplicate-symbol"
      end

      class InvalidFormulaError < EvaluationError
        DEFAULT_CODE = "mxg:formula/invalid-formula"
      end

      class InvalidPresentationError < EvaluationError
        DEFAULT_CODE = "mxg:formula/invalid-presentation"
      end

      class InvalidExpressionError < EvaluationError
        DEFAULT_CODE = "mxg:formula/invalid-expression"
      end

      class MissingExpressionError < EvaluationError
        DEFAULT_CODE = "mxg:formula/missing-expression"
      end

      class ParseError < EvaluationError
        DEFAULT_CODE = "mxg:formula/parse-error"
      end

      class UnboundSymbolError < EvaluationError
        DEFAULT_CODE = "mxg:formula/unbound-symbol"
      end

      class InvalidBindingError < EvaluationError
        DEFAULT_CODE = "mxg:formula/invalid-binding"
      end

      class DuplicateBindingError < EvaluationError
        DEFAULT_CODE = "mxg:formula/duplicate-binding"
      end

      class BindingTypeMismatchError < EvaluationError
        DEFAULT_CODE = "mxg:formula/binding-type-mismatch"
      end

      class BindingDimensionMismatchError < EvaluationError
        DEFAULT_CODE = "mxg:formula/binding-dimension-mismatch"
      end

      class DivisionByZeroError < EvaluationError
        DEFAULT_CODE = "mxg:formula/division-by-zero"
      end

      class MathDomainError < EvaluationError
        DEFAULT_CODE = "mxg:formula/math-domain"
      end

      class NonFiniteResultError < EvaluationError
        DEFAULT_CODE = "mxg:formula/non-finite-result"
      end

      class UnsupportedExpressionError < EvaluationError
        DEFAULT_CODE = "mxg:formula/unsupported-expression"
      end

      class DimensionMismatchError < EvaluationError
        DEFAULT_CODE = "mxg:formula/dimension-mismatch"
      end

      class TypeMismatchError < EvaluationError
        DEFAULT_CODE = "mxg:formula/type-mismatch"
      end

      class TargetMismatchError < EvaluationError
        DEFAULT_CODE = "mxg:formula/target-mismatch"
      end

      class EvaluationDeferredError < EvaluationError
        DEFAULT_CODE = "mxg:formula/evaluation-deferred"
      end

      class UnitError < EvaluationError
        DEFAULT_CODE = "mxg:formula/unit-error"
      end

      class UnitOperationError < EvaluationError
        DEFAULT_CODE = "mxg:formula/unit-operation"
      end

      class EngineUnavailableError < EvaluationError
        DEFAULT_CODE = "mxg:formula/engine-unavailable"
      end

      class InternalEvaluationError < EvaluationError
        DEFAULT_CODE = "mxg:formula/internal-error"
      end

      # The declared numeric semantics of an evaluation: exact rational
      # arithmetic (Plurimath strict mode; optional guard_digits for
      # transcendental guard-digit decimals) or IEEE 754 binary64 (Plurimath
      # approximate mode). Optional precision/rounding describe the canonical
      # rounded decimal carried alongside the exact value.
      class NumericSemantics < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        REPRESENTATIONS = %w[exact-rational ieee-754].freeze

        attribute :representation, :string, default: "exact-rational"
        attribute :precision, :integer
        attribute :rounding, :string, default: "half-even"
        attribute :guard_digits, :integer

        key_value do
          map "representation", to: :representation
          map "precision", to: :precision
          map "rounding", to: :rounding
          map "guard_digits", to: :guard_digits
        end

        def exact_rational?
          representation.to_s == "exact-rational"
        end

        def ieee754?
          representation.to_s == "ieee-754"
        end

        def plurimath_mode
          ieee754? ? :approximate : :strict
        end

        def effective_guard_digits
          exact_rational? ? guard_digits : nil
        end

        def validation_errors
          errors = []
          unless REPRESENTATIONS.include?(representation.to_s)
            errors << "numeric semantics representation must be one of " \
              "#{REPRESENTATIONS.join(', ')}, got #{representation.inspect}"
          end
          unless ROUNDING_MODES.key?(rounding.to_s)
            errors << "numeric semantics rounding must be one of " \
              "#{ROUNDING_MODES.keys.join(', ')}, got #{rounding.inspect}"
          end
          if ieee754? && !guard_digits.nil?
            errors << "ieee-754 numeric semantics does not accept guard_digits"
          end
          unless guard_digits.nil?
            unless guard_digits.is_a?(Integer) && guard_digits.positive?
              errors << "numeric semantics guard_digits must be a positive integer, " \
                "got #{guard_digits.inspect}"
            end
          end
          unless precision.nil?
            unless precision.is_a?(Integer) && precision.positive?
              errors << "numeric semantics precision must be a positive integer, " \
                "got #{precision.inspect}"
            end
          end
          errors
        end
      end

      # The presentation of a formula node: its source notation and text.
      class Presentation < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :notation, :string, default: "asciimath"
        attribute :text, :string

        key_value do
          map "notation", to: :notation
          map "text", to: :text
        end

        def validation_errors
          errors = []
          unless NOTATIONS.include?(notation.to_s)
            errors << "formula presentation notation must be one of " \
              "#{NOTATIONS.join(', ')}, got #{notation.inspect}"
          end
          if text.to_s.strip.empty?
            errors << "formula presentation text is required"
          end
          errors
        end
      end

      # The semantic expression tree of a formula node: a closed arithmetic
      # tree (number / variable / binary / unary / call) mirroring the
      # Plurimath evaluation grammar and serializable through lutaml-model.
      class Expression < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        KINDS = %w[number variable binary unary call].freeze

        attribute :kind, :string
        attribute :value, :string
        attribute :name, :string
        attribute :operator, :string
        attribute :left, Expression
        attribute :right, Expression
        attribute :operand, Expression
        attribute :argument, Expression

        key_value do
          map "kind", to: :kind
          map "value", to: :value
          map "name", to: :name
          map "operator", to: :operator
          map "left", to: :left
          map "right", to: :right
          map "operand", to: :operand
          map "argument", to: :argument
        end

        def self.number(text)
          new(kind: "number", value: text.to_s)
        end

        def self.variable(variable_name)
          new(kind: "variable", name: variable_name.to_s)
        end

        def self.binary(operator, left, right)
          new(kind: "binary", operator: operator.to_s, left: left, right: right)
        end

        def self.unary(operator, operand)
          new(kind: "unary", operator: operator.to_s, operand: operand)
        end

        def self.function(function_name, argument)
          new(kind: "call", name: function_name.to_s, argument: argument)
        end

        def validation_errors(depth = 0)
          errors = []
          if depth > MAX_DEPTH
            errors << "expression nesting exceeds #{MAX_DEPTH} levels"
            return errors
          end

          case kind.to_s
          when "number"
            unless value.to_s.match?(DECIMAL)
              errors << "number literal #{value.inspect} is not a decimal literal"
            end
          when "variable"
            unless name.to_s.match?(IDENTIFIER)
              errors << "variable name #{name.inspect} is not a valid identifier"
            end
          when "binary"
            unless OPERATORS.include?(operator.to_s)
              errors << "operator #{operator.inspect} must be one of " \
                "#{OPERATORS.join(' ')}"
            end
            errors.concat(child_errors("left", left, depth))
            errors.concat(child_errors("right", right, depth))
          when "unary"
            unless %w[+ -].include?(operator.to_s)
              errors << "unary operator #{operator.inspect} must be + or -"
            end
            errors.concat(child_errors("operand", operand, depth))
          when "call"
            unless FUNCTIONS.include?(name.to_s)
              errors << "function #{name.inspect} must be one of " \
                "#{FUNCTIONS.join(', ')}"
            end
            errors.concat(child_errors("argument", argument, depth))
          else
            errors << "expression kind #{kind.inspect} must be one of " \
              "#{KINDS.join(', ')}"
          end
          errors
        end

        def symbols
          names = []
          names << name.to_s if kind.to_s == "variable"
          [left, right, operand, argument].compact.each do |child|
            names.concat(child.symbols)
          end
          names.uniq.sort
        end

        def operators
          list = []
          list << operator.to_s if %w[binary unary].include?(kind.to_s)
          [left, right, operand, argument].compact.each do |child|
            list.concat(child.operators)
          end
          list.uniq.sort
        end

        def functions
          list = []
          list << name.to_s if kind.to_s == "call"
          [left, right, operand, argument].compact.each do |child|
            list.concat(child.functions)
          end
          list.uniq.sort
        end

        private

        def child_errors(label, child, depth)
          if child.nil?
            ["#{kind} expression requires a #{label}"]
          elsif !child.is_a?(Expression)
            ["#{kind} #{label} must be an Expression"]
          else
            child.validation_errors(depth + 1)
          end
        end
      end

      # A symbol declaration in an evaluation contract: the symbol's tier
      # kind, its Glossarist concept binding, its type, UnitsML dimension and
      # unit, and an optional constant value.
      class SymbolDeclaration < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        KINDS = %w[constant variable quantity domain instance].freeze
        TYPES = %w[number quantity].freeze

        attribute :symbol, :string
        attribute :kind, :string, default: "variable"
        attribute :concept, :string
        attribute :type, :string
        attribute :dimension, :string
        attribute :unit, :string
        attribute :value, :string
        attribute :description, :string

        key_value do
          map "symbol", to: :symbol
          map "kind", to: :kind
          map "concept", to: :concept
          map "type", to: :type
          map "dimension", to: :dimension
          map "unit", to: :unit
          map "value", to: :value
          map "description", to: :description
        end

        # the type the declaration itself asserts (nil when it declares only
        # vocabulary metadata and leaves typing to the binding)
        def declared_type
          unless type.to_s.strip.empty?
            return type.to_s
          end
          if !unit.to_s.strip.empty? ||
              (!dimension.to_s.strip.empty? && dimension.to_s != "1")
            return "quantity"
          end

          nil
        end

        def resolved_type
          declared_type || "number"
        end

        def quantity?
          resolved_type == "quantity"
        end

        def validation_errors
          errors = []
          if symbol.to_s.strip.empty?
            errors << "symbol is required"
          end
          unless KINDS.include?(kind.to_s)
            errors << "symbol kind must be one of #{KINDS.join(', ')}, " \
              "got #{kind.inspect}"
          end
          if !type.to_s.strip.empty? && !TYPES.include?(type.to_s)
            errors << "symbol type must be one of #{TYPES.join(', ')}, " \
              "got #{type.inspect}"
          end
          if type.to_s == "number" &&
              !dimension.to_s.strip.empty? && dimension.to_s != "1"
            errors << "number symbol #{symbol.inspect} cannot declare " \
              "dimension #{dimension.inspect}"
          end
          if kind.to_s == "constant" && value.to_s.strip.empty?
            errors << "constant symbol #{symbol.inspect} requires a value"
          end
          if !value.to_s.strip.empty? && !value.to_s.match?(DECIMAL)
            errors << "symbol #{symbol.inspect} value #{value.inspect} is not " \
              "a decimal literal"
          end
          errors
        end
      end

      # One vocabulary tier of the evaluation contract: core operators and
      # constants, UnitsML quantities, a versioned domain vocabulary node
      # family, or instance bindings.
      class VocabularyTier < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        TIERS = %w[core quantity domain instance].freeze

        attribute :tier, :string
        attribute :vocabulary, :string
        attribute :version, :string
        attribute :source, :string
        attribute :operators, :string, collection: true, default: -> { [] }
        attribute :functions, :string, collection: true, default: -> { [] }
        attribute :symbols, SymbolDeclaration, collection: true,
                                                default: -> { [] }

        key_value do
          map "tier", to: :tier
          map "vocabulary", to: :vocabulary
          map "version", to: :version
          map "source", to: :source
          map "operators", to: :operators
          map "functions", to: :functions
          map "symbols", to: :symbols
        end

        def validation_errors
          errors = []
          unless TIERS.include?(tier.to_s)
            errors << "vocabulary tier must be one of #{TIERS.join(', ')}, " \
              "got #{tier.inspect}"
          end
          if tier.to_s == "domain"
            if vocabulary.to_s.strip.empty?
              errors << "domain vocabulary tier requires a vocabulary name"
            end
            if version.to_s.strip.empty?
              errors << "domain vocabulary tier #{vocabulary.inspect} " \
                "requires a version"
            end
          end
          Array(operators).each do |operator|
            unless OPERATORS.include?(operator.to_s)
              errors << "core vocabulary operator #{operator.inspect} is not " \
                "a supported formula operator"
            end
          end
          Array(functions).each do |function|
            unless FUNCTIONS.include?(function.to_s)
              errors << "core vocabulary function #{function.inspect} is not " \
                "a supported formula function"
            end
          end
          Array(symbols).each do |declaration|
            declaration.validation_errors.each do |message|
              errors << "symbol #{declaration.symbol.inspect}: #{message}"
            end
          end
          errors
        end
      end

      # The evaluation contract: the numeric semantics and the vocabulary
      # tiers the formula evaluates against.
      class EvaluationContract < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :schema_version, :string, default: "1"
        attribute :numeric_semantics, NumericSemantics
        attribute :tiers, VocabularyTier, collection: true,
                                           default: -> { [] }

        key_value do
          map "schema_version", to: :schema_version
          map "numeric_semantics", to: :numeric_semantics
          map "tiers", to: :tiers
        end

        def self.default
          new(
            schema_version: SCHEMA_VERSION,
            numeric_semantics: NumericSemantics.new,
            tiers: [
              VocabularyTier.new(
                tier: "core",
                vocabulary: "plurimath",
                version: "plurimath.numeric-ast/1",
                operators: OPERATORS,
                functions: FUNCTIONS,
              ),
            ],
          )
        end

        def declarations
          Array(tiers).flat_map do |tier|
            Array(tier.symbols).map { |symbol| [symbol, tier] }
          end
        end

        def allowed_operators
          core = Array(tiers).select { |tier| tier.tier.to_s == "core" }
          operators = core.flat_map { |tier| Array(tier.operators) }
          operators.empty? ? OPERATORS : operators.map(&:to_s)
        end

        def allowed_functions
          core = Array(tiers).select { |tier| tier.tier.to_s == "core" }
          functions = core.flat_map { |tier| Array(tier.functions) }
          functions.empty? ? FUNCTIONS : functions.map(&:to_s)
        end

        def validation_errors
          Array(tiers).flat_map do |tier|
            tier.validation_errors.map do |message|
              "tier #{tier.tier.inspect}: #{message}"
            end
          end
        end
      end

      # One instance binding of the evaluation environment: a symbol bound to
      # a decimal magnitude, an optional unit expression, type/dimension
      # constraints and an optional concept override.
      class Binding < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        TYPES = %w[number quantity].freeze

        attribute :symbol, :string
        attribute :value, :string
        attribute :unit, :string
        attribute :type, :string
        attribute :dimension, :string
        attribute :concept, :string

        key_value do
          map "symbol", to: :symbol
          map "value", to: :value
          map "unit", to: :unit
          map "type", to: :type
          map "dimension", to: :dimension
          map "concept", to: :concept
        end

        def validation_errors
          errors = []
          if symbol.to_s.strip.empty?
            errors << "binding symbol is required"
          end
          if value.to_s.strip.empty?
            errors << "binding for #{symbol.inspect} requires a value"
          elsif !value.to_s.match?(DECIMAL)
            errors << "binding value #{value.inspect} for #{symbol.inspect} " \
              "is not a decimal number"
          end
          if !type.to_s.strip.empty? && !TYPES.include?(type.to_s)
            errors << "binding type for #{symbol.inspect} must be one of " \
              "#{TYPES.join(', ')}, got #{type.inspect}"
          end
          errors
        end
      end

      # The evaluation environment: the instance bindings supplied at usage.
      class Environment < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :bindings, Binding, collection: true, default: -> { [] }

        key_value do
          map "bindings", to: :bindings
        end

        def self.from_value(value)
          case value
          when nil then new
          when Environment then value
          when Array
            new(bindings: value.map do |binding|
              unless binding.is_a?(Binding)
                raise ArgumentError,
                      "environment bindings must be Formula::Binding instances"
              end
              binding
            end)
          when Hash
            bindings = value.map do |key, raw|
              build_binding(key.to_s, raw)
            end
            new(bindings: bindings)
          else
            raise ArgumentError,
                  "environment must be a Formula::Environment, a Hash or an array " \
                  "of Formula::Binding, got #{value.class}"
          end
        end

        def self.build_binding(symbol, raw)
          case raw
          when Binding
            return raw unless raw.symbol.to_s.empty?

            Binding.new(**raw.to_hash.transform_keys(&:to_sym).merge(symbol: symbol))
          when Hash
            hash = raw.each_with_object({}) do |(key, item), map|
              map[key.to_s] = item
            end
            hash["symbol"] = symbol if hash["symbol"].to_s.empty?
            Binding.from_hash(hash)
          else
            Binding.new(symbol: symbol, value: raw.to_s)
          end
        end

        def validation_errors
          Array(bindings).flat_map do |binding|
            binding.validation_errors.map do |message|
              "binding #{binding.symbol.inspect}: #{message}"
            end
          end
        end
      end

      # A formula node: presentation + semantic expression tree, expected
      # result type/dimension/unit, numeric semantics, symbol declarations and
      # the evaluation contract. The formulas are declarations (lutaml-model).
      class FormulaNode < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :id, :string
        attribute :address, :string
        attribute :source_node, :string
        attribute :target, :string
        attribute :presentation, Presentation
        attribute :semantic, Expression
        attribute :type, :string
        attribute :dimension, :string
        attribute :unit, :string
        attribute :numeric_semantics, NumericSemantics
        attribute :symbols, SymbolDeclaration, collection: true,
                                                default: -> { [] }
        attribute :contract, EvaluationContract

        key_value do
          map "id", to: :id
          map "address", to: :address
          map "source_node", to: :source_node
          map "target", to: :target
          map "presentation", to: :presentation
          map "semantic", to: :semantic
          map "type", to: :type
          map "dimension", to: :dimension
          map "unit", to: :unit
          map "numeric_semantics", to: :numeric_semantics
          map "symbols", to: :symbols
          map "contract", to: :contract
        end

        def validation_errors
          errors = []
          if !type.to_s.strip.empty? && !TYPES.include?(type.to_s)
            errors << "formula type must be one of #{TYPES.join(', ')}, " \
              "got #{type.inspect}"
          end
          if presentation
            errors.concat(presentation.validation_errors)
          end
          if semantic
            errors.concat(semantic.validation_errors)
          end
          if numeric_semantics
            errors.concat(numeric_semantics.validation_errors)
          end
          Array(symbols).each do |declaration|
            declaration.validation_errors.each do |message|
              errors << "symbol #{declaration.symbol.inspect}: #{message}"
            end
          end
          errors.concat(contract.validation_errors) if contract
          if presentation.nil? && semantic.nil?
            errors << "formula requires a presentation or a semantic expression"
          end
          errors
        end
      end

      # The canonical evaluated value: type (number/quantity/boolean), numeric
      # kind, exact representation, optional float bits, unit and dimension,
      # exactness and the declared rounded decimal.
      class FormulaValue < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        TYPES = %w[number quantity boolean].freeze
        KINDS = %w[integer rational float decimal boolean].freeze

        attribute :type, :string
        attribute :kind, :string
        attribute :value, :string
        attribute :numerator, :string
        attribute :denominator, :string
        attribute :bits, :string
        attribute :unit, :string
        attribute :dimension, :string
        attribute :exact, :boolean, default: false
        attribute :precision, :integer
        attribute :rounding, :string
        attribute :rounded, :string

        key_value do
          map "type", to: :type
          map "kind", to: :kind
          map "value", to: :value
          map "numerator", to: :numerator
          map "denominator", to: :denominator
          map "bits", to: :bits
          map "unit", to: :unit
          map "dimension", to: :dimension
          map "exact", to: :exact
          map "precision", to: :precision
          map "rounding", to: :rounding
          map "rounded", to: :rounded
        end

        def boolean?
          type.to_s == "boolean"
        end

        def quantity?
          type.to_s == "quantity"
        end

        def number?
          type.to_s == "number"
        end
      end

      # The result of evaluating one formula node.
      class Result
        STATUSES = %i[evaluated deferred error].freeze

        attr_reader :formula, :value, :semantic, :diagnostics, :status,
                    :numeric_semantics, :target, :contract

        def initialize(formula:, value:, semantic:, diagnostics:, status:,
                       numeric_semantics:, target: nil, contract: nil)
          unless STATUSES.include?(status)
            raise ArgumentError, "unknown formula evaluation status #{status.inspect}"
          end

          @formula = formula
          @value = value
          @semantic = semantic
          @diagnostics = Array(diagnostics)
          @status = status
          @numeric_semantics = numeric_semantics
          @target = target
          @contract = contract
        end

        def valid?
          @diagnostics.none?(&:error?)
        end

        def evaluated?
          status == :evaluated && !value.nil?
        end

        def deferred?
          status == :deferred
        end

        def error?
          status == :error
        end

        def diagnostics_with_code(code)
          @diagnostics.select { |diagnostic| diagnostic.code == code }
        end

        def to_report
          {
            "schema_version" => SCHEMA_VERSION,
            "status" => status.to_s,
            "formula" => formula_summary,
            "target" => target,
            "presentation" => formula&.presentation&.to_hash,
            "semantic" => semantic&.to_hash,
            "numeric_semantics" => numeric_semantics&.to_hash,
            "value" => value&.to_hash,
            "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          }.compact
        end

        private

        def formula_summary
          {
            "id" => formula&.id,
            "address" => formula&.address,
            "source_node" => formula&.source_node,
            "type" => formula&.type,
            "dimension" => formula&.dimension,
            "unit" => formula&.unit,
            "symbols" => Array(formula&.symbols).map(&:to_hash),
          }.compact
        end
      end

      # Compiles a typed semantic Expression tree into a Plurimath formula
      # through the closed Plurimath evaluation AST grammar.
      module ExpressionCompiler
        module_function

        def ast_hash(node, depth = 0)
          if depth > MAX_DEPTH
            raise InvalidExpressionError,
                  "expression nesting exceeds #{MAX_DEPTH} levels"
          end
          unless node.is_a?(Expression)
            raise InvalidExpressionError,
                  "expression must be a Formula::Expression, got #{node.class}"
          end

          case node.kind.to_s
          when "number"
            { "type" => "number", "text" => node.value.to_s }
          when "variable"
            { "type" => "variable", "name" => node.name.to_s }
          when "binary"
            {
              "type" => "binary",
              "operator" => node.operator.to_s,
              "left" => ast_hash(node.left, depth + 1),
              "right" => ast_hash(node.right, depth + 1),
            }
          when "unary"
            {
              "type" => "unary",
              "operator" => node.operator.to_s,
              "operand" => ast_hash(node.operand, depth + 1),
            }
          when "call"
            {
              "type" => "call",
              "name" => node.name.to_s,
              "argument" => ast_hash(node.argument, depth + 1),
            }
          else
            raise InvalidExpressionError,
                  "unknown expression kind #{node.kind.inspect}"
          end
        end

        def build(node)
          built = ::Plurimath::EvaluationRequest.build(ast_hash(node), 0)
          if built.is_a?(::Plurimath::Math::Formula)
            built
          else
            ::Plurimath::Math::Formula.new([built])
          end
        end
      end

      # Builds the canonical FormulaValue from a Plurimath/UnitsML result.
      class ValueBuilder
        def initialize(semantics)
          @semantics = semantics
        end

        def numeric(value, exact:)
          if value == true || value == false
            return FormulaValue.new(
              type: "boolean", kind: "boolean", value: value.to_s,
              exact: true,
            )
          end

          attrs = numeric_attributes(value, exact: exact)
          attrs[:type] = "number"
          FormulaValue.new(**attrs)
        end

        def quantity(value, unit, dimension, exact:)
          attrs = numeric_attributes(value, exact: exact)
          attrs[:type] = "quantity"
          attrs[:unit] = unit unless unit.to_s.empty?
          attrs[:dimension] = dimension
          FormulaValue.new(**attrs)
        end

        private

        def numeric_attributes(value, exact:)
          attrs = { exact: exact }
          case value
          when Integer
            attrs[:kind] = "integer"
            attrs[:value] = value.to_s
          when Rational
            if value.denominator == 1
              attrs[:kind] = "integer"
              attrs[:value] = value.numerator.to_s
            else
              attrs[:kind] = "rational"
              attrs[:value] = "#{value.numerator}/#{value.denominator}"
              attrs[:numerator] = value.numerator.to_s
              attrs[:denominator] = value.denominator.to_s
            end
          when Float
            attrs[:kind] = "float"
            attrs[:value] = value.to_s
            attrs[:bits] = [value].pack("G").unpack1("H*")
          when BigDecimal
            attrs[:kind] = "decimal"
            attrs[:value] = value.to_s("F")
          else
            raise InternalEvaluationError,
                  "unsupported evaluated value #{value.class}: #{value.inspect}"
          end
          if @semantics && @semantics.precision
            attrs[:precision] = @semantics.precision
            attrs[:rounding] = @semantics.rounding
            attrs[:rounded] = rounded_decimal(
              value, @semantics.precision, @semantics.rounding
            )
          end
          attrs
        end

        def rounded_decimal(value, precision, rounding)
          mode = ROUNDING_MODES.fetch(rounding.to_s)
          BigDecimal.save_limit do
            BigDecimal.limit(precision + 20)
            decimal = decimal_of(value)
            return "0" if decimal.zero?

            places = precision - decimal.exponent
            rounded = decimal.round(places, mode)
            rounded = BigDecimal(rounded) if rounded.is_a?(Integer)
            rounded.to_s("F").sub(/\.0\z/, "")
          end
        end

        def decimal_of(value)
          case value
          when BigDecimal then value
          when Integer then BigDecimal(value)
          when Rational
            BigDecimal(value.numerator) / BigDecimal(value.denominator)
          when Float then BigDecimal(value.to_s)
          else
            raise InternalEvaluationError,
                  "cannot round #{value.class} value"
          end
        end
      end

      # The Evaluate operation: evaluates one formula node against an
      # environment of instance bindings and an evaluation contract. Pure and
      # deterministic; usable from a projection derive stage or the CLI.
      class Evaluate
        Source = Struct.new(:semantic, :text, :notation, :target,
                            keyword_init: true)
        Entry = Struct.new(:symbol, :declaration, :tier, :binding, :type,
                           :unit, :dimension, keyword_init: true)

        def self.call(formula:, environment: nil, contract: nil)
          new(formula: formula, environment: environment,
              contract: contract).call
        end

        def initialize(formula:, environment: nil, contract: nil)
          @formula = coerce_formula(formula)
          @environment = Environment.from_value(environment)
          @contract = contract
        end

        def call
          diagnostics = []
          semantic = nil
          target = nil
          value = nil
          status = :error
          contract = nil
          semantics = nil
          source = nil

          contract = effective_contract
          semantics = effective_semantics(contract)
          validate_formula(diagnostics)
          validate_semantics(semantics, diagnostics)
          validate_contract(contract, diagnostics)
          validate_environment(diagnostics)
          if errors?(diagnostics)
            return build_result(value, :error, diagnostics, semantic, semantics,
                                contract, target)
          end

          declarations = declarations_index(contract)
          source = resolve_source(diagnostics)
          semantic = source&.semantic
          target = source&.target
          validate_expression_against_contract(semantic, contract, diagnostics)
          entries = resolve_entries(source, declarations, diagnostics)
          if errors?(diagnostics)
            return build_result(value, :error, diagnostics, semantic, semantics,
                                contract, target)
          end

          quantity_mode = quantity_evaluation?(entries)
          bindings = build_bindings(entries, quantity_mode, semantics, diagnostics)
          if errors?(diagnostics)
            return build_result(value, :error, diagnostics, semantic, semantics,
                                contract, target)
          end

          compiled = compile_source(source)
          value, status = evaluate_value(compiled, bindings, quantity_mode,
                                         semantics, diagnostics)
          build_result(value, status, diagnostics, semantic, semantics,
                       contract, target)
        rescue EvaluationError => error
          diagnostics ||= []
          diagnostics << error.diagnostic
          build_result(value, :error, diagnostics, semantic, semantics,
                       contract, target)
        rescue StandardError => error
          diagnostics ||= []
          diagnostics << map_external_error(error).diagnostic
          build_result(value, :error, diagnostics, semantic, semantics,
                       contract, target)
        end

        private

        def coerce_formula(formula)
          case formula
          when FormulaNode then formula
          when Hash then FormulaNode.from_hash(stringify_keys(formula))
          else
            raise ArgumentError,
                  "formula must be a Formula::FormulaNode or a Hash, " \
                  "got #{formula.class}"
          end
        end

        def stringify_keys(value)
          case value
          when Hash
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = stringify_keys(item)
            end
          when Array
            value.map { |item| stringify_keys(item) }
          else
            value
          end
        end

        def effective_contract
          contract = @contract
          if contract.is_a?(Hash)
            contract = EvaluationContract.from_hash(stringify_keys(contract))
          end
          contract || @formula&.contract || EvaluationContract.default
        end

        def effective_semantics(contract)
          @formula&.numeric_semantics ||
            contract&.numeric_semantics ||
            NumericSemantics.new
        end

        def formula_label
          candidates = [@formula&.id, @formula&.address, @formula&.source_node]
          label = candidates.map(&:to_s).find { |item| !item.empty? }
          label || "formula"
        end

        def errors?(diagnostics)
          diagnostics.any?(&:error?)
        end

        # --- structural validation -------------------------------------------

        def validate_formula(diagnostics)
          if !@formula.type.to_s.strip.empty? &&
              !TYPES.include?(@formula.type.to_s)
            diagnostics << InvalidFormulaError.new(
              "formula type #{@formula.type.inspect} must be one of " \
              "#{TYPES.join(', ')}",
              params: { "formula" => formula_label,
                        "type" => @formula.type.to_s },
            ).diagnostic
          end

          if @formula.presentation
            @formula.presentation.validation_errors.each do |message|
              diagnostics << InvalidPresentationError.new(
                "formula #{formula_label}: #{message}",
                params: { "formula" => formula_label },
              ).diagnostic
            end
          end

          if @formula.semantic
            @formula.semantic.validation_errors.each do |message|
              diagnostics << InvalidExpressionError.new(
                "formula #{formula_label}: #{message}",
                params: { "formula" => formula_label },
              ).diagnostic
            end
          end

          if @formula.presentation.nil? && @formula.semantic.nil?
            diagnostics << MissingExpressionError.new(
              "formula #{formula_label} has neither a presentation nor a " \
              "semantic expression",
              params: { "formula" => formula_label },
              remediation: "declare a presentation or a semantic expression tree",
            ).diagnostic
          end

          Array(@formula.symbols).each do |declaration|
            declaration.validation_errors.each do |message|
              diagnostics << InvalidSymbolError.new(
                "formula #{formula_label}: symbol " \
                "#{declaration.symbol.inspect}: #{message}",
                params: { "formula" => formula_label,
                          "symbol" => declaration.symbol.to_s },
              ).diagnostic
            end
          end
        end

        def validate_semantics(semantics, diagnostics)
          semantics.validation_errors.each do |message|
            diagnostics << InvalidSemanticsError.new(
              message, params: { "formula" => formula_label }
            ).diagnostic
          end
        end

        def validate_contract(contract, diagnostics)
          contract.validation_errors.each do |message|
            diagnostics << InvalidContractError.new(
              message, params: { "formula" => formula_label }
            ).diagnostic
          end

          seen = {}
          contract.declarations.each do |declaration, tier|
            record_declaration(declaration, tier, seen, diagnostics)
          end
          Array(@formula.symbols).each do |declaration|
            record_declaration(declaration, nil, seen, diagnostics)
          end

          Array(contract.tiers).each do |tier|
            next unless tier.tier.to_s == "domain"

            Array(tier.symbols).each do |declaration|
              next unless declaration.concept.to_s.strip.empty?

              diagnostics << GraphDiagnostic.warning(
                "domain symbol #{declaration.symbol.inspect} has no " \
                "Glossarist concept binding",
                code: WARN_SYMBOL_CONCEPT_MISSING,
                params: { "symbol" => declaration.symbol.to_s,
                          "vocabulary" => tier.vocabulary.to_s,
                          "version" => tier.version.to_s },
                remediation: "bind the symbol to a Glossarist concept",
                channel: Formula::CHANNEL,
              )
            end
          end
        end

        def record_declaration(declaration, tier, seen, diagnostics)
          symbol = declaration.symbol.to_s
          return if symbol.empty?

          if seen.key?(symbol)
            previous, previous_tier = seen[symbol]
            if previous.to_hash != declaration.to_hash
              tiers = [previous_tier&.tier, tier&.tier].compact.map(&:to_s)
              diagnostics << DuplicateSymbolError.new(
                "symbol #{symbol.inspect} is declared more than once with " \
                "different definitions",
                params: { "symbol" => symbol, "tiers" => tiers },
              ).diagnostic
            end
          else
            seen[symbol] = [declaration, tier]
          end
        end

        def validate_environment(diagnostics)
          @environment.validation_errors.each do |message|
            diagnostics << InvalidBindingError.new(
              message, params: { "formula" => formula_label }
            ).diagnostic
          end

          seen = {}
          Array(@environment.bindings).each do |binding|
            symbol = binding.symbol.to_s
            next if symbol.empty?

            if seen.key?(symbol)
              diagnostics << DuplicateBindingError.new(
                "symbol #{symbol.inspect} is bound more than once",
                params: { "symbol" => symbol },
              ).diagnostic
            else
              seen[symbol] = binding
            end
          end
        end

        def declarations_index(contract)
          index = {}
          contract.declarations.each do |declaration, tier|
            symbol = declaration.symbol.to_s
            next if symbol.empty?

            index[symbol] ||= [declaration, tier]
          end
          Array(@formula.symbols).each do |declaration|
            symbol = declaration.symbol.to_s
            next if symbol.empty?

            index[symbol] ||= [declaration, nil]
          end
          index
        end

        # --- source resolution ----------------------------------------------

        def resolve_source(diagnostics)
          if @formula.semantic
            return Source.new(
              semantic: @formula.semantic,
              target: blank?(@formula.target) ? nil : @formula.target.to_s,
            )
          end

          presentation = @formula.presentation
          text = presentation.text.to_s
          target = blank?(@formula.target) ? nil : @formula.target.to_s
          if (match = ASSIGNMENT.match(text))
            assigned = match[1]
            if target && target != assigned
              diagnostics << TargetMismatchError.new(
                "formula target #{target.inspect} does not match the " \
                "assigned symbol #{assigned.inspect}",
                params: { "formula" => formula_label,
                          "target" => target, "assigned" => assigned },
              ).diagnostic
            end
            target ||= assigned
            text = match[2]
          end
          Source.new(
            semantic: nil, text: text,
            notation: presentation.notation.to_s, target: target
          )
        end

        def validate_expression_against_contract(semantic, contract, diagnostics)
          return unless semantic

          allowed_operators = contract.allowed_operators
          semantic.operators.each do |operator|
            next if allowed_operators.include?(operator)

            diagnostics << UnsupportedExpressionError.new(
              "operator #{operator.inspect} is not declared by the evaluation contract",
              params: { "formula" => formula_label, "operator" => operator },
            ).diagnostic
          end
          allowed_functions = contract.allowed_functions
          semantic.functions.each do |function|
            next if allowed_functions.include?(function)

            diagnostics << UnsupportedExpressionError.new(
              "function #{function.inspect} is not declared by the evaluation contract",
              params: { "formula" => formula_label, "function" => function },
            ).diagnostic
          end
        end

        # --- environment resolution -----------------------------------------

        def resolve_entries(source, declarations, diagnostics)
          env = Array(@environment.bindings).each_with_object({}) do |binding, map|
            map[binding.symbol.to_s] = binding
          end
          entries = []
          if source.semantic
            source.semantic.symbols.each do |symbol|
              declaration, tier = declarations[symbol]
              binding = env[symbol]
              binding ||= constant_binding(symbol, declaration)
              if binding.nil?
                diagnostics << UnboundSymbolError.new(
                  "symbol #{symbol.inspect} is not bound in the evaluation environment",
                  params: { "formula" => formula_label, "symbol" => symbol },
                  remediation: "bind the symbol in the environment or declare a constant value",
                ).diagnostic
                next
              end
              entries << build_entry(symbol, declaration, tier, binding,
                                     diagnostics)
            end
          else
            symbols = (declarations.keys + env.keys).uniq.sort
            symbols.each do |symbol|
              declaration, tier = declarations[symbol]
              binding = env[symbol]
              binding ||= constant_binding(symbol, declaration)
              next if binding.nil?

              entries << build_entry(symbol, declaration, tier, binding,
                                     diagnostics)
            end
          end
          entries
        end

        def constant_binding(symbol, declaration)
          return nil if declaration.nil? || declaration.value.to_s.strip.empty?

          Binding.new(
            symbol: symbol,
            value: declaration.value.to_s,
            unit: declaration.unit,
            type: declaration.declared_type,
            dimension: declaration.dimension,
            concept: declaration.concept,
          )
        end

        def build_entry(symbol, declaration, tier, binding, diagnostics)
          declared_type = declaration&.declared_type
          binding_type = binding.type.to_s.strip.empty? ? nil : binding.type.to_s
          if binding_type.nil? && !binding.unit.to_s.strip.empty?
            binding_type = "quantity"
          end
          if declared_type && binding_type && declared_type != binding_type
            diagnostics << BindingTypeMismatchError.new(
              "symbol #{symbol.inspect} is declared as #{declared_type} but " \
              "bound as #{binding_type}",
              params: { "symbol" => symbol,
                        "declared" => declared_type,
                        "bound" => binding_type },
            ).diagnostic
          end

          unit = binding.unit.to_s
          if unit.strip.empty?
            unit = declaration&.unit.to_s
          end
          unit = nil if unit.strip.empty?
          dimension = binding.dimension.to_s
          if dimension.strip.empty?
            dimension = declaration&.dimension.to_s
          end
          dimension = nil if dimension.strip.empty?

          Entry.new(
            symbol: symbol,
            declaration: declaration,
            tier: tier,
            binding: binding,
            type: binding_type || declared_type || "number",
            unit: unit,
            dimension: dimension,
          )
        end

        def quantity_evaluation?(entries)
          return true if @formula.type.to_s == "quantity"
          return true unless blank?(@formula.dimension)
          return true unless blank?(@formula.unit)

          entries.any? do |entry|
            entry.type == "quantity" ||
              !blank?(entry.unit) ||
              !blank?(entry.dimension)
          end
        end

        def build_bindings(entries, quantity_mode, semantics, diagnostics)
          bindings = {}
          if quantity_mode
            load_unitsml!
            entries.each do |entry|
              quantity = build_quantity(entry, semantics, diagnostics)
              next if quantity.nil?

              check_binding_dimension(entry, quantity, diagnostics)
              bindings[entry.symbol.to_sym] = quantity
            end
          else
            entries.each do |entry|
              bindings[entry.symbol.to_sym] =
                parse_numeric(entry.binding.value.to_s, semantics, entry.symbol)
            end
          end
          bindings
        end

        def build_quantity(entry, semantics, diagnostics)
          value = parse_numeric(entry.binding.value.to_s, semantics, entry.symbol)
          if !blank?(entry.unit)
            ::Unitsml::Quantity.new(value: value, unit_expression: entry.unit)
          elsif entry.type == "quantity" &&
              !blank?(entry.dimension) && entry.dimension != "1"
            diagnostics << InvalidBindingError.new(
              "symbol #{entry.symbol.inspect} needs a unit for dimension " \
              "#{entry.dimension.inspect}",
              params: { "symbol" => entry.symbol,
                        "dimension" => entry.dimension },
            ).diagnostic
            nil
          else
            ::Unitsml::Quantity.new(value: value)
          end
        rescue ::Unitsml::Errors::BaseError => error
          diagnostics << UnitError.new(
            "symbol #{entry.symbol.inspect}: cannot use unit " \
            "#{entry.unit.inspect}: #{error.message}",
            params: { "symbol" => entry.symbol,
                      "unit" => entry.unit.to_s },
          ).diagnostic
          nil
        end

        def check_binding_dimension(entry, quantity, diagnostics)
          actual = normalize_dimension(quantity.dimension_id)
          declared = blank?(entry.declaration&.dimension) ? nil : normalize_dimension(entry.declaration.dimension)
          bound = blank?(entry.binding&.dimension) ? nil : normalize_dimension(entry.binding.dimension)
          if declared && actual != declared
            diagnostics << BindingDimensionMismatchError.new(
              "symbol #{entry.symbol.inspect} is declared with dimension " \
              "#{declared.inspect} but is bound to dimension #{actual.inspect}",
              params: { "symbol" => entry.symbol,
                        "expected" => declared,
                        "actual" => actual },
            ).diagnostic
          end
          if bound && bound != declared && actual != bound
            diagnostics << BindingDimensionMismatchError.new(
              "binding for symbol #{entry.symbol.inspect} declares dimension " \
              "#{bound.inspect} but resolves to dimension #{actual.inspect}",
              params: { "symbol" => entry.symbol,
                        "expected" => bound,
                        "actual" => actual },
            ).diagnostic
          end
        end

        # UnitsML resolves a dimension through its NIST identifier (NISTd1)
        # while contracts and UnitsDB name the UnitsML identifier (d:length);
        # both spellings name the same dimension record.
        def normalize_dimension(dimension)
          text = dimension.to_s.strip
          return text if text.empty? || text == "1"

          record = dimension_record(text)
          return text unless record

          identifier = Array(record.identifiers).find do |item|
            item.type.to_s == "unitsml"
          end
          identifier ? identifier.id.to_s : text
        end

        def dimension_record(text)
          collection = ::Unitsml::Unitsdb.dimensions
          Array(collection.dimensions).find do |record|
            record.id.to_s == text ||
              Array(record.identifiers).any? do |identifier|
                identifier.id.to_s == text
              end ||
              record.short.to_s == text
          end
        rescue StandardError
          nil
        end

        def parse_numeric(value, semantics, symbol)
          text = value.to_s.strip
          unless text.match?(DECIMAL)
            raise InvalidBindingError.new(
              "binding value #{text.inspect} for symbol #{symbol.inspect} " \
              "is not a decimal number",
              params: { "symbol" => symbol.to_s },
            )
          end
          if semantics.ieee754?
            Float(text)
          elsif text.match?(INTEGER)
            Integer(text, 10)
          else
            Rational(text)
          end
        end

        # --- evaluation -----------------------------------------------------

        def compile_source(source)
          if source.semantic
            load_plurimath!(evaluation_request: true)
            ExpressionCompiler.build(source.semantic)
          else
            load_plurimath!
            type = NOTATION_TYPES.fetch(source.notation.to_s)
            ::Plurimath::Math.parse(source.text, type)
          end
        end

        def evaluate_value(compiled, bindings, quantity_mode, semantics,
                           diagnostics)
          if quantity_mode
            evaluate_quantity_value(compiled, bindings, semantics, diagnostics)
          else
            evaluate_numeric_value(compiled, bindings, semantics, diagnostics)
          end
        end

        def evaluate_numeric_value(compiled, bindings, semantics, diagnostics)
          result = compiled.evaluate(
            bindings,
            mode: semantics.plurimath_mode,
            guard_digits: semantics.effective_guard_digits,
          )
          if result.deferred?
            diagnostics << EvaluationDeferredError.new(
              "formula #{formula_label} evaluation deferred at an accuracy " \
              "boundary",
              params: { "formula" => formula_label },
              remediation: "declare guard_digits or ieee-754 numeric semantics",
            ).diagnostic
            return [nil, :deferred]
          end

          value = ValueBuilder.new(semantics).numeric(
            result.value, exact: result.exact?
          )
          check_numeric_type(value, diagnostics)
          status = errors?(diagnostics) ? :error : :evaluated
          [value, status]
        end

        def evaluate_quantity_value(compiled, bindings, semantics, diagnostics)
          result = compiled.evaluate_quantity(bindings)
          quantity = result.value
          if !blank?(@formula.unit)
            quantity = quantity.convert_to(@formula.unit)
          end

          dimension = normalize_dimension(quantity.dimension_id)
          unit = quantity.formula ? quantity.norm_text : nil
          actual_type = quantity_type(quantity, dimension)
          builder = ValueBuilder.new(semantics)
          value = if actual_type == "quantity"
                    builder.quantity(quantity.value, unit, dimension,
                                     exact: result.exact?)
                  else
                    builder.numeric(quantity.value, exact: result.exact?)
                  end

          if !@formula.type.to_s.strip.empty? &&
              @formula.type.to_s != value.type
            diagnostics << TypeMismatchError.new(
              "formula #{formula_label} declares type #{@formula.type.inspect} " \
              "but evaluates to #{value.type.inspect}",
              params: { "formula" => formula_label,
                        "expected" => @formula.type.to_s,
                        "actual" => value.type.to_s },
            ).diagnostic
          end
          if !blank?(@formula.dimension)
            expected_dimension = normalize_dimension(@formula.dimension)
            if expected_dimension != dimension
              diagnostics << DimensionMismatchError.new(
                "formula #{formula_label} declares dimension " \
                "#{@formula.dimension.inspect} but evaluates to dimension " \
                "#{dimension.inspect}",
                params: { "formula" => formula_label,
                          "expected" => expected_dimension,
                          "actual" => dimension.to_s },
              ).diagnostic
            end
          end

          status = errors?(diagnostics) ? :error : :evaluated
          [value, status]
        end

        def quantity_type(quantity, dimension)
          return "number" if quantity.formula.nil? &&
            (dimension.nil? || dimension.to_s == "1")

          unit_text = quantity.norm_text.to_s.strip
          if dimension.to_s == "1" && (unit_text.empty? || unit_text == "1")
            return "number"
          end

          "quantity"
        end

        def check_numeric_type(value, diagnostics)
          expected = @formula.type.to_s
          return if expected.strip.empty?
          return if expected == value.type

          diagnostics << TypeMismatchError.new(
            "formula #{formula_label} declares type #{expected.inspect} but " \
            "evaluates to #{value.type.inspect}",
            params: { "formula" => formula_label,
                      "expected" => expected,
                      "actual" => value.type.to_s },
          ).diagnostic
        end

        def load_plurimath!(evaluation_request: false)
          require "plurimath"
          require "plurimath/evaluation_request" if evaluation_request
        rescue LoadError => error
          raise EngineUnavailableError,
                "plurimath is unavailable: #{error.message}"
        end

        def load_unitsml!
          require "unitsml"
        rescue LoadError => error
          raise EngineUnavailableError,
                "unitsml is unavailable: #{error.message}"
        end

        def map_external_error(error)
          name = error.class.name.to_s
          message = error.message.to_s
          case name
          when "Plurimath::Math::ParseError", "Plurimath::ParseError",
               "Plurimath::Errors::ParseError", "Plurimath::InvalidTypeError"
            ParseError.new(truncate_message(message),
                           params: { "formula" => formula_label })
          when "Plurimath::Errors::Evaluation::DivisionByZeroError"
            DivisionByZeroError.new(message,
                                    params: { "formula" => formula_label })
          when "Plurimath::Errors::Evaluation::MissingVariableError"
            match = message.match(/variable `([^`]+)`/)
            UnboundSymbolError.new(
              "symbol #{match ? match[1].inspect : '?'} is not bound in the " \
              "evaluation environment",
              params: { "formula" => formula_label,
                        "symbol" => match ? match[1] : "" },
              remediation: "bind the symbol in the environment or declare a constant value",
            )
          when "Plurimath::Errors::Evaluation::UnsupportedExpressionError"
            UnsupportedExpressionError.new(message,
                                           params: { "formula" => formula_label })
          when "Plurimath::Errors::Evaluation::MathDomainError"
            MathDomainError.new(message,
                                params: { "formula" => formula_label })
          when "Plurimath::Errors::Evaluation::NonFiniteResultError"
            NonFiniteResultError.new(message,
                                     params: { "formula" => formula_label })
          when "Plurimath::Errors::Evaluation::InvalidBindingError",
               "Plurimath::Errors::Evaluation::InvalidBindingKeyError"
            InvalidBindingError.new(message,
                                    params: { "formula" => formula_label })
          when "Unitsml::Errors::IndeterminateResultError"
            DivisionByZeroError.new(message,
                                    params: { "formula" => formula_label })
          when "Unitsml::Errors::DimensionMismatchError"
            DimensionMismatchError.new(message,
                                       params: { "formula" => formula_label })
          when "Unitsml::Errors::ParseError", "Unitsml::Errors::UnknownUnitError",
               "Unitsml::Errors::UnknownPrefixError"
            UnitError.new(message, params: { "formula" => formula_label })
          when "Unitsml::Errors::BaseError"
            UnitOperationError.new(message,
                                   params: { "formula" => formula_label })
          else
            InternalEvaluationError.new(
              "#{name}: #{truncate_message(message)}",
              params: { "formula" => formula_label, "class" => name },
            )
          end
        end

        def truncate_message(message)
          message.to_s[0, MAX_MESSAGE]
        end

        def blank?(value)
          value.nil? || value.to_s.strip.empty?
        end

        def build_result(value, status, diagnostics, semantic, semantics,
                         contract, target)
          Result.new(
            formula: @formula,
            value: value,
            semantic: semantic,
            diagnostics: diagnostics,
            status: status,
            numeric_semantics: semantics,
            target: target,
            contract: contract,
          )
        end
      end

      # The derive-stage transform for formula evaluation at usage: evaluates
      # every selected entry carrying a formula payload (the declared
      # numeric semantics, UnitsML units and evaluation contract apply) and
      # attaches the typed Result report as derived `formula_evaluation` data,
      # contributing the OutputModel-level `formulas` derived view. Bindings
      # come from the transform's `environment` parameter, with an optional
      # per-entry `environment` attribute merged over it.
      class Transform
        include DerivedViewTransform

        NAME = "evaluate-formulas"
        PARAMETERS = %w[environment contract attribute].freeze

        Subject = Struct.new(:id, :address, :kind, :attributes, :entry,
                             keyword_init: true)

        def initialize(parameters: {})
          params = stringify(parameters)
          @environment = params["environment"]
          @contract = params["contract"]
          attribute = params["attribute"].to_s
          @attribute = attribute.empty? ? "formula_evaluation" : attribute
          @applied = false
          @subjects = []
          @evaluations = []
          @diagnostics = []
        end

        def apply(entries, _context)
          entries = Array(entries)
          @applied = true
          @subjects = entries.map { |entry| subject_from(entry) }
          @evaluations, @diagnostics = evaluate(@subjects)
          entries
        end

        # The OutputModel-level formulas view: every evaluated formula's
        # typed report (status, canonical value, numeric semantics, target and
        # diagnostics) alongside the transform's diagnostics.
        def derived_view(entries, context)
          if @applied
            evaluations = @evaluations
            diagnostics = @diagnostics
          else
            evaluations, diagnostics = evaluate(subjects_for(entries, context))
          end
          DerivedViewResult.new(
            kind: "formulas",
            report: {
              "evaluations" => evaluations,
              "valid" => diagnostics.none?(&:error?),
            },
            diagnostics: diagnostics,
          )
        end

        private

        def stringify(value)
          case value
          when GraphRecord
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = stringify(item)
            end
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

        def subject_from(entry)
          Subject.new(
            id: entry.id.to_s, address: entry.address.to_s,
            kind: entry.kind.to_s,
            attributes: Formula.normalize_payload(entry.attributes),
            entry: entry,
          )
        end

        def subjects_for(entries, context)
          list = Array(entries)
          list = Array(context&.entries) if list.empty?
          return list.map { |entry| subject_from(entry) } unless list.empty?

          Array(context&.nodes).filter_map { |node| subject_from_node(node) }
        end

        def subject_from_node(node)
          contract =
            case node
            when NextGraph::NodeContract then node
            when NextGraph::Projection::Node then node.contract
            end
          return nil if contract.nil?

          Subject.new(
            id: contract.id.to_s, address: contract.address.to_s,
            kind: contract.kind.to_s,
            attributes: Formula.normalize_payload(contract.attributes),
            entry: nil,
          )
        end

        def evaluate(subjects)
          evaluations = []
          diagnostics = []
          subjects.each do |subject|
            formula = Formula.extract_node(
              subject.attributes, id: subject.id, address: subject.address,
              kind: subject.kind,
            )
            next if formula.nil?

            result = Evaluate.call(
              formula: formula,
              environment: environment_for(subject.attributes),
              contract: @contract,
            )
            subject.entry&.set_derived(@attribute, result.to_report)
            evaluations << {
              "entry_id" => subject.id,
              "address" => subject.address,
              "formula_id" => formula.id.to_s,
              "report" => result.to_report,
            }
            diagnostics.concat(result.diagnostics)
          end
          [evaluations, diagnostics]
        end

        def environment_for(attributes)
          base = Environment.from_value(@environment)
          extra_raw = attributes["environment"]
          return base if extra_raw.nil?

          extra = Environment.from_value(extra_raw)
          merged = {}
          Array(base.bindings).each do |binding|
            merged[binding.symbol.to_s] = binding
          end
          Array(extra.bindings).each do |binding|
            merged[binding.symbol.to_s] = binding
          end
          Environment.new(bindings: merged.values)
        end
      end
    end
  end
end
