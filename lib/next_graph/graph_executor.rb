# frozen_string_literal: true

module NextGraph
  # The executor — runs a resolved GraphDag against the target store: for
  # each node in dependency order, binds the process's input ports to the
  # models already in the store, runs the processor's action class and
  # stores the produced GraphModel under the target's name. Artifacts
  # (output.yml) are output process instances and run through the same
  # action classes.
  class GraphExecutor
    attr_reader :resolver, :workspace, :store

    def initialize(resolver, workspace)
      @resolver = resolver
      @workspace = workspace
      @store = GraphStore.new
    end

    def run(dag)
      dag.each { |node| build(node) }
    end

    # run the output processes (files.write): the requested artifact ids,
    # or the artifacts over a requested target; all artifacts by default
    def write_artifacts(requested = nil)
      filter = requested.nil? || requested.empty? ? nil : requested
      @resolver.outputs.each do |output|
        next if filter && !filter.include?(output.id) &&
                (output.required_targets & filter).empty?

        model = action_for(output).new(output, port_values(output), workspace).call
        puts "artifact #{output.id}: #{model.path}"
      end
    end

    private

    def build(node)
      if node.process
        model = action_for(node.process)
                .new(node.process, port_values(node.process), workspace).call
        target_aliases = node.target.aliases
        unless target_aliases.empty?
          model.aliases = (Array(model.aliases) + target_aliases).uniq
        end
        store << model
        puts "target #{node.id} (#{node.process.processor.name}.#{node.process.method.name}): #{model.kind}"
      else
        store << source_model(node.target)
      end
    end

    def action_for(process)
      process.method.action or
        raise GraphExecutionError, "no implementation for #{process.processor.name}.#{process.method.name}"
    end

    def port_values(process)
      pairs = []
      process.input.each do |port, value|
        pairs << if value.is_a?(Array)
                   [port, value.map { |ref| fetch_model(ref) }]
                 else
                   [port, fetch_model(value)]
                 end
      end
      GraphPortValues.new(pairs)
    end

    def fetch_model(name)
      store[name] or raise GraphExecutionError, "target #{name.inspect} has not been built"
    end

    def source_model(target)
      input = target.input or raise GraphExecutionError, "target #{target.id.inspect}: no source input"
      file = input.file && workspace.resolve_data_path(input.file, input.base_dir, input.config_dir)
      raise GraphExecutionError, "data source #{target.id}: file not found: #{file}" if file && !File.exist?(file)
      root = input.root && workspace.resolve_data_path(input.root, input.base_dir)
      raise GraphExecutionError, "data source #{target.id}: root not found: #{root}" if root && !File.directory?(root)

      GraphModel.new(id: target.id, kind: target.kind, path: file, root: root,
                     attributes: input.attributes, aliases: input.aliases,
                     provenance: GraphProvenance.new(source: "input.yml"))
    end
  end
end
