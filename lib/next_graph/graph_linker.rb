# frozen_string_literal: true

module NextGraph
  # The linker — the semantic resolution phase over the model graph: every
  # node's needs are matched against every node's provides (the needs ×
  # provides join). A need is satisfied by a provide whose reference is the
  # same class and identity as the need's reference (ResolvedNeed); an
  # unmatched need becomes a GraphUnresolvedNeed diagnostic; more than one
  # matching provide is an ambiguous reference (GraphResolutionError by
  # default, or a GraphAmbiguousNeed diagnostic when the caller resolves
  # with `ambiguous: :record`).
  #
  # A container's provide yields to its descendant's: a set node exposes its
  # children's anchors, so when both a container and its child provide the
  # anchor, the most specific provider (the child) is the one the need
  # resolves to.
  class GraphLinker
    def initialize(model_graph)
      @model_graph = model_graph
    end

    def resolve(ambiguous: :raise)
      providers = []
      by_reference = Hash.new { |hash, key| hash[key] = [] }
      @model_graph.each do |node|
        node.provides.each do |provide|
          entry = [provide.reference, node, provide]
          providers << entry
          by_reference[provide.reference] << entry
        end
      end
      parents = parent_index

      resolved = []
      unresolved = []
      ambiguous_needs = []
      @model_graph.each do |node|
        node.needs.each do |need|
          # only the provides of this need's reference can match it (the
          # reference is a value: GraphReference equality by class/namespace/id)
          candidates = by_reference.fetch(need.reference, [])
          matches = scope_matches(need, node, candidates, parents)
          matches = candidates if matches.empty?
          matches = specific_matches(matches, parents)
          if matches.size > 1
            if ambiguous == :record
              ambiguous_needs << GraphAmbiguousNeed.new(
                need: need, node_id: node.id,
                provider_ids: matches.map { |_, provider_node, _| provider_node.id },
              )
            else
              raise GraphResolutionError,
                    "ambiguous need #{need.label.inspect} (#{need.kind}) — #{matches.size} provides"
            end
          elsif matches.size == 1
            _, provider_node, provide = matches.first
            resolved << ResolvedNeed.new(need: need, provide: provide,
                                         source_id: node.id, target_id: provider_node.id)
          else
            unresolved << GraphUnresolvedNeed.new(need: need, node_id: node.id)
          end
        end
      end
      GraphResolution.new(resolved: resolved, unresolved: unresolved,
                          ambiguous: ambiguous_needs)
    end

    private

    def parent_index
      parents = {}
      @model_graph.each do |node|
        Array(node.children).each do |child|
          next unless child.is_a?(GraphObject)

          list = (parents[child.id] ||= [])
          list << node.id unless list.include?(node.id)
        end
      end
      parents
    end

    def scope_matches(need, node, providers, parents)
      scope_ids(node.id, parents).each do |scope_id|
        matches = providers.select do |reference, provider_node, _|
          provider_node.id == scope_id && reference == need.reference
        end
        return matches unless matches.empty?
      end
      []
    end

    # the node's id and every container it belongs to, nearest first
    def scope_ids(id, parents)
      ids = [id]
      queue = [id]
      until queue.empty?
        current = queue.shift
        Array(parents[current]).each do |parent|
          next if ids.include?(parent)

          ids << parent
          queue << parent
        end
      end
      ids
    end

    # a matched container whose descendant also matches yields to that
    # descendant
    def specific_matches(matches, parents)
      containers = matches.flat_map { |_, node, _| ancestors_of(node.id, parents) }
      matches.reject { |_, node, _| containers.include?(node.id) }
    end

    def ancestors_of(id, parents)
      ids = []
      queue = Array(parents[id]).dup
      until queue.empty?
        current = queue.shift
        next if ids.include?(current)

        ids << current
        queue.concat(Array(parents[current]))
      end
      ids
    end
  end
end
