# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::Projection::AmendmentFold::Evaluate do
  def citation(**attributes)
    NextGraph::Projection::AmendmentFold::CircularLetterCitation.new(**attributes)
  end

  def change(**attributes)
    NextGraph::Projection::AmendmentFold::UpdateChange.new(**attributes)
  end

  def record(**attributes)
    NextGraph::Projection::AmendmentFold::UpdateRecord.new(**attributes)
  end

  def state_node(**attributes)
    NextGraph::Projection::AmendmentFold::StateNode.new(**attributes)
  end

  def amendment_state(**attributes)
    NextGraph::Projection::AmendmentFold::AmendmentState.new(**attributes)
  end

  def base_nodes
    [
      state_node(
        address: "anchor:a", id: "a", kind: "clause", title: "A v0",
        content_hash: "hash-a0", attributes: { "owner" => "ops" },
        variant: { "edition" => "4.10.0" },
      ),
      state_node(
        address: "anchor:b", id: "b", kind: "clause", title: "B v0",
        content_hash: "hash-b0", variant: { "edition" => "4.10.0" },
      ),
      state_node(
        address: "anchor:d", id: "d", kind: "clause", title: "D v0",
        content_hash: "hash-d0", variant: { "edition" => "4.10.0" },
      ),
    ]
  end

  def update_records
    [
      record(
        id: "r-1", address: "anchor:r-1", title: "Amendment 1",
        sequence: 1, effective_date: "2025-01-15",
        circular_letter: citation(
          identifier: "CL 2025/01", title: "Amendments to S-4",
          date: "2025-01-10", url: "https://example.test/cl-2025-01",
          citation: "IHO CL 2025/01",
        ),
        changes: [
          change(
            address: "anchor:a", action: "replace",
            title: "A v1", content_hash: "hash-a1",
            attributes: { "note" => "amended 1" },
          ),
          change(
            address: "anchor:c", action: "insert", id: "c", kind: "clause",
            title: "C v0", content_hash: "hash-c0",
            attributes: { "inserted_by" => "1" },
            variant: { "edition" => "4.10.0" },
          ),
        ],
        amends: ["anchor:b"],
      ),
      record(
        id: "r-2", address: "anchor:r-2", title: "Amendment 2",
        sequence: 2, effective_date: "2026-02-20",
        circular_letter: citation(
          identifier: "CL 2026/02", date: "2026-02-10",
        ),
        changes: [
          change(
            address: "anchor:a", action: "replace",
            title: "A v2", content_hash: "hash-a2",
          ),
          change(address: "anchor:b", action: "remove"),
        ],
        amends: ["anchor:d"],
      ),
    ]
  end

  def evaluate(through: nil, base: base_nodes, records: update_records,
               nodes: nil)
    described_class.call(
      base: base, records: records, nodes: nodes, through: through,
    )
  end

  describe "lutaml-model declarations" do
    it "round-trips update records, states, change packages and RoU artifacts" do
      record = NextGraph::Projection::AmendmentFold::UpdateRecord.from_hash(
        "id" => "r-1",
        "address" => "anchor:r-1",
        "title" => "Amendment 1",
        "sequence" => 1,
        "effective_date" => "2025-01-15",
        "circular_letter" => {
          "identifier" => "CL 2025/01",
          "title" => "Amendments to S-4",
          "date" => "2025-01-10",
          "url" => "https://example.test/cl-2025-01",
        },
        "changes" => [
          { "address" => "anchor:a", "action" => "replace",
            "title" => "A v1", "content_hash" => "hash-a1" },
        ],
        "amends" => ["anchor:b"],
      )
      expect(record.circular_letter.identifier).to eq("CL 2025/01")
      expect(record.changes.first.action).to eq("replace")
      expect(record.targets).to eq(["anchor:a", "anchor:b"])

      restored_record =
        NextGraph::Projection::AmendmentFold::UpdateRecord.from_hash(
          record.to_hash,
        )
      expect(restored_record.to_hash).to eq(record.to_hash)

      state = amendment_state(
        schema_version: "1", edition: "4.10.0", through: 1,
        nodes: [
          state_node(
            address: "anchor:a", id: "a", kind: "clause", title: "A v1",
            content_hash: "hash-a1",
          ),
        ],
      )
      restored_state =
        NextGraph::Projection::AmendmentFold::AmendmentState.from_hash(
          state.to_hash,
        )
      expect(restored_state.to_hash).to eq(state.to_hash)
      expect(restored_state.node("anchor:a").title).to eq("A v1")
    end
  end

  describe "amendment-state fold" do
    it "reconstructs the edition state at amendment 1" do
      result = evaluate(through: 1)
      expect(result).to be_valid
      expect(result.state.through).to eq(1)
      expect(result.state.edition).to eq("4.10.0")
      expect(result.state.addresses)
        .to eq(%w[anchor:a anchor:b anchor:c anchor:d])

      amended = result.state.node("anchor:a")
      expect(amended.title).to eq("A v1")
      expect(amended.content_hash).to eq("hash-a1")
      expect(amended.attributes)
        .to eq("owner" => "ops", "note" => "amended 1")
      expect(amended.applied_sequences).to eq([1])

      expect(result.state.node("anchor:b").applied_sequences).to eq([1])
      expect(result.state.node("anchor:d").applied_sequences).to be_empty
      inserted = result.state.node("anchor:c")
      expect(inserted.title).to eq("C v0")
      expect(inserted.applied_sequences).to eq([1])
      expect(result.records.map(&:sequence)).to eq([1])

      published = amendment_state(
        edition: "4.10.0", through: 1,
        nodes: [
          state_node(
            address: "anchor:a", id: "a", kind: "clause", title: "A v1",
            content_hash: "hash-a1",
            attributes: { "owner" => "ops", "note" => "amended 1" },
            variant: { "edition" => "4.10.0" },
          ),
          state_node(
            address: "anchor:b", id: "b", kind: "clause", title: "B v0",
            content_hash: "hash-b0", variant: { "edition" => "4.10.0" },
          ),
          state_node(
            address: "anchor:c", id: "c", kind: "clause", title: "C v0",
            content_hash: "hash-c0",
            attributes: { "inserted_by" => "1" },
            variant: { "edition" => "4.10.0" },
          ),
          state_node(
            address: "anchor:d", id: "d", kind: "clause", title: "D v0",
            content_hash: "hash-d0", variant: { "edition" => "4.10.0" },
          ),
        ],
      )
      expect(result.state.matches?(published)).to be(true)
      expect(result.state.state_digest).to eq(published.state_digest)
    end

    it "reconstructs the edition state at amendment 2" do
      result = evaluate(through: 2)
      expect(result).to be_valid
      expect(result.state.through).to eq(2)
      expect(result.state.addresses).to eq(%w[anchor:a anchor:c anchor:d])

      amended = result.state.node("anchor:a")
      expect(amended.title).to eq("A v2")
      expect(amended.content_hash).to eq("hash-a2")
      expect(amended.attributes)
        .to eq("owner" => "ops", "note" => "amended 1")
      expect(amended.applied_sequences).to eq([1, 2])
      expect(result.state.node("anchor:b")).to be_nil
      expect(result.state.node("anchor:d").applied_sequences).to eq([2])

      published = amendment_state(
        edition: "4.10.0", through: 2,
        nodes: [
          state_node(
            address: "anchor:a", id: "a", kind: "clause", title: "A v2",
            content_hash: "hash-a2",
            attributes: { "owner" => "ops", "note" => "amended 1" },
            variant: { "edition" => "4.10.0" },
          ),
          state_node(
            address: "anchor:c", id: "c", kind: "clause", title: "C v0",
            content_hash: "hash-c0",
            attributes: { "inserted_by" => "1" },
            variant: { "edition" => "4.10.0" },
          ),
          state_node(
            address: "anchor:d", id: "d", kind: "clause", title: "D v0",
            content_hash: "hash-d0", variant: { "edition" => "4.10.0" },
          ),
        ],
      )
      expect(result.state.matches?(published)).to be(true)
      expect(result.state.state_digest).to eq(published.state_digest)
    end

    it "reports an unknown amendment sequence" do
      result = evaluate(through: 9)
      expect(result).not_to be_valid
      expect(result.diagnostics.map(&:code))
        .to include("mxg:amendment/unknown-amendment")
    end

    it "reports duplicate record sequences" do
      duplicate = update_records.map do |item|
        item.sequence = 1
        item
      end
      result = evaluate(records: duplicate)
      expect(result).not_to be_valid
      expect(result.diagnostics.map(&:code))
        .to include("mxg:amendment/duplicate-sequence")
    end

    it "reports invalid update records" do
      invalid = record(
        id: "bad", sequence: 0, effective_date: "2025-13-40",
        amends: ["anchor:a"],
      )
      result = evaluate(records: [invalid])
      expect(result).not_to be_valid
      codes = result.diagnostics.map(&:code)
      expect(codes).to include("mxg:amendment/invalid-record")
      messages = result.diagnostics.map(&:message).join(" ")
      expect(messages).to include("sequence")
      expect(messages).to include("effective_date")
    end

    it "warns when an update record has no circular-letter citation" do
      no_letter = record(
        id: "r-no-letter", sequence: 1, effective_date: "2025-01-15",
        amends: ["anchor:a"],
      )
      result = evaluate(records: [no_letter], base: base_nodes)
      expect(result).to be_valid
      expect(result.diagnostics.map(&:code))
        .to include("mxg:amendment/circular-letter-missing")
      expect(result.state.node("anchor:a").applied_sequences).to eq([1])
    end

    it "reports missing targets and conflicting inserts" do
      missing_target = record(
        id: "r-missing", sequence: 1, effective_date: "2025-01-15",
        circular_letter: citation(identifier: "CL 1"),
        changes: [change(address: "anchor:zzz", action: "replace",
                         title: "Nope")],
      )
      result = evaluate(records: [missing_target])
      expect(result.diagnostics.map(&:code))
        .to include("mxg:amendment/target-missing")

      conflict = record(
        id: "r-conflict", sequence: 1, effective_date: "2025-01-15",
        circular_letter: citation(identifier: "CL 1"),
        changes: [change(address: "anchor:a", action: "insert",
                         title: "Duplicate")],
      )
      conflict_result = evaluate(records: [conflict])
      expect(conflict_result.diagnostics.map(&:code))
        .to include("mxg:amendment/conflict")
    end
  end

  describe "change package" do
    it "diffs the base edition against the folded state" do
      fold = evaluate(through: 2)
      result = NextGraph::Projection::AmendmentFold::ChangePackageDiff.call(
        from: fold.base_state, to: fold.state,
      )
      expect(result).to be_valid
      package = result.package
      expect(package.from_amendment).to be_nil
      expect(package.to_amendment).to eq(2)
      expect(package.changes.map(&:address))
        .to eq(%w[anchor:a anchor:b anchor:c])
      changes = package.changes.each_with_object({}) do |item, map|
        map[item.address] = item
      end
      expect(changes["anchor:a"].change).to eq("modified")
      expect(changes["anchor:a"].changed_fields)
        .to eq(%w[title content_hash attributes])
      expect(changes["anchor:a"].before.title).to eq("A v0")
      expect(changes["anchor:a"].after.title).to eq("A v2")
      expect(changes["anchor:b"].change).to eq("removed")
      expect(changes["anchor:c"].change).to eq("added")
      expect(package.summary).to eq(
        "added" => 1, "removed" => 1, "modified" => 1, "total" => 3,
      )
    end
  end

  describe "Records of Updates artifact" do
    def artifacts(through: 2, per_page: 1, identity: "S-100",
                  edition: "4.10.0")
      NextGraph::Projection::AmendmentFold::Artifacts.call(
        base: base_nodes, records: update_records, through: through,
        edition: edition, identity: identity, per_page: per_page,
      )
    end

    it "builds paginated RoU pages with identity-derived routes" do
      result = artifacts
      expect(result).to be_valid
      expect(result.state.through).to eq(2)
      rou = result.records_of_updates
      expect(rou.identity).to eq("S-100")
      expect(rou.edition).to eq("4.10.0")
      expect(rou.records.map(&:sequence)).to eq([1, 2])
      expect(rou.pagination.identity).to eq("S-100")
      expect(rou.pagination.per_page).to eq(1)
      expect(rou.pagination.page_count).to eq(2)
      expect(rou.pagination.paths).to eq(
        %w[records-of-updates/s-100/1.html records-of-updates/s-100/2.html],
      )
      expect(rou.pages.map(&:number)).to eq([1, 2])
      expect(rou.pages.first.path).to eq("records-of-updates/s-100/1.html")
      expect(rou.pages.first.next_path)
        .to eq("records-of-updates/s-100/2.html")
      expect(rou.pages.first.previous_path).to be_nil
      expect(rou.pages.first.entries.map(&:sequence)).to eq([1])
      expect(rou.pages.last.previous_path)
        .to eq("records-of-updates/s-100/1.html")
      expect(rou.pages.last.next_path).to be_nil
      expect(rou.pages.last.entries.map(&:sequence)).to eq([2])
      expect(rou.page(2).entries.first.id).to eq("r-2")
    end

    it "uses a single identity-derived route for one page" do
      result = artifacts(per_page: 25)
      rou = result.records_of_updates
      expect(rou.pages.size).to eq(1)
      expect(rou.pages.first.path)
        .to eq("records-of-updates/s-100.html")
      expect(rou.pagination.paths).to eq(["records-of-updates/s-100.html"])
      expect(rou.pages.first.entries.map(&:sequence)).to eq([1, 2])
    end

    it "derives the RoU route from the edition identity when no identity is given" do
      result = NextGraph::Projection::AmendmentFold::Artifacts.call(
        base: base_nodes, records: update_records, through: 2,
        edition: "4.10.0", per_page: 25,
      )
      expect(result).to be_valid
      expect(result.records_of_updates.identity).to eq("4.10.0")
      expect(result.records_of_updates.pages.first.path)
        .to eq("records-of-updates/4-10-0.html")
    end

    it "builds the change package as a derived artifact" do
      result = artifacts
      package = result.change_package
      expect(package.changes.map(&:change))
        .to eq(%w[modified removed added])
    end

    it "reports invalid pagination parameters" do
      result = artifacts(per_page: 0)
      expect(result).not_to be_valid
      expect(result.diagnostics.map(&:code))
        .to include("mxg:amendment/invalid-pagination")
    end

    it "builds an empty RoU artifact without records or identity" do
      result =
        NextGraph::Projection::AmendmentFold::RecordsOfUpdatesBuilder.call(
          records: [],
        )
      expect(result).to be_valid
      expect(result.artifact.records).to eq([])
      expect(result.artifact.pages).to eq([])
      expect(result.artifact.pagination.page_count).to eq(0)
      expect(result.artifact.identity)
        .to eq(NextGraph::Projection::AmendmentFold::DEFAULT_ROUTE_PREFIX)
    end

    it "folds an empty state without records when no identity is given" do
      result = NextGraph::Projection::AmendmentFold::Artifacts.call(
        base: [], records: [], identity: "", per_page: 25,
      )
      expect(result).to be_valid
      expect(result.state.nodes).to eq([])
      expect(result.records_of_updates.records).to eq([])
      expect(result.records_of_updates.pages).to eq([])
      expect(result.records_of_updates.identity)
        .to eq(NextGraph::Projection::AmendmentFold::DEFAULT_ROUTE_PREFIX)
    end

    it "is deterministic across repeated builds" do
      first = artifacts.to_report
      second = artifacts.to_report
      expect(first).to eq(second)
    end
  end

  describe "node extraction" do
    def node_contract(id:, kind:, address:, title:, attributes: {},
                      variants: {}, relations: [])
      NextGraph::NodeContract.new(
        id: id, kind: kind, family: "document", address: address,
        title: title, attributes: attributes, variants: variants,
        relations: relations,
      )
    end

    it "extracts base nodes and update records from node contracts" do
      base = node_contract(
        id: "a", kind: "clause", address: "anchor:a", title: "A v0",
        attributes: { "owner" => "ops", "anchor" => "a" },
        variants: { "edition" => "4.10.0" },
      )
      update = node_contract(
        id: "r-1", kind: "update-record", address: "anchor:r-1",
        title: "Amendment 1",
        attributes: {
          "sequence" => 1,
          "effective_date" => "2025-01-15",
          "circular_letter" => {
            "identifier" => "CL 2025/01",
            "date" => "2025-01-10",
          },
          "changes" => [
            {
              "address" => "anchor:a", "action" => "replace",
              "title" => "A v1", "content_hash" => "hash-a1",
            },
          ],
        },
        variants: { "edition" => "4.10.0" },
        relations: [
          NextGraph::NodeRelation.new(type: "derived-from", target_id: "b"),
        ],
      )
      target = node_contract(
        id: "b", kind: "clause", address: "anchor:b", title: "B v0",
        attributes: { "anchor" => "b" },
        variants: { "edition" => "4.10.0" },
      )

      result = described_class.call(
        nodes: [base, update, target], through: 1,
      )
      expect(result).to be_valid
      expect(result.state.node("anchor:a").title).to eq("A v1")
      expect(result.state.node("anchor:a").applied_sequences).to eq([1])
      expect(result.state.node("anchor:b").applied_sequences).to eq([1])
      expect(result.records.first.circular_letter.identifier)
        .to eq("CL 2025/01")
      expect(result.records.first.amends).to eq(["b"])
      expect(result.state.edition).to eq("4.10.0")
    end
  end

  describe "derive transform" do
    def entry(**attributes)
      attributes[:variant] ||= {}
      NextGraph::Projection::Entry.new(**attributes)
    end

    it "is registered as fold-amendment-state" do
      klass = NextGraph::Projection::Transforms.lookup("fold-amendment-state")
      expect(klass).to eq(NextGraph::Projection::AmendmentFold::Transform)
      expect(NextGraph::Projection::Transforms.names)
        .to include("fold-amendment-state")
    end

    it "folds entries at amendment N and rewrites them from the state" do
      base_a = entry(
        id: "a", kind: "clause", family: "document", address: "anchor:a",
        title: "A v0", variant: { "edition" => "4.10.0" },
        content_hash: "hash-a0", attributes: { "owner" => "ops" },
      )
      base_b = entry(
        id: "b", kind: "clause", family: "document", address: "anchor:b",
        title: "B v0", variant: { "edition" => "4.10.0" },
        content_hash: "hash-b0",
      )
      update_entry = entry(
        id: "r-1", kind: "update-record", family: "document",
        address: "anchor:r-1", title: "Amendment 1",
        attributes: {
          "sequence" => 1,
          "effective_date" => "2025-01-15",
          "circular_letter" => { "identifier" => "CL 2025/01" },
          "changes" => [
            {
              "address" => "anchor:a", "action" => "replace",
              "title" => "A v1", "content_hash" => "hash-a1",
            },
            {
              "address" => "anchor:c", "action" => "insert",
              "id" => "c", "kind" => "clause", "title" => "C v0",
              "content_hash" => "hash-c0",
            },
          ],
          "amends" => ["anchor:b"],
        },
      )
      entries = [base_a, base_b, update_entry]
      context = NextGraph::Projection::TransformContext.new(
        nodes: [], entries: entries,
      )
      transform = NextGraph::Projection::Transforms
                  .lookup("fold-amendment-state")
                  .new(parameters: { "through" => "1" })
      folded = transform.apply(entries, context)

      expect(folded.map(&:id)).to contain_exactly("a", "b", "c")
      amended = folded.find { |item| item.id == "a" }
      expect(amended.title).to eq("A v1")
      expect(amended.content_hash).to eq("hash-a1")
      expect(amended.derived["amendment_state"]["title"]).to eq("A v1")
      inserted = folded.find { |item| item.id == "c" }
      expect(inserted.title).to eq("C v0")
      untouched = folded.find { |item| item.id == "b" }
      expect(untouched.title).to eq("B v0")
    end
  end
end
