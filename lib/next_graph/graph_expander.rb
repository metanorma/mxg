# frozen_string_literal: true

module NextGraph
  # Expands reusable graph components into concrete targets and processes.
  #
  # A component is a parameterized subgraph: its models and processes are
  # written once with local names; `expansions:` instantiates it for each
  # member descriptor id. Inside a component:
  #
  #   $in.<port>       — the target bound to the component input port
  #   $expansion.<id>.<port>
  #                    — every target of an expansion output port
  #   local target     — qualified as <instance>/<local target>
  #
  # An output port names a local target, or `$in.<port>` to expose the
  # bound input itself (so `$expansion.<id>.<port>` yields every member's
  # binding, in member order).
  #
  # Member child targets are bound by convention: an unbound input port
  # `<port>` binds to `<member>/<port>` (the nested descriptor child) by
  # id; when the member has no child of that name, the port binds the
  # member's sources of the port's declared kind (one target when exactly
  # one matches, the list when several). This keeps the expansion
  # model-driven: the collection schema/config decides the members and
  # their sources; no per-part workflow blocks are repeated.
  class GraphExpander
    class Result
      attr_reader :models, :processes, :expansion_outputs

      def initialize(models: [], processes: [], expansion_outputs: nil)
        @models = models
        @processes = processes
        @expansion_outputs = expansion_outputs || GraphRecord.new
      end

      def output(expansion_id, port)
        expansion = @expansion_outputs[expansion_id]
        expansion && expansion[port]
      end
    end

    def initialize(components:, expansions:, inputs: nil)
      @components = Array(components).each_with_object({}) { |c, h| h[c.id] = c }
      @expansions = Array(expansions)
      @inputs = Array(inputs)
    end

    def expand
      models = []
      processes = []
      outputs = []

      @expansions.each do |expansion|
        component = @components[expansion.component] or
          raise GraphConfigError, "expansion #{expansion.id.inspect}: unknown component #{expansion.component.inspect}"

        port_targets = []
        Array(expansion.members).each do |member|
          instance_models, instance_processes, instance_outputs =
            instantiate(expansion, component, member, outputs)
          models.concat(instance_models)
          processes.concat(instance_processes)
          port_targets.concat(instance_outputs)
        end

        grouped = GraphRecord.new(
          graph_component_output_ports(component).keys.map do |port|
            [port, port_targets.select { |p, _| p == port }.map { |_, target| target }]
          end,
        )
        outputs << [expansion.id, grouped]
      end

      Result.new(models: models, processes: processes,
                 expansion_outputs: GraphRecord.new(outputs))
    end

    # Resolve `$expansion.<id>.<port>` tokens in a process input value.
    # Returns an array for tokens (a port may bind several targets) or the
    # original scalar/array with nested tokens resolved.
    def resolve_value(value, result)
      case value
      when String
        expansion_token?(value) ? expansion_value(value, result) : value
      when Array
        value.flat_map { |item| Array(resolve_value(item, result)) }
      else
        value
      end
    end

    private

    def instantiate(expansion, component, member, prior_outputs)
      instance_prefix = "#{expansion.id}/#{member}"
      bindings = expansion_bindings(expansion, component, member, prior_outputs)
      local_models = Array(component.models)
      local_processes = Array(component.processes)
      local_targets = local_target_names(local_models, local_processes)

      prefixed_models = local_models.map { |m| prefix_model(m, instance_prefix) }
      prefixed_processes = local_processes.map do |p|
        prefix_process(p, instance_prefix, bindings, local_targets, prior_outputs)
      end

      outputs = graph_component_output_ports(component).map do |port, local|
        if local.start_with?("$in.")
          bound = bindings[local.delete_prefix("$in.")]
          raise GraphConfigError,
                "component #{component.id.inspect}: output port #{port.inspect} binds unbound input #{local.inspect}" if bound.nil?

          [port, bound]
        else
          unless local_targets.include?(local)
            raise GraphConfigError,
                  "component #{component.id.inspect}: output port #{port.inspect} points to unknown target #{local.inspect}"
          end
          [port, "#{instance_prefix}/#{local}"]
        end
      end

      [prefixed_models, prefixed_processes, outputs]
    end

    def component_inputs(component)
      component.input_ports
    end

    def component_outputs(component)
      component.outputs || {}
    end

    def graph_component_output_ports(component)
      component_outputs(component).each_with_object({}) do |(port, local), memo|
        memo[port.to_s] = local.to_s
      end
    end

    def expansion_bindings(expansion, component, member, prior_outputs)
      explicit = expansion.bind || {}
      component_inputs(component).each_with_object({}) do |(port, decl), memo|
        key = port.to_s
        memo[key] = if explicit.key?(key)
                      resolve_binding_value(explicit[key], prior_outputs)
                    else
                      member_binding(member, key, decl)
                    end
      end
    end

    # the member's source for an unbound port: its own child named `<port>`
    # when it exists, otherwise its sources of the port's declared kind
    def member_binding(member, port, decl)
      by_id = "#{member}/#{port}"
      return by_id if input_id?(by_id)

      matched = member_sources(member)
                .select { |input| port_kinds(decl).include?(input.kind) }
      return by_id if matched.empty?
      return matched.first.id if matched.size == 1

      matched.map(&:id)
    end

    def input_id?(id)
      @inputs.any? { |input| input.id == id }
    end

    def member_sources(member)
      @inputs.select { |input| input.id.start_with?("#{member}/") }
    end

    def port_kinds(decl)
      Array(decl.kind)
    end

    def resolve_binding_value(value, prior_outputs)
      case value
      when String
        expansion_token?(value) ? expansion_value(value, prior_outputs) : value
      when Array
        value.flat_map { |item| Array(resolve_binding_value(item, prior_outputs)) }
      else
        value
      end
    end

    def local_target_names(models, processes)
      targets = models.map(&:id)
      processes.each { |p| targets << p.output }
      targets.compact
    end

    def prefix_model(model, prefix)
      children = Array(model.children).map { |child| prefix_child_model(child, prefix) }
      prefixed = Config::Model.new(id: "#{prefix}/#{model.id}", kind: model.kind,
                                   config_attributes: model.config_attributes,
                                   aliases: model.aliases, children: children)
      prefixed.origin = model.origin
      prefixed
    end

    def prefix_child_model(model, prefix)
      children = Array(model.children).map { |child| prefix_child_model(child, prefix) }
      prefixed = Config::Model.new(id: "#{prefix}/#{model.id}", kind: model.kind,
                                   config_attributes: model.config_attributes,
                                   aliases: model.aliases, children: children)
      prefixed.origin = model.origin
      prefixed
    end

    def prefix_process(process, prefix, bindings, local_targets, prior_outputs)
      input = rewrite_input(process.input, prefix, bindings, local_targets, prior_outputs)
      output = local_targets.include?(process.output) ? "#{prefix}/#{process.output}" : process.output
      prefixed = Config::Process.new(id: "#{prefix}/#{process.id}",
                                     processor: process.processor,
                                     processor_method: process.processor_method,
                                     input: input, args: process.args, output: output)
      prefixed.origin = process.origin
      prefixed
    end

    def rewrite_input(input, prefix, bindings, local_targets, prior_outputs)
      return input unless input

      input.each_with_object({}) do |(port, value), memo|
        memo[port.to_s] = rewrite_refs(value, prefix, bindings, local_targets, prior_outputs)
      end
    end

    def rewrite_refs(value, prefix, bindings, local_targets, prior_outputs)
      case value
      when String
        rewrite_ref(value, prefix, bindings, local_targets, prior_outputs)
      when Array
        value.flat_map do |item|
          rewritten = rewrite_refs(item, prefix, bindings, local_targets, prior_outputs)
          rewritten.is_a?(Array) ? rewritten : [rewritten]
        end
      else
        value
      end
    end

    def rewrite_ref(ref, prefix, bindings, local_targets, prior_outputs)
      if ref.start_with?("$in.")
        bound = bindings[ref.delete_prefix("$in.")]
        raise GraphConfigError, "component input #{ref.inspect} is not bound" if bound.nil?

        bound
      elsif ref.start_with?("$expansion.")
        expansion_value(ref, prior_outputs)
      elsif local_targets.include?(ref)
        "#{prefix}/#{ref}"
      elsif bindings.key?(ref)
        bindings[ref]
      else
        ref
      end
    end

    def expansion_token?(value)
      value.start_with?("$expansion.")
    end

    def expansion_value(token, prior_outputs)
      parts = token.split(".")
      unless parts.size == 3
        raise GraphConfigError, "bad expansion reference #{token.inspect} (expected $expansion.<id>.<port>)"
      end

      expansion_id, port = parts[1], parts[2]
      outputs = if prior_outputs.is_a?(Result)
                  prior_outputs.expansion_outputs
                else
                  GraphRecord.new(prior_outputs || [])
                end
      matching = outputs[expansion_id]
      targets = matching && matching[port]
      if targets.nil?
        raise GraphConfigError, "unknown expansion output #{token.inspect}"
      end

      targets
    end
  end
end
