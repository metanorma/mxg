# frozen_string_literal: true

module NextGraph
  # The lightweight per-target model history captured while the DAG runs
  # (retain: :live): each built or cached model's kind, path, emission,
  # canonical digest (for artifact input records) and child tree node list
  # (for model-tree lineage), so post-run readers — lineage, parity,
  # emission sidecars — still see models the executor evicted after their
  # last consumer.
  class GraphModelHistory
    Record = Struct.new(:id, :kind, :path, :emission, :sha256, :tree_nodes,
                        keyword_init: true)

    def initialize
      @records = {}
    end

    # capture one model; sha256 and the tree node list are only computed
    # when the caller asks for them (they are only needed for the targets
    # an artifact output directly reads)
    def capture(model, sha256: false, tree: false)
      return nil unless model.is_a?(GraphObject)

      key = model.id.to_s
      existing = @records[key]
      model_path = model.is_a?(GraphModel) ? model.path : nil
      emission = model.is_a?(GraphModel) ? model.emission : nil
      record = Record.new(
        id: key,
        kind: model.kind.to_s,
        path: model_path || existing&.path,
        emission: emission.nil? ? existing&.emission : GraphCanonical.value(emission),
        sha256: sha256 ? GraphCanonical.model_sha256(model) : existing&.sha256,
        tree_nodes: tree ? tree_nodes_for(model) : existing&.tree_nodes,
      )
      @records[key] = record
      record
    end

    def record(ref)
      @records[ref.to_s]
    end

    def [](ref)
      record(ref)
    end

    def ids
      @records.keys
    end

    def size
      @records.size
    end

    private

    def tree_nodes_for(model)
      nodes = []
      collect_tree(model, nodes)
      nodes.uniq { |node| [node["id"], node["kind"]] }
    end

    def collect_tree(model, nodes)
      nodes << { "id" => model.id.to_s, "kind" => model.kind.to_s }
      Array(model.children).each do |child|
        collect_tree(child, nodes) if child.is_a?(GraphObject)
      end
    end
  end
end
