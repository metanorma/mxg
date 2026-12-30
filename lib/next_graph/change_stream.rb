# frozen_string_literal: true

require "json"
require "time"
require "lutaml/model"

module NextGraph
  # Node-level change streams and impact analysis (#53).
  #
  # A `ChangeStream` is an append-only sequence of typed `Event`s over node
  # identities: what changed (added / removed / modified and the changed
  # fields), when (occurred_at), in which edition/revision, and the node
  # digests before and after. `ChangeStream.diff` computes the events
  # between two node sets (NodeContract lists), and `Log` persists a stream.
  #
  # `ImpactAnalyzer` walks the node relations to report the reverse citation
  # cone of a change (every document / requirement / terminology node that
  # cites or contains it, transitively) or the forward dependency cone.
  # `Subscription` declares "notify me when anything affecting X changes";
  # `ChangeStream#notifications` matches subscriptions against the stream.
  # `ChangeStream#pin_report` reports the changes affecting a pinned
  # statement (`Projection::RevisionPin`) and whether the pin is stale.
  class ChangeStream
    SCHEMA_VERSION = "1"
    CHANGE_TYPES = %w[added removed modified].freeze

    # One change event on a node identity.
    class Event < Lutaml::Model::Serializable
      attribute :sequence, :integer
      attribute :node_id, :string
      attribute :kind, :string
      attribute :address, :string
      attribute :change_type, :string
      attribute :edition, :string
      attribute :revision, :string
      attribute :occurred_at, :string
      attribute :before_hash, :string
      attribute :after_hash, :string
      attribute :changed_fields, :string, collection: true
      attribute :source, :string

      key_value do
        map "sequence", to: :sequence
        map "node_id", to: :node_id
        map "kind", to: :kind
        map "address", to: :address
        map "change_type", to: :change_type
        map "edition", to: :edition
        map "revision", to: :revision
        map "occurred_at", to: :occurred_at
        map "before_hash", to: :before_hash
        map "after_hash", to: :after_hash
        map "changed_fields", to: :changed_fields
        map "source", to: :source
      end

      def added?
        change_type.to_s == "added"
      end

      def removed?
        change_type.to_s == "removed"
      end

      def modified?
        change_type.to_s == "modified"
      end

      # the node identity this event refers to
      def identity
        node_id.to_s.empty? ? address.to_s : node_id.to_s
      end

      def to_report
        {
          "sequence" => sequence,
          "node_id" => node_id,
          "kind" => kind,
          "address" => address,
          "change_type" => change_type,
          "edition" => edition,
          "revision" => revision,
          "occurred_at" => occurred_at,
          "before_hash" => before_hash,
          "after_hash" => after_hash,
          "changed_fields" => Array(changed_fields),
          "source" => source,
        }.compact
      end
    end

    # The stream cursor: the last event sequence seen in a stream.
    class Cursor < Lutaml::Model::Serializable
      attribute :stream_id, :string
      attribute :position, :integer

      key_value do
        map "stream_id", to: :stream_id
        map "position", to: :position
      end

      def self.start(stream_id: nil)
        new(stream_id: stream_id.to_s, position: 0)
      end

      def to_report
        { "stream_id" => stream_id, "position" => position }
      end
    end

    # A persistent stream log: the stream id and its ordered events.
    class Log < Lutaml::Model::Serializable
      attribute :schema_version, :string
      attribute :stream_id, :string
      attribute :events, Event, collection: true

      key_value do
        map "schema_version", to: :schema_version
        map "stream_id", to: :stream_id
        map "events", to: :events
      end
    end

    # The result of a diff between two node sets: the change events and
    # their partitioning into added / removed / modified.
    class Diff
      attr_reader :events, :added, :removed, :modified

      def initialize(events: [])
        @events = Array(events)
        @added = @events.select(&:added?)
        @removed = @events.select(&:removed?)
        @modified = @events.select(&:modified?)
      end

      def changed?
        events.any?
      end

      def empty?
        events.empty?
      end

      def size
        events.size
      end

      def to_report
        {
          "changed" => changed?,
          "added" => added.size,
          "removed" => removed.size,
          "modified" => modified.size,
          "events" => events.map(&:to_report),
        }
      end
    end

    # The result of reading events after a cursor: the events, the new
    # cursor and whether more events remain after the page.
    class ReadResult
      attr_reader :events, :cursor, :more

      def initialize(events:, cursor:, more:)
        @events = Array(events)
        @cursor = cursor
        @more = more == true
      end

      def more?
        @more
      end

      def empty?
        events.empty?
      end

      def to_report
        {
          "events" => events.map(&:to_report),
          "cursor" => cursor&.to_report,
          "more" => more?,
        }
      end
    end

    # One node reached by an impact cone: the node, its distance from the
    # origin, the node it was reached through and the relation type.
    class ImpactEntry
      attr_reader :node, :distance, :via_node_id, :relation_type

      def initialize(node:, distance:, via_node_id: nil, relation_type: nil)
        @node = node
        @distance = distance.to_i
        @via_node_id = via_node_id
        @relation_type = relation_type
      end

      def direct?
        distance == 1
      end

      def transitive?
        distance > 1
      end

      def to_report
        {
          "node_id" => node.id.to_s,
          "address" => node.address.to_s,
          "kind" => node.kind.to_s,
          "distance" => distance,
          "via" => via_node_id,
          "relation" => relation_type,
        }.compact
      end
    end

    # The impact cone of a node: the origin node (when resolved) and the
    # reached nodes with their distances.
    class Impact
      attr_reader :origin, :reference, :entries

      def initialize(origin:, reference:, entries: [])
        @origin = origin
        @reference = reference.to_s
        @entries = Array(entries)
      end

      def nodes
        entries.map(&:node)
      end

      def ids
        entries.map { |entry| entry.node.id.to_s }
      end

      def direct
        entries.select(&:direct?)
      end

      def transitive
        entries.select(&:transitive?)
      end

      def empty?
        entries.empty?
      end

      def size
        entries.size
      end

      def include?(item)
        key = item.is_a?(NodeContract) ? item.id.to_s : item.to_s
        entries.any? do |entry|
          entry.node.id.to_s == key || entry.node.address.to_s == key
        end
      end

      def to_report
        {
          "origin" => origin&.id.to_s,
          "address" => origin&.address.to_s,
          "reference" => reference,
          "count" => size,
          "entries" => entries.map(&:to_report),
        }.compact
      end
    end

    # Resolves the impact cones over NodeContract relations: the reverse
    # citation cone (nodes that cite / resolve / reference / contain the
    # origin, transitively) and the forward dependency cone (nodes the
    # origin points at, transitively).
    class ImpactAnalyzer
      class AdjacencyEdge
        attr_reader :node, :relation_type, :target_id

        def initialize(node:, relation_type:, target_id:)
          @node = node
          @relation_type = relation_type
          @target_id = target_id
        end
      end

      attr_reader :nodes, :relation_types

      def initialize(nodes: [], relation_types: nil)
        @nodes = Array(nodes)
        @relation_types = normalize_relation_types(relation_types)
      end

      # resolve a node by id, address or alias
      def resolve_node(reference)
        ref = reference.to_s
        return nil if ref.empty?

        @nodes.find do |node|
          node.id.to_s == ref || node.address.to_s == ref ||
            Array(node.aliases).map(&:to_s).include?(ref)
        end
      end

      # the closure of nodes that (transitively) point at `reference`
      def reverse_cone(reference, include_self: false, relation_types: nil)
        origin = resolve_node(reference)
        return Impact.new(origin: nil, reference: reference) unless origin

        walk_cone(origin, reference, adjacency(reverse: true, relation_types: relation_types),
                  include_self: include_self, reverse: true)
      end

      # the closure of nodes that `reference` (transitively) points at
      def forward_cone(reference, include_self: false, relation_types: nil)
        origin = resolve_node(reference)
        return Impact.new(origin: nil, reference: reference) unless origin

        walk_cone(origin, reference, adjacency(reverse: false, relation_types: relation_types),
                  include_self: include_self, reverse: false)
      end

      private

      def normalize_relation_types(relation_types)
        Array(relation_types).map(&:to_s).reject(&:empty?)
      end

      # adjacency keyed by node id: for reverse cones, target node -> edges
      # naming the source node; for forward cones, source node -> edges
      # naming the target node
      def adjacency(reverse:, relation_types: nil)
        allowed = relation_types.nil? ? relation_types : normalize_relation_types(relation_types)
        allowed = @relation_types if allowed.nil? || allowed.empty?
        allowed = allowed.empty? ? nil : allowed

        index = {}
        @nodes.each do |node|
          keys = [node.id.to_s, node.address.to_s] + Array(node.aliases).map(&:to_s)
          keys.each { |key| index[key] = node unless key.empty? }
        end

        map = {}
        @nodes.each do |node|
          Array(node.relations).each do |relation|
            type = relation.type.to_s
            next if allowed && !allowed.include?(type)

            target = index[relation.target_id.to_s]
            next unless target

            if reverse
              (map[target.id.to_s] ||= []) << AdjacencyEdge.new(
                node: node, relation_type: type, target_id: relation.target_id.to_s,
              )
            else
              (map[node.id.to_s] ||= []) << AdjacencyEdge.new(
                node: target, relation_type: type, target_id: relation.target_id.to_s,
              )
            end
          end
        end
        map
      end

      def walk_cone(origin, reference, adjacency, include_self:, reverse:)
        entries = []
        visited = { origin.id.to_s => true }
        if include_self
          entries << ImpactEntry.new(node: origin, distance: 0)
        end
        queue = [[origin, 0]]
        until queue.empty?
          current, distance = queue.shift
          Array(adjacency[current.id.to_s]).each do |edge|
            next if visited[edge.node.id.to_s]

            visited[edge.node.id.to_s] = true
            entries << ImpactEntry.new(
              node: edge.node,
              distance: distance + 1,
              via_node_id: current.id.to_s,
              relation_type: edge.relation_type,
            )
            queue << [edge.node, distance + 1]
          end
        end
        Impact.new(origin: origin, reference: reference, entries: entries)
      end
    end

    # A change subscription: watch a node and notify when anything that
    # affects it changes. Scopes:
    #   node          — only the node itself
    #   dependencies  — the node and everything it points at (default;
    #                   changes to a dependency affect the node)
    #   dependents    — the node and everything that points at it
    class Subscription < Lutaml::Model::Serializable
      SCOPES = %w[node dependencies dependents].freeze

      attribute :id, :string
      attribute :node_id, :string
      attribute :address, :string
      attribute :scope, :string
      attribute :relation_types, :string, collection: true
      attribute :created_at, :string

      key_value do
        map "id", to: :id
        map "node_id", to: :node_id
        map "address", to: :address
        map "scope", to: :scope
        map "relation_types", to: :relation_types
        map "created_at", to: :created_at
      end

      def reference
        node_id.to_s.empty? ? address.to_s : node_id.to_s
      end

      def scope_value
        value = scope.to_s
        return "dependencies" if value.empty?

        unless SCOPES.include?(value)
          raise ArgumentError, "unknown subscription scope #{value.inspect}"
        end

        value
      end
    end

    # One notification: the subscription, the matching events and the
    # cursor position after the last matched event.
    class Notification
      attr_reader :subscription, :events, :cursor, :watched

      def initialize(subscription:, events:, cursor:, watched: [])
        @subscription = subscription
        @events = Array(events)
        @cursor = cursor
        @watched = Array(watched).map(&:to_s)
      end

      def empty?
        events.empty?
      end

      def to_report
        {
          "subscription" => subscription.id,
          "scope" => subscription.scope_value,
          "cursor" => cursor&.to_report,
          "events" => events.map(&:to_report),
        }
      end
    end

    # The report of the changes affecting a pinned statement: the pin, the
    # pinned node (when resolved), the status (:current / :stale /
    # :unresolved), the affected events and typed diagnostics.
    class PinReport
      attr_reader :pin, :node, :status, :events, :diagnostics

      def initialize(pin:, node:, status:, events: [], diagnostics: [])
        @pin = pin
        @node = node
        @status = status
        @events = Array(events)
        @diagnostics = Array(diagnostics)
      end

      def current?
        status == :current
      end

      def stale?
        status == :stale
      end

      def unresolved?
        status == :unresolved
      end

      def affected_changes
        events
      end

      def to_report
        {
          "status" => status.to_s,
          "pin" => pin.is_a?(Lutaml::Model::Serializable) ? pin.to_hash : nil,
          "node" => node&.id.to_s,
          "event_count" => events.size,
          "events" => events.map(&:to_report),
          "diagnostics" => diagnostics.map do |diagnostic|
            {
              "severity" => diagnostic.severity,
              "code" => diagnostic.code,
              "message" => diagnostic.message,
            }
          end,
        }
      end
    end

    attr_reader :stream_id, :events

    def initialize(stream_id: nil, events: [])
      @stream_id = stream_id.to_s
      @events = []
      Array(events).each { |event| append(event) }
    end

    # Append one event, assigning its sequence when unset; sequences are
    # strictly increasing (contiguous for newly appended events).
    def append(event)
      unless event.is_a?(Event)
        raise ArgumentError,
              "change stream events must be ChangeStream::Event, got #{event.class}"
      end

      last_sequence = @events.empty? ? 0 : @events.last.sequence.to_i
      if event.sequence.nil?
        event.sequence = last_sequence + 1
      elsif event.sequence.to_i <= last_sequence
        raise ArgumentError,
              "change event sequence #{event.sequence} must be greater than #{last_sequence}"
      end
      @events << event
      event
    end

    def append_all(events)
      Array(events).map { |event| append(event) }
    end

    def size
      @events.size
    end

    def empty?
      @events.empty?
    end

    def each(&block)
      @events.each(&block)
    end

    # the cursor at the end of the stream
    def cursor
      position = @events.empty? ? 0 : @events.last.sequence.to_i
      Cursor.new(stream_id: stream_id, position: position)
    end

    # the events after a cursor, optionally paged
    def read_since(cursor = nil, limit: nil)
      position = 0
      if cursor
        unless cursor.is_a?(Cursor)
          raise ArgumentError,
                "cursor must be a ChangeStream::Cursor, got #{cursor.class}"
        end
        if !cursor.stream_id.to_s.empty? && !stream_id.empty? &&
            cursor.stream_id.to_s != stream_id
          raise ArgumentError,
                "cursor belongs to stream #{cursor.stream_id.inspect}, not #{stream_id.inspect}"
        end
        position = cursor.position.to_i
      end

      matching = @events.select { |event| event.sequence.to_i > position }
      selected = limit ? matching.first(limit) : matching
      more = matching.size > selected.size
      next_position = selected.empty? ? position : selected.last.sequence.to_i
      ReadResult.new(
        events: selected,
        cursor: Cursor.new(stream_id: stream_id, position: next_position),
        more: more,
      )
    end

    # the changes affecting subscriptions: for each subscription, the
    # pending events on its watched node(s)
    def notifications(subscriptions:, nodes:, since: nil)
      position = 0
      if since
        unless since.is_a?(Cursor)
          raise ArgumentError, "since must be a ChangeStream::Cursor, got #{since.class}"
        end
        position = since.position.to_i
      end
      pending = @events.select { |event| event.sequence.to_i > position }
      analyzer = ImpactAnalyzer.new(nodes: nodes)
      Array(subscriptions).map do |subscription|
        unless subscription.is_a?(Subscription)
          raise ArgumentError,
                "subscriptions must be ChangeStream::Subscription, got #{subscription.class}"
        end

        watched = watched_identities(subscription, analyzer)
        matched = pending.select do |event|
          watched.include?(event.node_id.to_s) ||
            watched.include?(event.address.to_s)
        end
        next_position = matched.empty? ? position : matched.last.sequence.to_i
        Notification.new(
          subscription: subscription,
          events: matched,
          cursor: Cursor.new(stream_id: stream_id, position: next_position),
          watched: watched,
        )
      end
    end

    # the reverse citation cone of a node over the given node set
    def impact(reference, nodes:, relation_types: nil)
      ImpactAnalyzer.new(nodes: nodes, relation_types: relation_types)
                     .reverse_cone(reference)
    end

    # the reverse citation cone of the node a change event refers to
    def impact_of(event, nodes:, relation_types: nil)
      unless event.is_a?(Event)
        raise ArgumentError, "event must be a ChangeStream::Event, got #{event.class}"
      end

      impact(event.identity, nodes: nodes, relation_types: relation_types)
    end

    # the changes affecting a pinned statement and whether the pin is
    # stale: events on the pinned node or on any node it depends on,
    # restricted to the pin's edition when the events name one. Formula and
    # vocabulary pins resolve their typed identity through the shared
    # RevisionPinResolver against the payloads the nodes carry.
    def pin_report(pin:, nodes:)
      unless pin.is_a?(Projection::RevisionPin)
        raise ArgumentError,
              "pin must be a Projection::RevisionPin, got #{pin.class}"
      end

      return typed_pin_report(pin, nodes) if pin.formula || pin.vocabulary

      analyzer = ImpactAnalyzer.new(nodes: nodes)
      node = analyzer.resolve_node(pin.address)
      diagnostics = []

      if node
        cone = analyzer.forward_cone(pin.address, include_self: true)
        watched = [node.id.to_s, node.address.to_s]
        cone.entries.each do |entry|
          watched << entry.node.id.to_s
          watched << entry.node.address.to_s
        end
        affected = @events.select do |event|
          (watched.include?(event.node_id.to_s) ||
            watched.include?(event.address.to_s)) &&
            edition_compatible?(event, pin.edition)
        end
        status = pin_stale?(pin, node) ? :stale : :current
        if status == :stale
          diagnostics << GraphDiagnostic.warning(
            "pinned statement #{pin.address.inspect} is stale: the node changed since the pin",
            code: "mxg:change/pin-stale",
            channel: "change",
            params: {
              "address" => pin.address.to_s,
              "edition" => pin.edition.to_s,
              "content_hash" => pin.content_hash.to_s,
            },
            remediation: "re-verify the statement and update the revision pin",
          )
        end
        PinReport.new(pin: pin, node: node, status: status, events: affected,
                      diagnostics: diagnostics)
      else
        diagnostics << GraphDiagnostic.error(
          "pinned statement #{pin.address.inspect} does not resolve to a node",
          code: "mxg:change/pin-unresolved",
          channel: "change",
          remediation: "check the pinned node address or rebuild the node graph",
        )
        PinReport.new(pin: pin, node: nil, status: :unresolved, events: [],
                      diagnostics: diagnostics)
      end
    end

    # the persistent log of this stream
    def to_log
      Log.new(
        schema_version: SCHEMA_VERSION,
        stream_id: stream_id,
        events: events,
      )
    end

    def self.from_log(log)
      new(stream_id: log.stream_id, events: log.events)
    end

    # Diff two node sets (NodeContract lists) into typed change events:
    # added nodes, removed nodes, and modified nodes with the changed
    # fields. Events carry the edition/revision of the change and the node
    # digest before/after (the content hash when the node has one, else
    # the canonical digest of the node contract).
    def self.diff(before:, after:, edition: nil, revision: nil,
                  occurred_at: nil, source: "diff")
      before_nodes = index_nodes(before)
      after_nodes = index_nodes(after)
      timestamp = occurred_at.is_a?(Time) ? occurred_at.utc.iso8601 : occurred_at
      timestamp ||= Time.now.utc.iso8601

      keys = (before_nodes.keys | after_nodes.keys).sort
      events = keys.filter_map do |key|
        old_node = before_nodes[key]
        new_node = after_nodes[key]
        next if old_node && new_node && changed_fields(old_node, new_node).empty?

        node = new_node || old_node
        changed = old_node && new_node ? changed_fields(old_node, new_node) : []
        change_type = if old_node.nil? then "added"
                      elsif new_node.nil? then "removed"
                      else "modified"
                      end
        change_edition = edition || node.variant("edition")
        Event.new(
          node_id: node.id.to_s,
          kind: node.kind.to_s,
          address: node.address.to_s,
          change_type: change_type,
          edition: change_edition.to_s.empty? ? nil : change_edition.to_s,
          revision: revision,
          occurred_at: timestamp,
          before_hash: old_node ? node_digest(old_node) : nil,
          after_hash: new_node ? node_digest(new_node) : nil,
          changed_fields: changed,
          source: source,
        )
      end
      Diff.new(events: events)
    end

    # the digest a change event records for a node: the node's content
    # hash when present, else the canonical digest of its contract
    def self.node_digest(node)
      hash = node.content_hash.to_s
      return hash unless hash.empty?

      GraphCanonical.digest(node.to_report)
    end

    # the fields of a node that differ between two versions
    def self.changed_fields(before, after)
      fields = []
      fields << "kind" if before.kind.to_s != after.kind.to_s
      fields << "family" if before.family&.name.to_s != after.family&.name.to_s
      fields << "address" if before.address.to_s != after.address.to_s
      fields << "title" if before.title.to_s != after.title.to_s
      fields << "content_hash" if before.content_hash.to_s != after.content_hash.to_s
      fields << "edition" if before.variant("edition") != after.variant("edition")
      unless GraphCanonical.digest(before.variants) == GraphCanonical.digest(after.variants)
        fields << "variants"
      end
      fields << "aliases" if Array(before.aliases) != Array(after.aliases)
      unless GraphCanonical.digest(before.attributes) == GraphCanonical.digest(after.attributes)
        fields << "attributes"
      end
      unless relation_reports(before) == relation_reports(after)
        fields << "relations"
      end
      fields
    end

    def self.relation_reports(node)
      Array(node.relations).map(&:to_report)
    end

    def self.index_nodes(nodes)
      Array(nodes).each_with_object({}) do |node, map|
        unless node.is_a?(NodeContract)
          raise ArgumentError,
                "change diffs are over NodeContract nodes, got #{node.class}"
        end

        key = node.id.to_s
        if map.key?(key)
          raise ArgumentError, "duplicate node id #{key.inspect} in change diff"
        end

        map[key] = node
      end
    end

    private

    def watched_identities(subscription, analyzer)
      node = analyzer.resolve_node(subscription.reference)
      identities = [subscription.reference]
      if node
        identities << node.id.to_s
        identities << node.address.to_s
      end

      impact = case subscription.scope_value
               when "node"
                 nil
               when "dependencies"
                 analyzer.forward_cone(
                   subscription.reference, include_self: true,
                   relation_types: subscription.relation_types,
                 )
               when "dependents"
                 analyzer.reverse_cone(
                   subscription.reference, include_self: true,
                   relation_types: subscription.relation_types,
                 )
               end
      impact&.entries&.each do |entry|
        identities << entry.node.id.to_s
        identities << entry.node.address.to_s
      end
      identities.uniq
    end

    def edition_compatible?(event, edition)
      pinned = edition.to_s
      return true if pinned.empty?

      event_edition = event.edition.to_s
      event_edition.empty? || event_edition == pinned
    end

    # resolve a formula / vocabulary pin through the shared
    # RevisionPinResolver — the same resolution the projection evaluator and
    # the agent apply — and report the node carrying the typed target: the
    # pin is current when the typed target resolves, stale when the target
    # changed since the pin (content hash, edition or typed identity) and
    # unresolved when no node carries the target
    def typed_pin_report(pin, nodes)
      node_list = Array(nodes)
      resolution = Projection::RevisionPinResolver.new(nodes: node_list)
                                            .resolve(pin)
      node = typed_pin_node(resolution.node)
      status =
        case resolution.status
        when :resolved then :current
        when :unresolved then :unresolved
        else :stale
        end
      PinReport.new(
        pin: pin, node: node, status: status,
        events: node ? typed_pin_events(pin, node, node_list) : [],
        diagnostics: pin_diagnostics(pin, node, status,
                                     resolution: resolution.status.to_s),
      )
    end

    # the node contract behind a resolved typed target (a Projection::Node
    # wrapper, a NodeContract, or the typed payload itself)
    def typed_pin_node(resolved)
      return nil if resolved.nil?
      return resolved.contract if resolved.is_a?(Projection::Node)

      resolved
    end

    # the events on the resolved node and on the nodes it points at,
    # restricted to the pin's edition
    def typed_pin_events(pin, node, nodes)
      watched = [node.id.to_s, node.address.to_s]
      ImpactAnalyzer.new(nodes: nodes)
                     .forward_cone(node.id.to_s, include_self: true)
                     .entries.each do |entry|
        watched << entry.node.id.to_s
        watched << entry.node.address.to_s
      end
      @events.select do |event|
        (watched.include?(event.node_id.to_s) ||
          watched.include?(event.address.to_s)) &&
          edition_compatible?(event, pin.edition)
      end
    end

    # the change-channel diagnostics of a pin report: a stale pin is a
    # warning, an unresolved pin an error
    def pin_diagnostics(pin, node, status, resolution: nil)
      if status == :unresolved
        [GraphDiagnostic.error(
          "pinned statement #{pin.address.inspect} does not resolve to a node",
          code: "mxg:change/pin-unresolved",
          channel: "change",
          remediation: "check the pinned node address or rebuild the node graph",
        )]
      elsif status == :stale
        [GraphDiagnostic.warning(
          "pinned statement #{pin.address.inspect} is stale: the node changed since the pin",
          code: "mxg:change/pin-stale",
          channel: "change",
          params: {
            "address" => pin.address.to_s,
            "edition" => pin.edition.to_s,
            "content_hash" => pin.content_hash.to_s,
            "kind" => pin.kind.to_s,
            "node" => node&.id.to_s,
            "resolution" => resolution,
          }.compact,
          remediation: "re-verify the statement and update the revision pin",
        )]
      else
        []
      end
    end

    def pin_stale?(pin, node)
      pinned_edition = pin.edition.to_s
      if !pinned_edition.empty? && node.variant("edition") != pinned_edition
        return true
      end

      pinned_hash = pin.content_hash.to_s
      if !pinned_hash.empty? && node.content_hash.to_s != pinned_hash
        return true
      end

      false
    end
  end
end
