# frozen_string_literal: true

require "set"

module NextGraph
  # Graph validation — type-checks the graph before anything runs: step ids,
  # output targets and their model kinds against the processor method's
  # output port, input bindings against the port kinds, args against the
  # method's args schema (known name + declared type), data-source kinds and
  # locations, every kind against the kind registry (models.yml), output
  # bindings and args, and cycles.
  class GraphValidator
    def initialize(resolver)
      @resolver = resolver
      @errors = []
    end

    def validate!
      check_processes
      check_inputs
      check_models
      check_kinds
      check_outputs
      check_cycles
      raise GraphValidationError, "validation failed:\n  #{@errors.join("\n  ")}" unless @errors.empty?

      puts "validate: ok (#{@resolver.processes.size} steps, #{@resolver.targets.size} targets)"
    end

    private

    def check_processes
      seen_outputs = Set.new
      seen_ids = Set.new
      @resolver.processes.each do |process|
        label = step_label(process)
        check_step_id(process, label, seen_ids)
        check_output_target(process, label, seen_outputs)
        check_action(label, process)
        check_ports(label, process.method.inputs, process.input)
        check_args(label, process.method.args, process.args)
      end
    end

    def check_step_id(process, label, seen_ids)
      id = process.id
      if !id.is_a?(String)
        @errors << "#{label}: step id missing (a step is a step — it has its own id, separate from its output)"
      elsif seen_ids.include?(id)
        @errors << "step id #{id.inspect} is used by two steps"
      elsif @resolver.target(id)
        @errors << "step id #{id.inspect} collides with a target name — a step is a step, an output is an output"
      end
      seen_ids.add(id) if id.is_a?(String)
    end

    def check_output_target(process, label, seen_outputs)
      target_name = process.output
      unless target_name.is_a?(String)
        @errors << "#{label}: output target missing (a step declares the target it produces)"
        return
      end

      @errors << "#{label}: target #{target_name.inspect} is produced by two steps" if seen_outputs.include?(target_name)
      seen_outputs.add(target_name)

      if @resolver.input(target_name)
        @errors << "#{label}: target #{target_name.inspect} is also a data source in input.yml"
      elsif !@resolver.model_targets.key?(target_name)
        @errors << "#{label}: output target #{target_name.inspect} is not declared in models:"
      elsif !process.method.output.accepts?(@resolver.target(target_name).kind)
        @errors << "#{label}: output target #{target_name.inspect} is kind #{@resolver.target(target_name).kind}, " \
                   "#{process.processor.name}.#{process.method.name} produces kind #{process.method.output_kinds.join(' | ')}"
      end
    end

    # bind every declared input port to a target whose model kind the port
    # ingests; an unbound required port, an unknown port or a type mismatch
    # is an error
    def check_ports(label, ports, given)
      names = ports.map(&:name)
      (names | given.keys).each do |port_name|
        if !given.key?(port_name)
          port = ports.find { |p| p.name == port_name }
          @errors << "#{label}: input port #{port_name.inspect} is not bound" unless port&.optional?
        elsif !names.include?(port_name)
          @errors << "#{label}: unknown input port #{port_name.inspect} (declared: #{names.join(', ')})"
        else
          port = ports.find { |p| p.name == port_name }
          refs = given[port_name]
          refs = [refs] unless refs.is_a?(Array)
          refs.each { |ref| check_target(label, port_name, ref, port) }
        end
      end
    end

    def check_args(label, declared, given)
      given.each do |name, value|
        arg = declared.find { |a| a.name == name }
        if arg.nil?
          @errors << "#{label}: unknown arg #{name.inspect} (declared: #{declared.map(&:name).join(', ')})"
          next
        end
        errors = arg.validate(value)
        if errors.empty?
          next
        elsif arg.type.to_s == "object" || arg.collection?
          errors.each { |message| @errors << "#{label}: arg #{name.inspect}: #{message}" }
        else
          @errors << "#{label}: arg #{name.inspect} is #{value.inspect}, expected #{arg.expectation}"
        end
      end
    end

    # every kind the graph carries — data sources, model targets and the
    # processor method ports — must be an information unit defined in the
    # kind registry (models.yml)
    def check_kinds
      @resolver.inputs.each do |input|
        check_kind("input.yml: data source #{input.id}", input.kind) if input.kind
      end
      @resolver.model_targets.each do |target|
        check_kind("model #{target.id}", target.kind) if target.kind
      end
      @resolver.processors.each do |processor|
        processor.methods.each do |method|
          method.inputs.each do |port|
            port.kinds.each do |kind|
              check_kind("processor #{processor.name}.#{method.name} port #{port.name}", kind)
            end
          end
          method.output.kinds.each do |kind|
            check_kind("processor #{processor.name}.#{method.name} output #{method.output.name}", kind)
          end
        end
      end
    end

    def check_kind(label, kind)
      return if @resolver.kinds.key?(kind)

      @errors << "#{label}: kind #{kind.inspect} is not defined in models.yml"
    end

    def check_inputs
      @resolver.inputs.each do |input|
        @errors << "input.yml: data source #{input.id.inspect} declares no kind" if input.kind.nil?
        @errors << "input.yml: data source #{input.id.inspect} declares no location (file: or root:)" unless input.located?
      end
    end

    def check_models
      @resolver.model_targets.each do |target|
        if @resolver.inputs.key?(target.id)
          @errors << "model #{target.id.inspect}: declared in models: and also a data source in input.yml — declare it in input.yml only"
        elsif !target.produced?
          @errors << "model #{target.id.inspect} (#{target.kind}) has no producer: no step outputs it"
        end
      end
    end

    def check_outputs
      @resolver.outputs.each do |output|
        label = "output #{output.id}"
        check_action(label, output)
        check_ports(label, output.method.inputs, output.input)
        check_args(label, output.method.args, output.args)
      end
    end

    # every process instance (a step or an output) is backed by an action
    # class — the class that implements its processor method
    def check_action(label, process)
      return if process.method.action

      @errors << "#{label}: no action class implements #{process.processor.name}.#{process.method.name}"
    end

    def check_target(owner, port, ref, port_decl)
      unless ref.is_a?(String)
        @errors << "#{owner}: port #{port} has bad target #{ref.inspect}"
        return
      end

      target = @resolver.target(ref)
      unless target
        @errors << "#{owner}: port #{port} refs unknown target #{ref.inspect}"
        return
      end
      return if port_decl.accepts?(target.kind)

      @errors << "#{owner}: port #{port} ingests #{port_decl.kinds.join(' | ')}; target #{ref} is #{target.kind} — type mismatch, cannot ingest"
    end

    def check_cycles
      visiting = Set.new
      done = Set.new
      walk = lambda do |name|
        return if done.include?(name)
        if visiting.include?(name)
          @errors << "cycle in the dependency graph at target #{name.inspect}"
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
