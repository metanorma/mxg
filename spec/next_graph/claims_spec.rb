# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::Projection::Claims::ConformanceEvaluator do
  def statement(**attributes)
    NextGraph::Projection::Claims::NormativeStatement.new(**attributes)
  end

  def requirement(**attributes)
    NextGraph::Projection::Claims::Requirement.new(**attributes)
  end

  def test_node(**attributes)
    NextGraph::Projection::Claims::ConformanceTest.new(**attributes)
  end

  def evidence(**attributes)
    NextGraph::Projection::Claims::ConformanceEvidence.new(**attributes)
  end

  def conformance_class(**attributes)
    NextGraph::Projection::Claims::ConformanceClass.new(**attributes)
  end

  def link(**attributes)
    NextGraph::Projection::Claims::ConformanceLink.new(**attributes)
  end

  def model(**attributes)
    NextGraph::Projection::Claims::ConformanceModel.new(**attributes)
  end

  def codes(result)
    result.diagnostics.map(&:code)
  end

  def obligation_statement(id: "s-req-1", **rest)
    statement(
      id: id,
      modality: "obligation",
      norm: "A-101",
      actor: "operator",
      action: "record",
      object: "the event",
      condition: "the alarm is active",
      source_node: "anchor:req-1",
      concept: "glossarist:record",
      **rest,
    )
  end

  # A conformance model with three requirements: req-1 is nonconformant
  # (one passing and one failing test), req-2 is conformant, req-3 is
  # untested.
  def mapping_model
    model(
      requirements: [
        requirement(
          id: "req-1", address: "anchor:req-1",
          title: "Record alarm events",
          statement: obligation_statement,
        ),
        requirement(
          id: "req-2", address: "anchor:req-2",
          title: "Review limits",
          statement: statement(
            id: "s-req-2", modality: "recommendation", actor: "operator",
            action: "review", object: "the limits",
            condition: "quarterly", source_node: "anchor:req-2",
          ),
        ),
        requirement(
          id: "req-3", address: "anchor:req-3",
          title: "Override limits",
          statement: statement(
            id: "s-req-3", modality: "permission", actor: "operator",
            action: "override", object: "the limits",
            source_edge: "link:override",
          ),
        ),
      ],
      tests: [
        test_node(id: "test-1", address: "anchor:test-1",
                  title: "Audit alarm event", verification_method: "inspection"),
        test_node(id: "test-2", address: "anchor:test-2",
                  title: "Fault injection", verification_method: "test"),
        test_node(id: "test-3", address: "anchor:test-3",
                  title: "Quarterly review", verification_method: "review"),
      ],
      evidence: [
        evidence(id: "ev-1", address: "anchor:ev-1",
                 title: "Audit report", result: "pass"),
        evidence(id: "ev-2", address: "anchor:ev-2",
                 title: "Fault injection log", result: "fail"),
        evidence(id: "ev-3", address: "anchor:ev-3",
                 title: "Review record", result: "pass"),
      ],
      links: [
        link(id: "l-1", type: "requirement-test", source: "req-1",
             target: "test-1"),
        link(id: "l-2", type: "requirement-test", source: "req-1",
             target: "test-2"),
        link(id: "l-3", type: "requirement-test", source: "req-2",
             target: "test-3"),
        link(id: "l-4", type: "test-evidence", source: "test-1",
             target: "ev-1"),
        link(id: "l-5", type: "test-evidence", source: "test-2",
             target: "ev-2"),
        link(id: "l-6", type: "test-evidence", source: "test-3",
             target: "ev-3"),
      ],
    )
  end

  describe "lutaml-model declarations" do
    it "round-trips a conformance model with typed statements and edges" do
      round_trip = NextGraph::Projection::Claims::ConformanceModel.from_hash(
        "schema_version" => "1",
        "statements" => [
          {
            "id" => "s-edge", "modality" => "permission",
            "actor" => "operator", "action" => "override",
            "object" => "the limit", "condition" => "supervised",
            "source_edge" => "l-1",
          },
        ],
        "classes" => [
          { "id" => "class-a", "name" => "Class A", "level" => "A" },
        ],
        "requirements" => [
          {
            "id" => "req-1", "address" => "anchor:req-1",
            "title" => "Record alarm events",
            "statement" => {
              "id" => "s-1", "modality" => "obligation",
              "actor" => "operator", "action" => "record",
              "object" => "the event", "condition" => "the alarm is active",
              "source_node" => "anchor:req-1",
            },
          },
        ],
        "tests" => [
          { "id" => "test-1", "method" => "inspection", "title" => "Audit" },
        ],
        "evidence" => [
          { "id" => "ev-1", "result" => "pass", "title" => "Audit report" },
        ],
        "links" => [
          { "id" => "l-1", "type" => "requirement-test",
            "source" => "req-1", "target" => "test-1" },
          { "id" => "l-2", "type" => "test-evidence",
            "source" => "test-1", "target" => "ev-1" },
        ],
      )

      expect(round_trip.requirements.first.statement.modality)
        .to eq("obligation")
      expect(round_trip.requirements.first.statement.condition)
        .to eq("the alarm is active")
      expect(round_trip.statements.first.source_edge).to eq("l-1")
      expect(round_trip.tests.first.verification_method).to eq("inspection")
      expect(round_trip.links.map(&:type))
        .to eq(%w[requirement-test test-evidence])

      restored =
        NextGraph::Projection::Claims::ConformanceModel.from_hash(
          round_trip.to_hash,
        )
      expect(restored.to_hash).to eq(round_trip.to_hash)
      expect(restored.requirements.first.statement.actor).to eq("operator")
    end
  end

  describe "typed normative statements" do
    it "renders the statement wording from its typed fields" do
      obligation = obligation_statement
      expect(obligation.keyword).to eq("shall")
      expect(obligation.wording)
        .to eq("operator shall record the event when the alarm is active")
      expect(obligation).to be_on_node
      expect(obligation).not_to be_on_edge
      expect(obligation).to be_obligation
      expect(obligation.validation_errors).to be_empty

      permission = statement(
        id: "s-permission", modality: "permission", actor: "operator",
        action: "override", object: "the limit", source_edge: "l-1",
      )
      expect(permission.keyword).to eq("may")
      expect(permission.wording).to eq("operator may override the limit")
      expect(permission).to be_permission
      expect(permission).to be_on_edge
    end

    it "normalizes modality aliases and reports invalid modalities" do
      expect(
        NextGraph::Projection::Claims::NormativeStatement.modality_for("shall"),
      ).to eq("obligation")
      expect(
        NextGraph::Projection::Claims::NormativeStatement
          .modality_for("recommended"),
      ).to eq("recommendation")
      expect(
        NextGraph::Projection::Claims::NormativeStatement.modality_for("may"),
      ).to eq("permission")

      invalid = statement(id: "s-bad", modality: "mandate", action: "x",
                          source_node: "anchor:x")
      expect(invalid.validation_errors.join(" ")).to include("modality")
      unsourced = statement(id: "s-free", modality: "obligation",
                            action: "x")
      expect(unsourced.validation_errors.join(" ")).to include("source")
    end
  end

  describe "compliance mapping" do
    it "traverses requirements to tests to evidence and computes statuses" do
      evaluator = described_class.new(model: mapping_model)
      mapping = evaluator.evaluate

      expect(mapping).to be_valid
      expect(mapping.checks.map(&:requirement_id))
        .to eq(%w[req-1 req-2 req-3])
      expect(mapping.status_for("req-1")).to eq("nonconformant")
      expect(mapping.status_for("req-2")).to eq("conformant")
      expect(mapping.status_for("req-3")).to eq("unverified")
      expect(mapping).not_to be_conformant

      first = mapping.check("req-1")
      expect(first.statement.modality).to eq("obligation")
      expect(first.statement.actor).to eq("operator")
      expect(first.test_ids).to eq(%w[test-1 test-2])
      expect(first.evidence_ids).to eq(%w[ev-1 ev-2])
      expect(first.tests.map(&:test_id)).to eq(%w[test-1 test-2])
      expect(first.tests.map(&:status)).to eq(%w[passed failed])
      expect(first.tests.first.passing_evidence_ids).to eq(%w[ev-1])
      expect(first.tests.last.failing_evidence_ids).to eq(%w[ev-2])

      second = mapping.check("req-2")
      expect(second.status).to eq("conformant")
      expect(second.evidence_ids).to eq(%w[ev-3])

      summary = mapping.summary
      expect(summary["conformant"]).to eq(1)
      expect(summary["nonconformant"]).to eq(1)
      expect(summary["unverified"]).to eq(1)

      codes = mapping.diagnostics.map(&:code)
      expect(codes).to include("mxg:conformance/requirement-untested")
      expect(codes).to include("mxg:conformance/requirement-nonconformant")
    end

    it "reports the compliance mapping deterministically" do
      first = described_class.new(model: mapping_model).evaluate
      second = described_class.new(model: mapping_model).evaluate
      expect(first.to_report).to eq(second.to_report)
    end

    it "traverses conformance links in both directions" do
      evaluator = described_class.new(model: mapping_model)

      from_requirement = evaluator.trace("req-1")
      expect(from_requirement).to be_found
      expect(from_requirement.requirement_ids).to eq(%w[req-1])
      expect(from_requirement.test_ids).to eq(%w[test-1 test-2])
      expect(from_requirement.evidence_ids).to eq(%w[ev-1 ev-2])
      expect(from_requirement.statement_ids).to eq(%w[s-req-1])

      from_evidence = evaluator.trace("ev-1")
      expect(from_evidence).to be_found
      expect(from_evidence.requirement_ids).to eq(%w[req-1])
      expect(from_evidence.test_ids).to eq(%w[test-1 test-2])
      expect(from_evidence.evidence_ids).to eq(%w[ev-1 ev-2])

      from_test = evaluator.trace("test-3")
      expect(from_test.requirement_ids).to eq(%w[req-2])
      expect(from_test.evidence_ids).to eq(%w[ev-3])

      unknown = evaluator.trace("missing")
      expect(unknown).not_to be_found
      expect(unknown.requirement_ids).to be_empty
    end

    it "reports structural conformance diagnostics" do
      broken = model(
        statements: [
          statement(id: "s-1", modality: "mandate", action: "x",
                    source_node: ""),
        ],
        requirements: [
          requirement(id: "r-1", statement_id: "s-1"),
          requirement(id: "r-2"),
        ],
        tests: [
          test_node(id: "t-1"),
          test_node(id: "t-orphan"),
        ],
        evidence: [
          evidence(id: "e-orphan", result: "pass"),
        ],
        links: [
          link(id: "l-1", type: "requirement-test", source: "r-1",
               target: "missing"),
          link(id: "l-2", type: "requirement-test", source: "r-1",
               target: "e-orphan"),
        ],
      )
      mapping = described_class.new(model: broken).evaluate

      expect(mapping).not_to be_valid
      codes = mapping.diagnostics.map(&:code)
      expect(codes).to include("mxg:conformance/invalid-modality")
      expect(codes).to include("mxg:conformance/statement-unsourced")
      expect(codes).to include("mxg:conformance/requirement-statement-missing")
      expect(codes).to include("mxg:conformance/link-target-missing")
      expect(codes).to include("mxg:conformance/invalid-link")
      expect(codes).to include("mxg:conformance/orphan-test")
      expect(codes).to include("mxg:conformance/orphan-evidence")
      expect(codes).to include("mxg:conformance/requirement-untested")
    end

    it "reports duplicate conformance ids" do
      duplicate = model(
        tests: [test_node(id: "duplicate"), test_node(id: "duplicate")],
      )
      mapping = described_class.new(model: duplicate).evaluate
      expect(mapping).not_to be_valid
      expect(mapping.diagnostics.map(&:code))
        .to include("mxg:conformance/duplicate-id")
    end

    it "reports an unverified test when its evidence is missing" do
      unverified = model(
        requirements: [
          requirement(
            id: "req-1",
            statement: obligation_statement,
          ),
        ],
        tests: [test_node(id: "test-1")],
        links: [
          link(id: "l-1", type: "requirement-test", source: "req-1",
               target: "test-1"),
        ],
      )
      mapping = described_class.new(model: unverified).evaluate
      expect(mapping).to be_valid
      expect(mapping.status_for("req-1")).to eq("unverified")
      expect(mapping.diagnostics.map(&:code))
        .to include("mxg:conformance/test-unverified")
    end
  end

  describe "checklist projection" do
    def projection_model
      model(
        classes: [
          conformance_class(id: "class-a", name: "Class A", level: "A"),
          conformance_class(id: "class-b", name: "Class B", level: "B"),
        ],
        requirements: [
          requirement(
            id: "req-1", address: "anchor:req-1",
            title: "Record alarm events",
            statement: obligation_statement,
          ),
          requirement(
            id: "req-2", address: "anchor:req-2",
            title: "Review limits",
            statement: statement(
              id: "s-req-2", modality: "recommendation", actor: "operator",
              action: "review", object: "the limits",
              condition: "quarterly", source_node: "anchor:req-2",
            ),
          ),
          requirement(
            id: "req-3", address: "anchor:req-3",
            title: "Override limits",
            statement: statement(
              id: "s-req-3", modality: "permission", actor: "operator",
              action: "override", object: "the limits",
              source_edge: "link:override",
            ),
          ),
        ],
        tests: [
          test_node(id: "test-1", title: "Audit alarm event"),
          test_node(id: "test-2", title: "Quarterly review"),
        ],
        evidence: [
          evidence(id: "ev-1", title: "Audit report", result: "pass"),
          evidence(id: "ev-2", title: "Review record", result: "pass"),
        ],
        links: [
          link(id: "l-class-1", type: "class-requirement", source: "class-a",
               target: "req-1"),
          link(id: "l-class-2", type: "class-requirement", source: "class-a",
               target: "req-2"),
          link(id: "l-1", type: "requirement-test", source: "req-1",
               target: "test-1"),
          link(id: "l-2", type: "requirement-test", source: "req-2",
               target: "test-2"),
          link(id: "l-3", type: "test-evidence", source: "test-1",
               target: "ev-1"),
          link(id: "l-4", type: "test-evidence", source: "test-2",
               target: "ev-2"),
        ],
      )
    end

    it "projects a checklist and navigator driven by the typed statements" do
      result = NextGraph::Projection::Claims::ChecklistProjection.call(
        model: projection_model, name: "S-4 conformance checklist",
      )

      expect(result).to be_valid
      expect(result.checklist.name).to eq("S-4 conformance checklist")
      expect(result.checklist.sections.map(&:class_id))
        .to eq(%w[class-a class-b])
      class_a = result.checklist.sections.first
      expect(class_a.name).to eq("Class A")
      expect(class_a.items.map(&:requirement_id)).to eq(%w[req-1 req-2])

      obligation = class_a.items.first
      expect(obligation.status).to eq("conformant")
      expect(obligation.modality).to eq("obligation")
      expect(obligation.keyword).to eq("shall")
      expect(obligation.norm).to eq("A-101")
      expect(obligation.wording)
        .to eq("operator shall record the event when the alarm is active")
      expect(obligation.source_node).to eq("anchor:req-1")
      expect(obligation.statement.id).to eq("s-req-1")
      expect(obligation.test_ids).to eq(%w[test-1])
      expect(obligation.evidence_ids).to eq(%w[ev-1])

      recommendation = class_a.items.last
      expect(recommendation.keyword).to eq("should")
      expect(recommendation.wording)
        .to eq("operator should review the limits when quarterly")

      permission = result.checklist.items.first
      expect(permission.requirement_id).to eq("req-3")
      expect(permission.keyword).to eq("may")
      expect(permission.source_edge).to eq("link:override")
      expect(permission.status).to eq("unverified")

      navigator = result.checklist.navigator
      class_entry = navigator.find { |entry| entry.id == "class-a" }
      expect(class_entry.kind).to eq("conformance-class")
      expect(class_entry.parent_id).to be_nil
      expect(class_entry.depth).to eq(0)
      expect(class_entry.status).to eq("conformant")

      requirement_entry = navigator.find do |entry|
        entry.kind == "requirement" && entry.id == "req-1"
      end
      expect(requirement_entry.parent_id).to eq("class-a")
      expect(requirement_entry.depth).to eq(1)
      expect(requirement_entry.statement_id).to eq("s-req-1")

      test_entry = navigator.find { |entry| entry.kind == "test" }
      expect(test_entry.id).to eq("test-1")
      expect(test_entry.parent_id).to eq("req-1")
      expect(test_entry.status).to eq("passed")

      evidence_entry = navigator.find { |entry| entry.kind == "evidence" }
      expect(evidence_entry.id).to eq("ev-1")
      expect(evidence_entry.parent_id).to eq("test-1")
      expect(evidence_entry.status).to eq("passed")

      unclassified = navigator.find do |entry|
        entry.kind == "requirement" && entry.id == "req-3"
      end
      expect(unclassified.parent_id).to be_nil
      expect(unclassified.depth).to eq(0)
      expect(unclassified.status).to eq("unverified")

      expect(result.checklist.to_hash).to be_a(Hash)
    end

    it "changes the projected wording when the normative statement changes" do
      base = projection_model
      permission_statement = obligation_statement.dup
      permission_statement.modality = "permission"
      changed_requirement = base.requirements.first
      changed_requirement.statement = permission_statement
      result = NextGraph::Projection::Claims::ChecklistProjection.call(
        model: base,
      )
      item = result.checklist.sections.first.items.first
      expect(item.keyword).to eq("may")
      expect(item.wording)
        .to eq("operator may record the event when the alarm is active")
    end
  end

  describe "graph node extraction" do
    def node_contract(id:, kind:, address:, title:, attributes:)
      NextGraph::NodeContract.new(
        id: id, kind: kind, family: "document", address: address,
        title: title, attributes: attributes,
      )
    end

    it "builds a conformance model from node contracts carrying claims" do
      nodes = [
        node_contract(
          id: "req-1", kind: "requirement", address: "anchor:req-1",
          title: "Record alarm events",
          attributes: {
            "statement" => {
              "id" => "s-req-1",
              "modality" => "shall",
              "actor" => "operator",
              "action" => "record",
              "object" => "the event",
              "condition" => "the alarm is active",
              "norm" => "A-101",
              "source_node" => "anchor:req-1",
            },
            "tests" => ["test-1"],
          },
        ),
        node_contract(
          id: "test-1", kind: "test", address: "anchor:test-1",
          title: "Audit alarm event",
          attributes: {
            "method" => "inspection",
            "evidence" => ["ev-1"],
          },
        ),
        node_contract(
          id: "ev-1", kind: "evidence", address: "anchor:ev-1",
          title: "Audit report",
          attributes: { "result" => "pass" },
        ),
      ]

      extracted =
        NextGraph::Projection::Claims::ConformanceModel.from_nodes(nodes)
      expect(extracted.requirements.map(&:id)).to eq(["req-1"])
      requirement = extracted.requirements.first
      expect(requirement.statement.id).to eq("s-req-1")
      expect(requirement.statement.modality).to eq("obligation")
      expect(requirement.statement.actor).to eq("operator")
      expect(extracted.tests.first.verification_method).to eq("inspection")
      expect(extracted.evidence.first.result).to eq("pass")
      expect(extracted.links.map(&:type))
        .to contain_exactly("requirement-test", "test-evidence")

      evaluator = described_class.new(nodes: nodes)
      mapping = evaluator.evaluate
      expect(mapping).to be_valid
      expect(mapping.status_for("req-1")).to eq("conformant")

      trace = evaluator.trace("req-1")
      expect(trace.test_ids).to eq(["test-1"])
      expect(trace.evidence_ids).to eq(["ev-1"])
      expect(trace.statement_ids).to eq(["s-req-1"])
    end
  end
end
