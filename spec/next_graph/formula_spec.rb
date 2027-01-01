# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::Projection::Formula::Evaluate do
  def expression
    NextGraph::Projection::Formula::Expression
  end

  def number(text)
    expression.number(text)
  end

  def variable(name)
    expression.variable(name)
  end

  def binary(operator, left, right)
    expression.binary(operator, left, right)
  end

  def function(name, argument)
    expression.function(name, argument)
  end

  def semantics(**attributes)
    NextGraph::Projection::Formula::NumericSemantics.new(**attributes)
  end

  def declaration(**attributes)
    NextGraph::Projection::Formula::SymbolDeclaration.new(**attributes)
  end

  def tier(**attributes)
    NextGraph::Projection::Formula::VocabularyTier.new(**attributes)
  end

  def contract(**attributes)
    NextGraph::Projection::Formula::EvaluationContract.new(**attributes)
  end

  def presentation(text, notation: "asciimath")
    NextGraph::Projection::Formula::Presentation.new(
      notation: notation, text: text,
    )
  end

  def formula_node(**attributes)
    NextGraph::Projection::Formula::FormulaNode.new(**attributes)
  end

  def evaluate(formula, environment: nil, contract: nil)
    described_class.call(
      formula: formula, environment: environment, contract: contract,
    )
  end

  def codes(result)
    result.diagnostics.map(&:code)
  end

  describe "lutaml-model declarations" do
    it "round-trips a formula node with its semantic tree, symbols and contract" do
      node = NextGraph::Projection::Formula::FormulaNode.from_hash(
        "id" => "velocity",
        "address" => "anchor:formula-velocity",
        "source_node" => "anchor:clause-a-101",
        "target" => "v",
        "presentation" => {
          "notation" => "asciimath",
          "text" => "v = d / t",
        },
        "semantic" => {
          "kind" => "binary",
          "operator" => "/",
          "left" => { "kind" => "variable", "name" => "d" },
          "right" => { "kind" => "variable", "name" => "t" },
        },
        "type" => "quantity",
        "dimension" => "d:velocity",
        "unit" => "m/s",
        "numeric_semantics" => {
          "representation" => "exact-rational",
          "precision" => 4,
          "rounding" => "half-even",
        },
        "symbols" => [
          {
            "symbol" => "d",
            "kind" => "domain",
            "type" => "quantity",
            "dimension" => "d:length",
            "unit" => "m",
            "concept" => "glossarist:length",
          },
        ],
        "contract" => {
          "schema_version" => "1",
          "tiers" => [
            {
              "tier" => "domain",
              "vocabulary" => "glossarist:iso-80000",
              "version" => "2026",
              "symbols" => [],
            },
          ],
        },
      )

      expect(node.semantic).to be_a(NextGraph::Projection::Formula::Expression)
      expect(node.semantic.left.name).to eq("d")
      expect(node.presentation.text).to eq("v = d / t")
      expect(node.numeric_semantics.precision).to eq(4)
      expect(node.symbols.first.concept).to eq("glossarist:length")
      expect(node.contract.tiers.first.version).to eq("2026")

      restored = NextGraph::Projection::Formula::FormulaNode.from_hash(node.to_hash)
      expect(restored.to_hash).to eq(node.to_hash)
      expect(restored.semantic.right.name).to eq("t")
      expect(restored.symbols.first.dimension).to eq("d:length")
    end

    it "round-trips an expression tree recursively" do
      tree = binary(
        "+",
        function("sqrt", variable("x")),
        expression.unary("-", number("2")),
      )
      restored = NextGraph::Projection::Formula::Expression.from_hash(tree.to_hash)
      expect(restored.to_hash).to eq(tree.to_hash)
      expect(restored.symbols).to eq(["x"])
      expect(restored.operators).to eq(["+", "-"])
      expect(restored.functions).to eq(["sqrt"])
    end
  end

  describe "numeric evaluation" do
    it "evaluates exact rational arithmetic with exact rational bindings" do
      node = formula_node(
        id: "sum-ratio",
        semantic: binary(
          "/",
          binary("+", variable("a"), variable("b")),
          variable("c"),
        ),
      )
      result = evaluate(node, environment: { "a" => "1", "b" => "2", "c" => "3" })

      expect(result).to be_evaluated
      expect(result).to be_valid
      expect(result.value.type).to eq("number")
      expect(result.value.kind).to eq("integer")
      expect(result.value.value).to eq("1")
      expect(result.value.exact).to be(true)
      expect(result.diagnostics).to be_empty
    end

    it "keeps decimal bindings exact as rationals" do
      node = formula_node(
        semantic: binary("*", variable("a"), variable("b")),
      )
      result = evaluate(node, environment: { "a" => "0.1", "b" => "0.2" })

      expect(result).to be_evaluated
      expect(result.value.kind).to eq("rational")
      expect(result.value.value).to eq("1/50")
      expect(result.value.numerator).to eq("1")
      expect(result.value.denominator).to eq("50")
      expect(result.value.exact).to be(true)
    end

    it "applies the declared rounding and precision to the canonical value" do
      half_up = semantics(precision: 3, rounding: "half-up")
      upper = evaluate(
        formula_node(
          semantic: binary("/", number("2"), number("3")),
          numeric_semantics: half_up,
        ),
      )
      expect(upper).to be_evaluated
      expect(upper.value.value).to eq("2/3")
      expect(upper.value.rounded).to eq("0.667")
      expect(upper.value.precision).to eq(3)
      expect(upper.value.rounding).to eq("half-up")

      half_even = semantics(precision: 2, rounding: "half-even")
      lower = evaluate(
        formula_node(
          semantic: binary("/", number("5"), number("4")),
          numeric_semantics: half_even,
        ),
      )
      expect(lower).to be_evaluated
      expect(lower.value.value).to eq("5/4")
      expect(lower.value.rounded).to eq("1.2")
    end

    it "evaluates under IEEE 754 semantics with deterministic float bits" do
      node = formula_node(
        id: "third",
        semantic: binary("/", number("1"), number("3")),
        numeric_semantics: semantics(representation: "ieee-754", precision: 4),
      )
      result = evaluate(node)
      expected_float = 1.0 / 3.0

      expect(result).to be_evaluated
      expect(result.value.type).to eq("number")
      expect(result.value.kind).to eq("float")
      expect(result.value.value).to eq(expected_float.to_s)
      expect(result.value.bits).to eq([expected_float].pack("G").unpack1("H*"))
      expect(result.value.rounded).to eq("0.3333")
      expect(result.value.exact).to be(false)
    end

    it "produces the same report across repeated evaluations" do
      node = formula_node(
        id: "deterministic",
        semantic: binary("/", variable("a"), variable("b")),
        numeric_semantics: semantics(representation: "ieee-754"),
      )
      first = evaluate(node, environment: { "a" => "1", "b" => "3" })
      second = evaluate(node, environment: { "a" => "1", "b" => "3" })
      expect(first.to_report).to eq(second.to_report)
    end

    it "evaluates a presentation expression when no semantic tree is given" do
      node = formula_node(
        presentation: presentation("2 + 3 * 4"),
        type: "number",
      )
      result = evaluate(node)
      expect(result).to be_evaluated
      expect(result.value.kind).to eq("integer")
      expect(result.value.value).to eq("14")
    end

    it "derives the target from an assignment presentation" do
      node = formula_node(
        presentation: presentation("v = 6 / 2"),
        type: "number",
      )
      result = evaluate(node)
      expect(result).to be_evaluated
      expect(result.target).to eq("v")
      expect(result.value.value).to eq("3")
    end

    it "evaluates a comparison to a boolean and checks the declared type" do
      boolean = formula_node(
        presentation: presentation("2 < 3"),
        type: "boolean",
      )
      result = evaluate(boolean)
      expect(result).to be_evaluated
      expect(result.value.type).to eq("boolean")
      expect(result.value.value).to eq("true")

      mismatch = evaluate(
        formula_node(presentation: presentation("2 < 3"), type: "number"),
      )
      expect(mismatch).to be_error
      expect(codes(mismatch)).to include("mxg:formula/type-mismatch")
    end

    it "defers an exact-rational transcendental without guard digits" do
      node = formula_node(semantic: function("sqrt", number("2")))
      result = evaluate(node)
      expect(result).to be_deferred
      expect(result.value).to be_nil
      expect(codes(result)).to include("mxg:formula/evaluation-deferred")
    end

    it "computes a guard-digit decimal when guard_digits is declared" do
      node = formula_node(
        semantic: function("sqrt", number("2")),
        numeric_semantics: semantics(guard_digits: 10),
      )
      result = evaluate(node)
      expect(result).to be_evaluated
      expect(result.value.kind).to eq("decimal")
      expect(result.value.value).to start_with("1.414")
      expect(result.value.exact).to be(false)
    end

    it "reports a division by zero as a typed diagnostic" do
      node = formula_node(semantic: binary("/", number("1"), number("0")))
      result = evaluate(node)
      expect(result).to be_error
      expect(codes(result)).to include("mxg:formula/division-by-zero")
    end
  end

  describe "validation and diagnostics" do
    it "reports an unbound symbol before evaluation" do
      node = formula_node(semantic: variable("missing"), type: "number")
      result = evaluate(node)
      expect(result).to be_error
      expect(result.value).to be_nil
      expect(codes(result)).to include("mxg:formula/unbound-symbol")
    end

    it "reports an invalid numeric semantics declaration" do
      node = formula_node(
        semantic: number("1"),
        numeric_semantics: semantics(representation: "decimal"),
      )
      result = evaluate(node)
      expect(result).to be_error
      expect(codes(result)).to include("mxg:formula/invalid-numeric-semantics")
    end

    it "reports an invalid semantic expression" do
      node = formula_node(
        semantic: binary("mod", number("1"), number("2")),
      )
      result = evaluate(node)
      expect(result).to be_error
      expect(codes(result)).to include("mxg:formula/invalid-expression")
    end

    it "reports an unsupported operator declared away from the core tier" do
      restricted = contract(
        tiers: [
          tier(tier: "core", operators: ["+"], functions: []),
        ],
      )
      node = formula_node(
        semantic: binary("*", number("2"), number("3")),
      )
      result = evaluate(node, contract: restricted)
      expect(result).to be_error
      expect(codes(result)).to include("mxg:formula/unsupported-expression")
    end

    it "reports duplicate symbol declarations across tiers" do
      duplicate = contract(
        tiers: [
          tier(
            tier: "core", operators: ["+"], functions: [],
            symbols: [declaration(symbol: "c", kind: "constant", value: "1")],
          ),
          tier(
            tier: "quantity", vocabulary: "unitsml",
            symbols: [declaration(symbol: "c", kind: "constant", value: "2")],
          ),
        ],
      )
      result = evaluate(
        formula_node(semantic: variable("c")), contract: duplicate,
      )
      expect(result).to be_error
      expect(codes(result)).to include("mxg:formula/duplicate-symbol")
    end

    it "reports a binding whose type conflicts with its declaration" do
      quantity_declaration = contract(
        tiers: [
          tier(
            tier: "quantity", vocabulary: "unitsml",
            symbols: [
              declaration(
                symbol: "d", kind: "quantity", type: "quantity",
                dimension: "d:length", unit: "m", concept: "glossarist:length",
              ),
            ],
          ),
        ],
      )
      result = evaluate(
        formula_node(semantic: variable("d"), type: "quantity"),
        environment: { "d" => { "value" => "2", "type" => "number" } },
        contract: quantity_declaration,
      )
      expect(result).to be_error
      expect(codes(result)).to include("mxg:formula/binding-type-mismatch")
    end

    it "warns when a domain symbol has no Glossarist concept binding" do
      domain_contract = contract(
        tiers: [
          tier(
            tier: "domain",
            vocabulary: "glossarist:iso-80000",
            version: "2026",
            symbols: [
              declaration(symbol: "m", kind: "domain", type: "number"),
            ],
          ),
        ],
      )
      result = evaluate(
        formula_node(semantic: variable("m")),
        environment: { "m" => "5" },
        contract: domain_contract,
      )
      expect(result).to be_evaluated
      expect(codes(result)).to include("mxg:formula/symbol-concept-missing")
      expect(result.valid?).to be(true)
    end

    it "reports a target that disagrees with the assigned symbol" do
      node = formula_node(
        presentation: presentation("v = 2"),
        target: "x",
        type: "number",
      )
      result = evaluate(node)
      expect(result).to be_error
      expect(codes(result)).to include("mxg:formula/target-mismatch")
    end
  end

  describe "quantity and unit evaluation" do
    def domain_contract
      contract(
        tiers: [
          tier(
            tier: "domain",
            vocabulary: "glossarist:si",
            version: "2026",
            source: "node:vocabulary/si",
            symbols: [
              declaration(
                symbol: "d", kind: "domain", type: "quantity",
                dimension: "d:length", unit: "m",
                concept: "glossarist:length",
              ),
              declaration(
                symbol: "t", kind: "domain", type: "quantity",
                dimension: "d:time", unit: "s",
                concept: "glossarist:time",
              ),
            ],
          ),
        ],
      )
    end

    it "evaluates a formula for bound quantities with dimension and unit checks" do
      node = formula_node(
        id: "velocity",
        target: "v",
        presentation: presentation("v = d / t"),
        type: "quantity",
        dimension: "d:velocity",
        unit: "km/h",
        contract: domain_contract,
      )
      result = evaluate(
        node,
        environment: {
          "d" => { "value" => "1000", "unit" => "m" },
          "t" => { "value" => "3600", "unit" => "s" },
        },
      )

      expect(result).to be_evaluated
      expect(result.target).to eq("v")
      expect(result.value.type).to eq("quantity")
      expect(result.value.dimension).to eq("d:velocity")
      expect(result.value.value).to eq("1")
      expect(result.value.unit.to_s).to include("km")
      expect(result.value.unit.to_s).to include("h")
    end

    it "reports a formula dimension mismatch" do
      node = formula_node(
        id: "velocity",
        semantic: binary("/", variable("d"), variable("t")),
        type: "quantity",
        dimension: "d:length",
        contract: domain_contract,
      )
      result = evaluate(
        node,
        environment: {
          "d" => { "value" => "10", "unit" => "m" },
          "t" => { "value" => "2", "unit" => "s" },
        },
      )
      expect(result).to be_error
      expect(codes(result)).to include("mxg:formula/dimension-mismatch")
    end

    it "reports a binding that resolves to another dimension" do
      node = formula_node(
        semantic: variable("d"),
        type: "quantity",
        contract: domain_contract,
      )
      result = evaluate(
        node,
        environment: { "d" => { "value" => "5", "unit" => "s" } },
      )
      expect(result).to be_error
      expect(codes(result)).to include("mxg:formula/binding-dimension-mismatch")
    end

    it "resolves a core constant declaration when no binding is supplied" do
      constant_contract = contract(
        tiers: [
          tier(
            tier: "core",
            operators: ["*"],
            functions: [],
            symbols: [
              declaration(
                symbol: "c", kind: "constant", value: "299792458",
                type: "quantity", dimension: "d:velocity",
                unit: "m/s", concept: "glossarist:speed-of-light",
              ),
            ],
          ),
        ],
      )
      node = formula_node(
        semantic: binary("*", variable("c"), number("2")),
        type: "quantity",
        dimension: "d:velocity",
        contract: constant_contract,
      )
      result = evaluate(node)
      expect(result).to be_evaluated
      expect(result.value.type).to eq("quantity")
      expect(result.value.dimension).to eq("d:velocity")
      expect(result.value.value).to eq("599584916")
    end
  end
end

RSpec.describe "evaluate-formulas derive transform" do
  def formula_payload(**overrides)
    payload = {
      "id" => "velocity",
      "address" => "anchor:formula-velocity",
      "target" => "v",
      "presentation" => { "notation" => "asciimath", "text" => "v = d / t" },
      "type" => "number",
      "numeric_semantics" => {
        "representation" => "exact-rational", "precision" => 4,
        "rounding" => "half-even",
      },
      "symbols" => [
        { "symbol" => "d", "kind" => "variable", "type" => "number" },
        { "symbol" => "t", "kind" => "variable", "type" => "number" },
      ],
    }
    payload.merge(overrides)
  end

  def graph_object(id:, kind:, canonical:, title:, metadata: {},
                   variants: {})
    attributes = {
      "title" => title,
      "canonical" => canonical,
      "content_hash" => "hash-#{id}",
    }
    metadata.each { |key, value| attributes[key.to_s] = value }
    attributes["variant"] = NextGraph::GraphRecord.from(variants)
    NextGraph::GraphObject.new(
      id: id, kind: kind,
      attributes: NextGraph::GraphRecord.from(attributes),
    )
  end

  def evaluate_yaml(yaml, nodes, parameters: {})
    NextGraph::Projection::Evaluator.new(
      definition: NextGraph::Projection::Definition.from_yaml(yaml),
      nodes: nodes, parameters: parameters,
    ).evaluate
  end

  let(:definition_yaml) do
    <<~YAML
      schema_version: "1"
      name: formula-evaluation
      select:
        predicates:
          - {field: kind, operator: in, values: [formula, clause]}
      derive:
        - name: evaluate-formulas
          parameters:
            environment:
              d: "1000"
              t: "40"
    YAML
  end

  let(:nodes) do
    [
      graph_object(
        id: "formula-velocity-en", kind: "formula",
        canonical: "urn:collection:s4#formula:velocity",
        title: "Velocity", metadata: { "formula" => formula_payload },
        variants: { "edition" => "4.10.0", "locale" => "en" },
      ),
      graph_object(
        id: "clause-a-101-en", kind: "clause",
        canonical: "urn:collection:s4#clause:A-101",
        title: "A-101 Purpose",
        variants: { "edition" => "4.10.0", "locale" => "en" },
      ),
    ]
  end

  it "is registered as evaluate-formulas" do
    expect(NextGraph::Projection::Transforms.lookup("evaluate-formulas"))
      .to eq(NextGraph::Projection::Formula::Transform)
  end

  it "evaluates formula nodes at usage and attaches the typed value to entries" do
    result = evaluate_yaml(definition_yaml, nodes)
    expect(result).to be_valid
    expect(result.diagnostics).to eq([])
    expect(result.output_model.stages).to include("derive")

    entry = result.output_model.entries
                  .find { |item| item.id == "formula-velocity-en" }
    evaluation = entry.derived["formula_evaluation"]
    expect(evaluation["status"]).to eq("evaluated")
    expect(evaluation["target"]).to eq("v")
    expect(evaluation["value"]).to include(
      "type" => "number", "kind" => "integer", "value" => "25",
      "exact" => true, "precision" => 4, "rounded" => "25",
    )
    expect(evaluation["numeric_semantics"]).to include(
      "representation" => "exact-rational", "precision" => 4,
      "rounding" => "half-even",
    )
    expect(evaluation["formula"]["address"]).to eq("anchor:formula-velocity")

    clause = result.output_model.entries
                   .find { |item| item.id == "clause-a-101-en" }
    expect(clause.derived).not_to have_key("formula_evaluation")

    view = result.output_model.formulas
    expect(result.output_model.report["formulas"]).to eq(view)
    expect(view["valid"]).to be(true)
    expect(view["evaluations"].map { |item| item["entry_id"] })
      .to eq(["formula-velocity-en"])
    expect(view["evaluations"].first["report"]["value"]["value"]).to eq("25")
  end

  it "evaluates the formula payload carried directly by a formula node" do
    direct = formula_payload.reject do |key, _|
      %w[id address].include?(key)
    end
    direct["environment"] = { "d" => "60", "t" => "4" }
    direct_nodes = [
      graph_object(
        id: "formula-direct-en", kind: "formula",
        canonical: "urn:collection:s4#formula:direct",
        title: "Direct", metadata: direct,
        variants: { "edition" => "4.10.0", "locale" => "en" },
      ),
    ]
    yaml = <<~YAML
      schema_version: "1"
      name: formula-direct
      select:
        predicates:
          - {field: kind, operator: in, values: [formula]}
      derive:
        - name: evaluate-formulas
    YAML
    result = evaluate_yaml(yaml, direct_nodes)
    expect(result).to be_valid
    entry = result.output_model.entries.first
    evaluation = entry.derived["formula_evaluation"]
    expect(evaluation["status"]).to eq("evaluated")
    expect(evaluation["value"]["value"]).to eq("15")
    expect(evaluation["formula"]["address"])
      .to eq("urn:collection:s4#formula:direct")
  end

  it "scopes formula evaluation to the selected variant entries" do
    editioned = nodes + [
      graph_object(
        id: "formula-velocity-4.9-en", kind: "formula",
        canonical: "urn:collection:s4#formula:velocity-old",
        title: "Velocity (4.9.0)",
        metadata: { "formula" => formula_payload("address" => "anchor:formula-velocity-old") },
        variants: { "edition" => "4.9.0", "locale" => "en" },
      ),
    ]
    yaml = definition_yaml.sub(
      "select:",
      "parameters:\n  - {name: edition, type: variant}\nselect:",
    )
    result = evaluate_yaml(yaml, editioned, parameters: { "edition" => "4.10.0" })
    expect(result).to be_valid
    expect(result.output_model.entries.map(&:id))
      .to contain_exactly("formula-velocity-en", "clause-a-101-en")
    expect(result.output_model.formulas["evaluations"].map { |item| item["entry_id"] })
      .to eq(["formula-velocity-en"])
  end

  it "reports formula evaluation errors through the derived view and diagnostics" do
    yaml = <<~YAML
      schema_version: "1"
      name: formula-unbound
      select:
        predicates:
          - {field: kind, operator: in, values: [formula]}
      derive:
        - name: evaluate-formulas
          parameters:
            environment:
              d: "1000"
    YAML
    result = evaluate_yaml(yaml, nodes)
    expect(result).not_to be_valid
    expect(result.diagnostics.map(&:code)).to include("mxg:formula/unbound-symbol")
    entry = result.output_model.entries.first
    evaluation = entry.derived["formula_evaluation"]
    expect(evaluation["status"]).to eq("error")
    expect(evaluation["diagnostics"].map { |item| item["code"] })
      .to include("mxg:formula/unbound-symbol")
    expect(result.output_model.formulas["valid"]).to be(false)
  end

  it "builds the formulas derived view from nodes through DerivedViews.build" do
    contract = NextGraph::NodeContract.new(
      id: "formula-velocity-en", kind: "formula", family: "math",
      address: "urn:collection:s4#formula:velocity",
      title: "Velocity",
      attributes: {
        "canonical" => "urn:collection:s4#formula:velocity",
        "formula" => formula_payload,
      },
      variants: { "edition" => "4.10.0", "locale" => "en" },
    )
    views = NextGraph::Projection::DerivedViews.build(
      nodes: [contract],
      formulas: { environment: { "d" => "1000", "t" => "40" } },
    )
    expect(views).to be_valid
    expect(views.formulas["valid"]).to be(true)
    evaluation = views.formulas["evaluations"].first
    expect(evaluation["entry_id"]).to eq("formula-velocity-en")
    expect(evaluation["report"]["value"]["value"]).to eq("25")
  end
end
