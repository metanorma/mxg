# frozen_string_literal: true

require "spec_helper"

RSpec.describe NextGraph::ChangeStream do
  def node(id:, kind: "clause", address: nil, edition: "2026",
           content_hash: nil, title: "Title", relations: [],
           aliases: [], attributes: {})
    NextGraph::NodeContract.new(
      id: id,
      kind: kind,
      family: "data",
      address: address || "anchor:#{id}",
      aliases: aliases,
      variants: edition.nil? ? {} : { "edition" => edition },
      title: title,
      content_hash: content_hash,
      attributes: attributes,
      relations: relations,
    )
  end

  def relation(type:, target_id:)
    NextGraph::NodeRelation.new(type: type, target_id: target_id)
  end

  def event(stream, node_id:, address: nil, change_type: "modified",
            edition: "2026", changed_fields: ["content_hash"],
            occurred_at: "2026-12-30T00:00:00Z")
    stream.append(
      described_class::Event.new(
        node_id: node_id,
        address: address || "anchor:#{node_id}",
        change_type: change_type,
        edition: edition,
        changed_fields: changed_fields,
        occurred_at: occurred_at,
      ),
    )
  end

  describe ".diff" do
    it "computes added, removed and modified events with changed fields" do
      before = [
        node(id: "a", title: "Old title", content_hash: "h1"),
        node(id: "b", title: "Removed", content_hash: "hb"),
      ]
      after = [
        node(id: "a", title: "New title", content_hash: "h2"),
        node(id: "c", title: "Added", content_hash: "hc"),
      ]

      diff = described_class.diff(
        before: before, after: after, edition: "2026",
        revision: "r2", occurred_at: "2026-12-30T01:02:03Z",
        source: "spec",
      )

      expect(diff.changed?).to eq(true)
      expect(diff.size).to eq(3)
      expect(diff.added.map(&:node_id)).to eq(["c"])
      expect(diff.removed.map(&:node_id)).to eq(["b"])
      expect(diff.modified.map(&:node_id)).to eq(["a"])

      modified = diff.events.find { |item| item.node_id == "a" }
      expect(modified.change_type).to eq("modified")
      expect(modified.changed_fields).to eq(%w[title content_hash])
      expect(modified.before_hash).to eq("h1")
      expect(modified.after_hash).to eq("h2")
      expect(modified.edition).to eq("2026")
      expect(modified.revision).to eq("r2")
      expect(modified.occurred_at).to eq("2026-12-30T01:02:03Z")
      expect(modified.source).to eq("spec")
      expect(modified.kind).to eq("clause")
      expect(modified.address).to eq("anchor:a")

      added = diff.events.find { |item| item.node_id == "c" }
      expect(added).to be_added
      expect(added.before_hash).to be_nil
      expect(added.after_hash).to eq("hc")
      expect(added.changed_fields).to eq([])

      removed = diff.events.find { |item| item.node_id == "b" }
      expect(removed).to be_removed
      expect(removed.before_hash).to eq("hb")
      expect(removed.after_hash).to be_nil

      report = diff.to_report
      expect(report["added"]).to eq(1)
      expect(report["removed"]).to eq(1)
      expect(report["modified"]).to eq(1)
    end

    it "returns an empty diff for identical node sets" do
      nodes = [node(id: "a", content_hash: "h1", title: "Same")]
      diff = described_class.diff(before: nodes, after: nodes)
      expect(diff.changed?).to eq(false)
      expect(diff.events).to be_empty
    end

    it "uses the node edition when no edition is given and hashes the contract when no content hash exists" do
      diff = described_class.diff(
        before: [node(id: "a", edition: "4.10.0", content_hash: nil, title: "Old")],
        after: [node(id: "a", edition: "4.10.0", content_hash: nil, title: "New")],
      )
      change = diff.events.first
      expect(change.edition).to eq("4.10.0")
      expect(change.before_hash).to eq(NextGraph::GraphCanonical.digest(node(id: "a", edition: "4.10.0", title: "Old").to_report))
      expect(change.before_hash).not_to eq(change.after_hash)
    end

    it "rejects duplicate node ids and non-NodeContract values" do
      duplicate = node(id: "a", content_hash: "h1")
      expect { described_class.diff(before: [duplicate, duplicate], after: []) }
        .to raise_error(ArgumentError, /duplicate node id/)
      expect { described_class.diff(before: ["a"], after: []) }
        .to raise_error(ArgumentError, /NodeContract/)
    end
  end

  describe "cursor, paging and persistence" do
    it "appends events with contiguous sequences and reads after a cursor in pages" do
      stream = described_class.new(stream_id: "s1")
      first = stream.append(described_class::Event.new(node_id: "a", change_type: "added"))
      second = stream.append(described_class::Event.new(node_id: "b", change_type: "modified"))
      third = stream.append(described_class::Event.new(node_id: "c", change_type: "removed"))
      expect([first.sequence, second.sequence, third.sequence]).to eq([1, 2, 3])
      expect(stream.size).to eq(3)
      expect(stream.cursor.position).to eq(3)

      page = stream.read_since(nil, limit: 2)
      expect(page.events.map(&:node_id)).to eq(%w[a b])
      expect(page.cursor.position).to eq(2)
      expect(page).to be_more

      rest = stream.read_since(page.cursor)
      expect(rest.events.map(&:node_id)).to eq(["c"])
      expect(rest.cursor.position).to eq(3)
      expect(rest.more?).to eq(false)

      empty = stream.read_since(stream.cursor)
      expect(empty.events).to be_empty
      expect(empty.cursor.position).to eq(3)

      start = stream.read_since(described_class::Cursor.start(stream_id: "s1"))
      expect(start.events.map(&:sequence)).to eq([1, 2, 3])
    end

    it "rejects out-of-order sequences and cursors from another stream" do
      stream = described_class.new(stream_id: "s1")
      event = described_class::Event.new(node_id: "a", sequence: 2)
      stream.append(event)
      expect { stream.append(described_class::Event.new(node_id: "b", sequence: 2)) }
        .to raise_error(ArgumentError, /must be greater/)

      other = described_class::Cursor.new(stream_id: "s2", position: 0)
      expect { stream.read_since(other) }
        .to raise_error(ArgumentError, /cursor belongs to stream/)
      expect { stream.append(Object.new) }
        .to raise_error(ArgumentError, /ChangeStream::Event/)
    end

    it "round-trips through its lutaml-model log" do
      stream = described_class.new(stream_id: "s1")
      stream.append_all(
        described_class.diff(
          before: [node(id: "a", title: "Old", content_hash: "h1")],
          after: [node(id: "a", title: "New", content_hash: "h2")],
          occurred_at: "2026-12-30T00:00:00Z",
        ).events,
      )
      log = stream.to_log
      restored_log = described_class::Log.from_hash(log.to_hash)
      restored = described_class.from_log(restored_log)
      expect(restored.stream_id).to eq("s1")
      expect(restored.events.size).to eq(1)
      expect(restored.events.first.changed_fields).to eq(%w[title content_hash])
      expect(restored.events.first.sequence).to eq(1)
      expect(restored.cursor.position).to eq(1)
      expect(log.schema_version).to eq("1")
    end
  end

  describe "impact analysis" do
    let(:nodes) do
      [
        node(id: "term-a", kind: "concept", content_hash: "t1", aliases: ["alt-term"],
             address: "anchor:term-a"),
        node(id: "clause-1", content_hash: "c1",
             relations: [relation(type: "cites", target_id: "term-a")]),
        node(id: "clause-2", content_hash: "c2",
             relations: [relation(type: "cites", target_id: "clause-1")]),
        node(id: "doc-d", kind: "document", content_hash: "d1",
             relations: [relation(type: "contains", target_id: "clause-1")]),
        node(id: "unrelated", content_hash: "u1"),
      ]
    end

    it "reports the reverse citation cone transitively" do
      analyzer = described_class::ImpactAnalyzer.new(nodes: nodes)
      impact = analyzer.reverse_cone("term-a")

      expect(impact.origin.id).to eq("term-a")
      expect(impact.size).to eq(3)
      expect(impact.ids).to contain_exactly("clause-1", "clause-2", "doc-d")
      expect(impact.direct.map(&:node).map(&:id)).to eq(["clause-1"])
      expect(impact.transitive.map(&:node).map(&:id)).to contain_exactly("clause-2", "doc-d")

      clause1 = impact.entries.find { |entry| entry.node.id == "clause-1" }
      expect(clause1.distance).to eq(1)
      expect(clause1.relation_type).to eq("cites")
      expect(clause1.via_node_id).to eq("term-a")
      expect(impact).to include("clause-2")

      with_self = analyzer.reverse_cone("term-a", include_self: true)
      expect(with_self.size).to eq(4)
      expect(with_self.entries.find { |entry| entry.node.id == "term-a" }.distance).to eq(0)

      # resolves by alias and by address
      expect(analyzer.reverse_cone("alt-term").ids).to contain_exactly("clause-1", "clause-2", "doc-d")
      expect(analyzer.reverse_cone("anchor:term-a").ids).to contain_exactly("clause-1", "clause-2", "doc-d")
    end

    it "filters the cone by relation types and reports the forward dependency cone" do
      analyzer = described_class::ImpactAnalyzer.new(nodes: nodes)
      cited_only = analyzer.reverse_cone("term-a", relation_types: ["cites"])
      expect(cited_only.ids).to contain_exactly("clause-1", "clause-2")

      forward = analyzer.forward_cone("clause-2")
      expect(forward.ids).to eq(%w[clause-1 term-a])
      expect(forward.direct.map(&:node).map(&:id)).to eq(["clause-1"])
      expect(forward.transitive.map(&:node).map(&:id)).to eq(["term-a"])

      missing = analyzer.reverse_cone("term-missing")
      expect(missing.origin).to be_nil
      expect(missing.empty?).to eq(true)
    end

    it "reports the reverse citation cone of a change event through the stream" do
      stream = described_class.new(stream_id: "s1")
      change = stream.append(
        described_class::Event.new(node_id: "term-a", address: "anchor:term-a",
                                   change_type: "modified", edition: "2026"),
      )
      impact = stream.impact_of(change, nodes: nodes)
      expect(impact.ids).to contain_exactly("clause-1", "clause-2", "doc-d")
      expect(stream.impact("clause-1", nodes: nodes).ids).to contain_exactly("clause-2", "doc-d")
    end
  end

  describe "subscriptions" do
    let(:nodes) do
      [
        node(id: "term-a", kind: "concept", content_hash: "t1", address: "anchor:term-a"),
        node(id: "clause-1", content_hash: "c1", address: "anchor:clause-1",
             relations: [relation(type: "cites", target_id: "term-a")]),
        node(id: "clause-2", content_hash: "c2", address: "anchor:clause-2",
             relations: [relation(type: "cites", target_id: "clause-1")]),
        node(id: "doc-d", kind: "document", content_hash: "d1", address: "anchor:doc-d",
             relations: [relation(type: "contains", target_id: "clause-1")]),
        node(id: "unrelated", content_hash: "u1", address: "anchor:unrelated"),
      ]
    end

    let(:stream) do
      stream = described_class.new(stream_id: "s1")
      event(stream, node_id: "term-a", address: "anchor:term-a")
      event(stream, node_id: "clause-1", address: "anchor:clause-1")
      event(stream, node_id: "clause-2", address: "anchor:clause-2")
      event(stream, node_id: "doc-d", address: "anchor:doc-d")
      event(stream, node_id: "unrelated", address: "anchor:unrelated")
      event(stream, node_id: "ghost", address: "anchor:ghost")
      stream
    end

    def subscription(id, reference, scope: "dependencies", node_id: nil, address: nil)
      described_class::Subscription.new(
        id: id, node_id: node_id || (address ? nil : reference),
        address: address, scope: scope,
      )
    end

    it "notifies subscriptions over the node, its dependencies and its dependents" do
      subscriptions = [
        subscription("sub-node", nil, node_id: "clause-1", scope: "node"),
        subscription("sub-deps", nil, node_id: "clause-2", scope: "dependencies"),
        subscription("sub-dependents", nil, address: "anchor:term-a", scope: "dependents"),
        subscription("sub-ghost", "ghost", scope: "node"),
      ]
      notifications = stream.notifications(subscriptions: subscriptions, nodes: nodes)
      by_id = notifications.each_with_object({}) { |note, map| map[note.subscription.id] = note }

      expect(by_id["sub-node"].events.map(&:node_id)).to eq(["clause-1"])
      expect(by_id["sub-deps"].events.map(&:node_id)).to eq(%w[term-a clause-1 clause-2])
      expect(by_id["sub-dependents"].events.map(&:node_id))
        .to eq(%w[term-a clause-1 clause-2 doc-d])
      expect(by_id["sub-ghost"].events.map(&:node_id)).to eq(["ghost"])
      expect(by_id["sub-deps"].cursor.position).to eq(3)
      expect(by_id["sub-deps"].to_report["subscription"]).to eq("sub-deps")
    end

    it "reads only events after the given cursor and keeps the cursor when nothing matches" do
      since = described_class::Cursor.new(stream_id: "s1", position: 4)
      notifications = stream.notifications(
        subscriptions: [
          subscription("sub-deps", "clause-2", scope: "dependencies"),
          subscription("sub-unrelated", "unrelated", scope: "node"),
        ],
        nodes: nodes, since: since,
      )
      expect(notifications.first.events).to be_empty
      expect(notifications.first.cursor.position).to eq(4)
      expect(notifications.last.events.map(&:node_id)).to eq(["unrelated"])
      expect(notifications.last.cursor.position).to eq(5)

      ghost = stream.notifications(
        subscriptions: [subscription("sub-ghost", "ghost", scope: "node")],
        nodes: nodes, since: since,
      )
      expect(ghost.first.events.map(&:node_id)).to eq(["ghost"])
      expect(ghost.first.cursor.position).to eq(6)

      empty = stream.notifications(
        subscriptions: [subscription("sub-term", "term-a", scope: "node")],
        nodes: nodes, since: described_class::Cursor.new(stream_id: "s1", position: 6),
      )
      expect(empty.first.events).to be_empty
      expect(empty.first.cursor.position).to eq(6)
    end

    it "validates subscription scope and types" do
      invalid = described_class::Subscription.new(id: "bad", node_id: "a", scope: "everywhere")
      expect { invalid.scope_value }.to raise_error(ArgumentError, /unknown subscription scope/)
      expect { stream.notifications(subscriptions: [Object.new], nodes: nodes) }
        .to raise_error(ArgumentError, /Subscription/)
    end
  end

  describe "#pin_report" do
    let(:nodes) do
      [
        node(id: "term-a", kind: "concept", content_hash: "t1", address: "anchor:term-a",
             edition: "2026"),
        node(id: "clause-1", content_hash: "c1", address: "anchor:clause-1",
             edition: "2026", relations: [relation(type: "cites", target_id: "term-a")]),
        node(id: "clause-2", content_hash: "h2", address: "anchor:clause-2",
             edition: "2026", relations: [relation(type: "cites", target_id: "clause-1")]),
        node(id: "unrelated", content_hash: "u1", address: "anchor:unrelated",
             edition: "2026"),
      ]
    end

    let(:stream) do
      stream = described_class.new(stream_id: "s1")
      event(stream, node_id: "clause-1", address: "anchor:clause-1", edition: "2026")
      event(stream, node_id: "term-a", address: "anchor:term-a", edition: "2026")
      event(stream, node_id: "clause-1", address: "anchor:clause-1", edition: "2025")
      event(stream, node_id: "unrelated", address: "anchor:unrelated", edition: "2026")
      event(stream, node_id: "clause-2", address: "anchor:clause-2", edition: "2026")
      stream
    end

    def pin(address: "anchor:clause-2", edition: "2026", content_hash: "h2")
      NextGraph::Projection::RevisionPin.from_hash(
        "address" => address, "edition" => edition, "content_hash" => content_hash,
      )
    end

    it "reports the affected changes of a current pinned statement" do
      report = stream.pin_report(pin: pin, nodes: nodes)
      expect(report).to be_current
      expect(report.node.id).to eq("clause-2")
      expect(report.stale?).to eq(false)
      expect(report.diagnostics).to be_empty
      expect(report.affected_changes.map(&:node_id))
        .to eq(%w[clause-1 term-a clause-2])
      expect(report.affected_changes.map(&:edition)).to eq(%w[2026 2026 2026])
      expect(report.to_report["status"]).to eq("current")
    end

    it "reports a stale pin when the node content or edition changed" do
      stale = stream.pin_report(pin: pin(content_hash: "old-hash"), nodes: nodes)
      expect(stale).to be_stale
      expect(stale.diagnostics.map(&:code)).to include("mxg:change/pin-stale")
      expect(stale.diagnostics.first).to be_warning

      edition = stream.pin_report(pin: pin(edition: "2025"), nodes: nodes)
      expect(edition).to be_stale
      expect(edition.diagnostics.map(&:code)).to include("mxg:change/pin-stale")
    end

    it "reports an unresolved pin and validates the pin type" do
      unresolved = stream.pin_report(pin: pin(address: "anchor:missing"), nodes: nodes)
      expect(unresolved).to be_unresolved
      expect(unresolved.affected_changes).to be_empty
      expect(unresolved.diagnostics.map(&:code)).to include("mxg:change/pin-unresolved")
      expect(unresolved.diagnostics.first).to be_error

      expect { stream.pin_report(pin: "anchor:clause-2", nodes: nodes) }
        .to raise_error(ArgumentError, /RevisionPin/)
    end
  end
end
