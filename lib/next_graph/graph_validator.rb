# frozen_string_literal: true

require "set"

module NextGraph
  # Graph validation — type-checks the graph before anything runs: step ids,
  # output targets and their model kinds against the processor method's
  # output port, input bindings against the port kinds, args against the
  # method's args schema (known name + declared type), data-source kinds and
  # locations, every kind against the kind registry (models.yml), output
  # bindings and args, and cycles.
  #
  # The validator collects GraphDiagnostic instances (severity, message and
  # the declaration's GraphOrigin position); `validate!` raises
  # GraphValidationError on any error.
  class GraphValidator
    def initialize(resolver, projection_plan: nil, kind_registry: nil)
      @resolver = resolver
      @projection_plan = projection_plan
      @kind_registry = kind_registry
      @diagnostics = nil
    end

    # the diagnostics of the graph (computed once): the config-schema
    # diagnostics (unknown keys, missing keys, unsupported versions), the
    # graph type-checks and the projection definition checks, all as typed
    # GraphDiagnostic instances
    def diagnostics
      @diagnostics ||= begin
        @diagnostics = @resolver.config_diagnostics.dup
        check_processes
        check_inputs
        check_models
        check_kinds
        check_node_families
        check_outputs
        check_cycles
        check_projections
        @diagnostics
      end
    end

    def errors
      diagnostics.select(&:error?)
    end

    def warnings
      diagnostics.select(&:warning?)
    end

    def valid?
      errors.empty?
    end

    def validate!
      raise GraphValidationError, "validation failed:\n  #{errors.map(&:to_s).join("\n  ")}" unless valid?

      puts "validate: ok (#{@resolver.processes.size} steps, #{@resolver.targets.size} targets)"
    end

    private

    # the projection definitions declared by the composed config and the
    # rendering configuration data sources: unknown fields/operators,
    # transforms, artifact kinds, profiles, path templates, parameter
    # bindings and fidelity contracts are typed diagnostics
    def check_projections
      @diagnostics.concat(projection_plan.validate_diagnostics)
    end

    def projection_plan
      @projection_plan ||= Projection::Plan.new(resolver: @resolver)
    end

    def add_error(message, origin = nil, code: "mxg:validation/general",
                  remediation: nil, params: nil)
      @diagnostics << GraphDiagnostic.error(
        message, origin: origin, code: code, remediation: remediation,
        params: params,
      )
    end

    def catalogue_origin
      @catalogue_origin ||= GraphOrigin.new(path: @resolver.catalogue_path)
    end

    def check_processes
      seen_outputs = Set.new
      seen_ids = Set.new
      @resolver.processes.each do |process|
        label = step_label(process)
        check_step_id(process, label, seen_ids)
        check_output_target(process, label, seen_outputs)
        check_action(label, process)
        check_ports(label, process.method.inputs, process.input, process.origin)
        check_args(label, process.method.args, process.args, process.origin)
      end
    end

    def check_step_id(process, label, seen_ids)
      id = process.id
      if !id.is_a?(String)
        add_error("#{label}: step id missing (a step is a step — it has its own id, separate from its output)", process.origin, code: "mxg:validation/missing-step-id")
      elsif seen_ids.include?(id)
        add_error("step id #{id.inspect} is used by two steps", process.origin, code: "mxg:validation/duplicate-step-id", params: { "step" => id })
      elsif @resolver.target(id)
        add_error("step id #{id.inspect} collides with a target name — a step is a step, an output is an output", process.origin, code: "mxg:validation/step-id-collision", params: { "step" => id })
      end
      seen_ids.add(id) if id.is_a?(String)
    end

    def check_output_target(process, label, seen_outputs)
      target_name = process.output
      unless target_name.is_a?(String)
        add_error("#{label}: output target missing (a step declares the target it produces)", process.origin, code: "mxg:validation/missing-output-target")
        return
      end

      if seen_outputs.include?(target_name)
        add_error("#{label}: target #{target_name.inspect} is produced by two steps", process.origin, code: "mxg:validation/duplicate-target-producer", params: { "target" => target_name })
      end
      seen_outputs.add(target_name)

      if @resolver.input(target_name)
        add_error("#{label}: target #{target_name.inspect} is also a data source in input.yml", process.origin, code: "mxg:validation/target-input-collision", params: { "target" => target_name })
      elsif !@resolver.model_targets.key?(target_name)
        add_error("#{label}: output target #{target_name.inspect} is not declared in models:", process.origin, code: "mxg:validation/undeclared-target", params: { "target" => target_name })
      elsif !process.method.output.accepts?(@resolver.target(target_name).kind)
        add_error("#{label}: output target #{target_name.inspect} is kind #{@resolver.target(target_name).kind}, " \
                  "#{process.processor.name}.#{process.method.name} produces kind #{process.method.output_kinds.join(' | ')}",
                  process.origin, code: "mxg:validation/kind-mismatch", params: { "target" => target_name, "kind" => @resolver.target(target_name).kind })
      end
    end

    # bind every declared input port to a target whose model kind the port
    # ingests; an unbound required port, an unknown port or a type mismatch
    # is an error
    def check_ports(label, ports, given, origin)
      names = ports.map(&:name)
      (names | given.keys).each do |port_name|
        if !given.key?(port_name)
          port = ports.find { |p| p.name == port_name }
          add_error("#{label}: input port #{port_name.inspect} is not bound", origin, code: "mxg:validation/unbound-port", params: { "port" => port_name }) unless port&.optional?
        elsif !names.include?(port_name)
          add_error("#{label}: unknown input port #{port_name.inspect} (declared: #{names.join(', ')})", origin, code: "mxg:validation/unknown-port", params: { "port" => port_name })
        else
          port = ports.find { |p| p.name == port_name }
          refs = given[port_name]
          refs = [refs] unless refs.is_a?(Array)
          refs.each { |ref| check_target(label, port_name, ref, port, origin) }
        end
      end
    end

    def check_args(label, declared, given, origin)
      given.each do |name, value|
        arg = declared.find { |a| a.name == name }
        if arg.nil?
          add_error("#{label}: unknown arg #{name.inspect} (declared: #{declared.map(&:name).join(', ')})", origin, code: "mxg:validation/unknown-arg", params: { "arg" => name })
          next
        end
        errors = arg.validate(value)
        if errors.empty?
          next
        elsif arg.type.to_s == "object" || arg.collection?
          errors.each { |message| add_error("#{label}: arg #{name.inspect}: #{message}", origin, code: "mxg:validation/invalid-arg", params: { "arg" => name }) }
        else
          add_error("#{label}: arg #{name.inspect} is #{value.inspect}, expected #{arg.expectation}", origin, code: "mxg:validation/invalid-arg", params: { "arg" => name })
        end
      end
    end

    # every kind the graph carries — data sources, model targets and the
    # processor method ports — must be an information unit defined in the
    # kind registry (models.yml) or registered as an adhoc LML kind (#45)
    def check_kinds
      @resolver.inputs.each do |input|
        check_kind("input.yml: data source #{input.id}", input.kind, input.origin) if input.kind
      end
      @resolver.model_targets.each do |target|
        check_kind("model #{target.id}", target.kind, target.origin) if target.kind
      end
      @resolver.processors.each do |processor|
        processor.methods.each do |method|
          method.inputs.each do |port|
            port.kinds.each do |kind|
              check_kind("processor #{processor.name}.#{method.name} port #{port.name}", kind, catalogue_origin)
            end
          end
          method.output.kinds.each do |kind|
            check_kind("processor #{processor.name}.#{method.name} output #{method.output.name}", kind, catalogue_origin)
          end
        end
      end
    end

    def check_kind(label, kind, origin)
      return if kind_defined?(kind)

      add_error("#{label}: kind #{kind.inspect} is not defined in models.yml or registered as an adhoc LML kind", origin, code: "mxg:validation/unknown-kind", params: { "kind" => kind })
    end

    # a kind is defined when the resolver's kind registry (models.yml)
    # declares it, when an injected kind registry declares it, or when an
    # adhoc LML declaration registered it (#45)
    def kind_defined?(kind)
      return true if @resolver.kinds.key?(kind)
      return true if !@kind_registry.nil? && @kind_registry.key?(kind)
      return false unless adhoc_registry_loaded?

      NextGraph::AdhocLml.registered_kind?(kind)
    end

    # only consult the adhoc registry when the AdhocLml module was actually
    # loaded (i.e. declarations may exist); avoid loading it — and its
    # artifact-kind registration — on every validation pass
    def adhoc_registry_loaded?
      !defined?(NextGraph::AdhocLml).nil? &&
        NextGraph.autoload?(:AdhocLml).nil?
    end

    # every kind in the model catalogue must resolve to a registered node
    # family (#14/#27): unknown families are diagnostics
    def check_node_families
      origin = GraphOrigin.new(path: @resolver.kinds_path)
      @resolver.kinds.each do |entry|
        kind = entry.kind.to_s
        next if NodeFamilies.for_kind(kind)

        add_error(
          "models.yml: kind #{kind.inspect} resolves to no registered node family",
          origin, code: "mxg:validation/unknown-node-family",
          params: { "kind" => kind },
          remediation: "register the kind's namespace in a node family",
        )
      end
    end

    def check_inputs
      @resolver.inputs.each do |input|
        add_error("input.yml: data source #{input.id.inspect} declares no kind", input.origin, code: "mxg:validation/missing-kind", params: { "source" => input.id }) if input.kind.nil?
        add_error("input.yml: data source #{input.id.inspect} declares no location (file: or root:)", input.origin, code: "mxg:validation/missing-location", params: { "source" => input.id }) unless input.located?
      end
    end

    def check_models
      @resolver.model_targets.each do |target|
        if @resolver.inputs.key?(target.id)
          add_error("model #{target.id.inspect}: declared in models: and also a data source in input.yml — declare it in input.yml only", target.origin, code: "mxg:validation/duplicate-declaration", params: { "target" => target.id })
        elsif !target.produced?
          add_error("model #{target.id.inspect} (#{target.kind}) has no producer: no step outputs it", target.origin, code: "mxg:validation/missing-producer", params: { "target" => target.id })
        end
      end
    end

    def check_outputs
      @resolver.outputs.each do |output|
        label = "output #{output.id}"
        check_action(label, output)
        check_ports(label, output.method.inputs, output.input, output.origin)
        check_args(label, output.method.args, output.args, output.origin)
      end
    end

    # every process instance (a step or an output) is backed by an action
    # class — the class that implements its processor method
    def check_action(label, process)
      return if process.method.action

      add_error("#{label}: no action class implements #{process.processor.name}.#{process.method.name}", process.origin, code: "mxg:validation/missing-action")
    end

    def check_target(owner, port, ref, port_decl, origin)
      unless ref.is_a?(String)
        add_error("#{owner}: port #{port} has bad target #{ref.inspect}", origin, code: "mxg:validation/invalid-target")
        return
      end

      target = @resolver.target(ref)
      unless target
        add_error("#{owner}: port #{port} refs unknown target #{ref.inspect}", origin, code: "mxg:validation/unknown-target", params: { "target" => ref })
        return
      end
      return if port_decl.accepts?(target.kind)

      add_error("#{owner}: port #{port} ingests #{port_decl.kinds.join(' | ')}; target #{ref} is #{target.kind} — type mismatch, cannot ingest", origin, code: "mxg:validation/port-type-mismatch", params: { "port" => port, "target" => ref, "kind" => target.kind })
    end

    def check_cycles
      visiting = Set.new
      done = Set.new
      walk = lambda do |name|
        return if done.include?(name)
        if visiting.include?(name)
          target = @resolver.target(name)
          add_error("cycle in the dependency graph at target #{name.inspect}", target&.origin, code: "mxg:validation/cycle", params: { "target" => name })
          return
        end
        visiting.add(name)
        target = @resolver.target(name)
        if (process = target&.producer)
          process.required_targets.each { |ref| walk.call(ref) if ref.is_a?(String) }
        end
        visiting.delete(name)
        done.add(name)
      end
      @resolver.targets.each { |target| walk.call(target.id) }
    end

    def step_label(process)
      process.id ? "step #{process.id}" : "(no step id)"
    end
  end
end
