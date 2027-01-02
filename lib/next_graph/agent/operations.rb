# frozen_string_literal: true

module NextGraph
  module Agent
    # The projection view of a graph snapshot: the rebuilt collection graph
    # (so RevisionPinResolver, Projection::Query and Projection::Evaluator
    # read the same model graph the CLI and the projection pipeline use),
    # the wrapped Projection::Node list, the snapshot record index and the
    # diagnostics of nodes whose kind has no registered node family.
    class NodeSet
      attr_reader :snapshot, :graph, :nodes, :diagnostics

      def initialize(snapshot)
        @snapshot = snapshot
        @graph = snapshot.to_collection_graph
        @records = {}
        Array(snapshot.nodes).each { |record| @records[record.id.to_s] = record }
        @diagnostics = []
        @nodes = []
        raw_nodes = Array(@graph.nodes)
        raw_nodes.each_with_index do |raw, index|
          begin
            @nodes << Projection::Node.new(raw, graph: @graph)
          rescue GraphResolutionError, ArgumentError => e
            record = Array(snapshot.nodes)[index]
            @diagnostics << GraphDiagnostic.error(
              "node cannot join the projection: #{e.message}",
              code: "mxg:projection/unknown-node-family",
              params: { "node" => record&.address || raw.id.to_s },
              channel: "projection",
            )
          end
        end
        @by_id = @nodes.each_with_object({}) { |node, map| map[node.id] = node }
      end

      def view(node)
        NodeView.from_node(node, records: @records, nodes: @by_id)
      end

      def view_for_record(record)
        node = @by_id[record.id.to_s]
        return view(node) if node

        NodeView.from_record(record)
      end
    end

    # Shared response and diagnostic plumbing of the agent operations.
    module OperationSupport
      private

      def build_response(status:, nodes: [], changes: [], output_model: nil,
                         formula: nil, pin: nil, diagnostics: [])
        Response.build(
          operation: self.class::OPERATION,
          status: status,
          nodes: nodes,
          changes: changes,
          output_model: output_model,
          formula: formula,
          pin: pin,
          diagnostics: Array(diagnostics).map do |diagnostic|
            DiagnosticRecord.from_diagnostic(diagnostic)
          end,
        )
      end

      def agent_error(message, code: "mxg:agent/invalid-request",
                      params: nil, remediation: nil)
        GraphDiagnostic.error(message, code: code, params: params,
                              remediation: remediation, channel: "agent")
      end

      def projection_error(message, code:, params: nil, remediation: nil)
        GraphDiagnostic.error(message, code: code, params: params,
                              remediation: remediation, channel: "projection")
      end

      def records_index(snapshot)
        Array(snapshot.nodes).each_with_object({}) do |record, map|
          map[record.id.to_s] = record
        end
      end
    end

    # resolve — resolve a node in the snapshot by address, id or alias, or
    # resolve a revision pin (address + edition + optional content hash)
    # through the shared RevisionPinResolver. Reports resolved / ambiguous /
    # unresolved / edition-mismatch / stale with typed diagnostics.
    class ResolveOperation
      include OperationSupport

      OPERATION = "resolve"

      def initialize(snapshot)
        @snapshot = snapshot
      end

      def call(target: nil, pin: nil)
        if @snapshot.nil?
          return build_response(
            status: "error",
            diagnostics: [agent_error("resolve requires a graph snapshot")],
          )
        end

        node_set = NodeSet.new(@snapshot)
        diagnostics = node_set.diagnostics.dup
        return resolve_pin(node_set, pin, diagnostics) if pin

        reference = target.to_s
        if reference.empty?
          diagnostics << agent_error("resolve requires a target address, id or alias")
          return build_response(status: "error", diagnostics: diagnostics)
        end

        matches = node_set.nodes.select do |node|
          [node.id, node.address, *node.aliases].map(&:to_s).include?(reference)
        end
        status = resolve_status(matches, reference, diagnostics)
        build_response(
          status: status,
          nodes: matches.map { |node| node_set.view(node) },
          diagnostics: diagnostics,
        )
      end

      private

      def resolve_pin(node_set, pin, diagnostics)
        resolver = Projection::RevisionPinResolver.new(nodes: node_set.nodes)
        resolution = resolver.resolve(pin)
        diagnostics << resolution.diagnostic if resolution.diagnostic
        build_response(
          status: resolution.status.to_s,
          nodes: resolution.node ? [node_set.view(resolution.node)] : [],
          pin: pin,
          diagnostics: diagnostics,
        )
      end

      def resolve_status(matches, reference, diagnostics)
        if matches.empty?
          diagnostics << agent_error(
            "no node matches reference #{reference.inspect}",
            code: "mxg:agent/resolve-unresolved",
            params: { "reference" => reference },
            remediation: "use a node address, id or alias from the graph snapshot",
          )
          "unresolved"
        elsif matches.size > 1
          diagnostics << agent_error(
            "reference #{reference.inspect} matches #{matches.size} nodes",
            code: "mxg:agent/resolve-ambiguous",
            params: { "reference" => reference,
                      "addresses" => matches.map(&:address) },
            remediation: "resolve by a unique address, id or alias",
          )
          "ambiguous"
        else
          "resolved"
        end
      end
    end

    # query — run a typed projection Query (kind, ids, ancestor kinds,
    # depth, metadata, variant axes and Predicate fields/operators) over the
    # nodes of a snapshot and return the matched nodes as node views.
    class QueryOperation
      include OperationSupport

      OPERATION = "query"

      def initialize(snapshot)
        @snapshot = snapshot
      end

      def call(query)
        if @snapshot.nil?
          return build_response(
            status: "error",
            diagnostics: [agent_error("query requires a graph snapshot")],
          )
        end

        node_set = NodeSet.new(@snapshot)
        diagnostics = node_set.diagnostics.dup
        if query.nil?
          diagnostics << agent_error("query requires a typed projection query")
          return build_response(status: "error", diagnostics: diagnostics)
        end

        validate_query(query, diagnostics)
        matched = node_set.nodes.select do |node|
          query.matches?(node, effective_variant: query.variant_filter)
        end
        if matched.empty? && diagnostics.none?(&:error?)
          diagnostics << GraphDiagnostic.info(
            "query matched no nodes",
            code: "mxg:agent/query-empty",
            params: query_params(query),
            channel: "agent",
          )
        end
        build_response(
          status: diagnostics.any?(&:error?) ? "error" : "ok",
          nodes: matched.map { |node| node_set.view(node) },
          diagnostics: diagnostics,
        )
      end

      private

      def validate_query(query, diagnostics)
        Array(query.predicates).each do |predicate|
          field = predicate.field.to_s
          if field.empty?
            diagnostics << projection_error(
              "projection predicate has no field",
              code: "mxg:projection/unknown-field",
              params: { "field" => field },
            )
          elsif !Projection::Predicate.supported_field?(field)
            diagnostics << projection_error(
              "unsupported projection predicate field #{field.inspect}",
              code: "mxg:projection/unknown-field",
              params: { "field" => field },
              remediation: "use id, kind, title, anchor, address, content_hash, " \
                           "metadata.<key> or a variant field",
            )
          elsif !predicate.operator_valid?
            diagnostics << projection_error(
              "unsupported projection predicate operator #{predicate.operator.inspect} " \
              "(supported: #{Projection::Predicate::OPERATORS.join(', ')})",
              code: "mxg:projection/invalid-predicate",
              params: { "operator" => predicate.operator.to_s, "field" => field },
            )
          end
        end
      end

      def query_params(query)
        {
          "kind" => query.kind.to_s,
          "ids" => Array(query.ids),
          "ancestor_kinds" => Array(query.ancestor_kinds),
          "variant" => query.variant_filter,
        }.compact
      end
    end

    # diff — compare two graph snapshots by stable node identity (address +
    # variant axes) and report added, removed and changed nodes with typed
    # field changes.
    class DiffOperation
      include OperationSupport

      OPERATION = "diff"

      def initialize(before_graph, after_graph)
        @before_graph = before_graph
        @after_graph = after_graph
      end

      def call
        if @before_graph.nil? || @after_graph.nil?
          return build_response(
            status: "error",
            diagnostics: [agent_error("diff requires before and after graph snapshots")],
          )
        end

        before_set = NodeSet.new(@before_graph)
        after_set = NodeSet.new(@after_graph)
        diagnostics = (before_set.diagnostics + after_set.diagnostics).dup
        before_index, before_duplicates = index_records(@before_graph)
        after_index, after_duplicates = index_records(@after_graph)
        (before_duplicates + after_duplicates).each do |duplicate|
          diagnostics << agent_error(
            "duplicate node identity #{duplicate['address'].inspect} in snapshot",
            code: "mxg:agent/duplicate-identity",
            params: duplicate,
            remediation: "each node address must be unique per variant",
          )
        end

        changes = change_records(before_index, after_index, before_set, after_set)
        build_response(
          status: diagnostics.any?(&:error?) ? "error" : "ok",
          changes: changes,
          diagnostics: diagnostics,
        )
      end

      private

      def index_records(snapshot)
        groups = Hash.new { |hash, key| hash[key] = [] }
        Array(snapshot.nodes).each do |record|
          groups[[record.address.to_s, *record.variant_key]] << record
        end
        index = {}
        duplicates = []
        groups.each do |key, records|
          if records.size > 1
            duplicates << {
              "address" => records.first.address.to_s,
              "variant" => records.first.variant_key.reject(&:empty?),
              "ids" => records.map(&:id),
            }
          end
          index[key] = records.first
        end
        [index, duplicates]
      end

      def change_records(before_index, after_index, before_set, after_set)
        keys = (before_index.keys | after_index.keys)
               .sort_by { |key| key.map(&:to_s) }
        keys.filter_map do |key|
          before_record = before_index[key]
          after_record = after_index[key]
          change_for(before_record, after_record, before_set, after_set)
        end
      end

      def change_for(before_record, after_record, before_set, after_set)
        if before_record && after_record
          fields = field_changes(before_record, after_record)
          return nil if fields.empty?

          Change.new(
            type: "changed", address: after_record.address,
            id: after_record.id, kind: after_record.kind,
            variant: after_record.variant, fields: fields,
          )
        elsif before_record
          Change.new(
            type: "removed", address: before_record.address,
            id: before_record.id, kind: before_record.kind,
            variant: before_record.variant,
            node: before_set.view_for_record(before_record),
          )
        else
          Change.new(
            type: "added", address: after_record.address,
            id: after_record.id, kind: after_record.kind,
            variant: after_record.variant,
            node: after_set.view_for_record(after_record),
          )
        end
      end

      def field_changes(before_record, after_record)
        changes = []
        add_scalar_change(changes, "id", before_record.id, after_record.id)
        add_scalar_change(changes, "kind", before_record.kind, after_record.kind)
        add_scalar_change(changes, "title", before_record.title, after_record.title)
        add_scalar_change(changes, "content_hash",
                          before_record.content_hash, after_record.content_hash)
        variant_changes(before_record.variant, after_record.variant, changes)
        alias_changes(before_record.aliases, after_record.aliases, changes)
        add_attribute_changes(changes, "attributes",
                              before_record.attributes, after_record.attributes)
        payload_changes(before_record.payload, after_record.payload, changes)
        changes
      end

      def variant_changes(before_variant, after_variant, changes)
        VariantRecord::FIELDS.each do |field|
          old_value = before_variant ? before_variant.public_send(field) : nil
          new_value = after_variant ? after_variant.public_send(field) : nil
          add_scalar_change(changes, "variant.#{field}", old_value, new_value)
        end
      end

      def alias_changes(before_aliases, after_aliases, changes)
        old_values = Array(before_aliases).map(&:to_s)
        new_values = Array(after_aliases).map(&:to_s)
        (old_values - new_values).sort.each do |value|
          changes << FieldChange.new(field: "aliases", before_value: value,
                                     after_value: nil)
        end
        (new_values - old_values).sort.each do |value|
          changes << FieldChange.new(field: "aliases", before_value: nil,
                                     after_value: value)
        end
      end

      def add_attribute_changes(changes, prefix, before_attributes, after_attributes)
        old_values = flatten_attributes(before_attributes)
        new_values = flatten_attributes(after_attributes)
        (old_values.keys | new_values.keys).sort.each do |key|
          old_text = display_value(old_values[key])
          new_text = display_value(new_values[key])
          next if old_text == new_text

          changes << FieldChange.new(field: "#{prefix}.#{key}",
                                     before_value: old_text, after_value: new_text)
        end
      end

      def flatten_attributes(value, prefix = "", result = {})
        case value
        when Hash
          value.each do |key, item|
            path = prefix.empty? ? key.to_s : "#{prefix}.#{key}"
            if item.is_a?(Hash)
              flatten_attributes(item, path, result)
            else
              result[path] = item
            end
          end
        when GraphRecord
          flatten_attributes(GraphCanonical.value(value), prefix, result)
        end
        result
      end

      def payload_changes(before_payload, after_payload, changes)
        %w[family ref media_type digest].each do |field|
          old_value = before_payload ? before_payload.public_send(field) : nil
          new_value = after_payload ? after_payload.public_send(field) : nil
          add_scalar_change(changes, "payload.#{field}", old_value, new_value)
        end
        add_attribute_changes(
          changes, "payload.metadata",
          before_payload&.metadata, after_payload&.metadata
        )
      end

      def add_scalar_change(changes, field, before_value, after_value)
        old_text = scalar_value(before_value)
        new_text = scalar_value(after_value)
        return if old_text == new_text

        changes << FieldChange.new(field: field, before_value: old_text,
                                   after_value: new_text)
      end

      def scalar_value(value)
        return nil if value.nil?

        text = value.to_s
        text.empty? ? nil : text
      end

      def display_value(value)
        return nil if value.nil?
        return value if value.is_a?(String)

        GraphCanonical.json(value)
      end
    end

    # evaluate — evaluate a projection Definition over a snapshot with the
    # shared Projection::Evaluator and return the OutputModel summary (typed
    # entries, emissions, parameters, stages, bindings and lineage) plus the
    # evaluator diagnostics; or evaluate a formula node with instance
    # bindings through the shared Projection::Formula::Evaluate operation.
    class EvaluateOperation
      include OperationSupport

      OPERATION = "evaluate"

      def initialize(snapshot)
        @snapshot = snapshot
      end

      def call(definition: nil, parameters: {}, profiles: {},
               formula: nil, environment: nil, contract: nil)
        return evaluate_formula(formula, environment, contract) if formula

        if @snapshot.nil?
          return build_response(
            status: "error",
            diagnostics: [agent_error("evaluate requires a graph snapshot")],
          )
        end
        if definition.nil?
          return build_response(
            status: "error",
            diagnostics: [agent_error("evaluate requires a projection definition")],
          )
        end

        result = Projection::Evaluator.new(
          definition: definition,
          graph: @snapshot.to_collection_graph,
          parameters: parameters || {},
          profiles: profiles || {},
        ).evaluate
        summary = OutputModelSummary.from_result(
          result, records: records_index(@snapshot)
        )
        build_response(
          status: result.valid? ? "ok" : "error",
          output_model: summary,
          diagnostics: result.diagnostics,
        )
      end

      private

      def evaluate_formula(formula, environment, contract)
        result = Projection::Formula::Evaluate.call(
          formula: formula, environment: environment || {},
          contract: contract,
        )
        build_response(
          status: result.valid? ? "ok" : "error",
          formula: FormulaEvaluationSummary.from_result(result),
          diagnostics: result.diagnostics,
        )
      end
    end

    # validate — validate a graph snapshot: required node fields, node
    # identities unique per address + variant, relations that resolve to
    # nodes in the snapshot, and node kinds that resolve to registered node
    # families. Reports typed diagnostics; no nodes are returned.
    class ValidateOperation
      include OperationSupport

      OPERATION = "validate"

      def initialize(snapshot)
        @snapshot = snapshot
      end

      def call
        if @snapshot.nil?
          return build_response(
            status: "error",
            diagnostics: [agent_error("validate requires a graph snapshot")],
          )
        end

        node_set = NodeSet.new(@snapshot)
        diagnostics = node_set.diagnostics.dup
        diagnostics.concat(field_diagnostics)
        diagnostics.concat(identity_diagnostics)
        diagnostics.concat(relation_diagnostics)
        build_response(
          status: diagnostics.any?(&:error?) ? "error" : "ok",
          diagnostics: diagnostics,
        )
      end

      private

      REQUIRED_FIELDS = %w[id kind address].freeze

      def field_diagnostics
        Array(@snapshot.nodes).flat_map do |record|
          REQUIRED_FIELDS.filter_map do |field|
            next unless record.public_send(field).to_s.strip.empty?

            agent_error(
              "node #{record.id.inspect} is missing #{field}",
              code: "mxg:agent/invalid-node",
              params: { "node" => record.id.to_s, "field" => field },
              remediation: "each snapshot node needs an id, kind and address",
            )
          end
        end
      end

      def identity_diagnostics
        groups = Hash.new { |hash, key| hash[key] = [] }
        Array(@snapshot.nodes).each do |record|
          next if record.address.to_s.strip.empty?

          groups[[record.address.to_s, *record.variant_key]] << record
        end
        groups.filter_map do |key, records|
          next if records.size < 2

          address, *variant = key
          agent_error(
            "duplicate node identity #{address.inspect} in snapshot",
            code: "mxg:agent/duplicate-identity",
            params: {
              "address" => address,
              "variant" => variant.reject(&:empty?),
              "ids" => records.map(&:id),
            },
            remediation: "each node address must be unique per variant",
          )
        end
      end

      def relation_diagnostics
        ids = Array(@snapshot.nodes).each_with_object({}) do |record, map|
          map[record.id.to_s] = true unless record.id.to_s.empty?
        end
        Array(@snapshot.relations).flat_map do |relation|
          %w[from to].filter_map do |endpoint|
            target = relation.public_send(endpoint).to_s
            next if ids.key?(target)

            agent_error(
              "relation #{relation.type.inspect} references missing node #{target.inspect}",
              code: "mxg:agent/dangling-relation",
              params: {
                "relation" => relation.type.to_s,
                endpoint => target,
              },
              remediation: "relation endpoints must name nodes in the snapshot",
            )
          end
        end
      end
    end
  end
end
