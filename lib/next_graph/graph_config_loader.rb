# frozen_string_literal: true

require "psych"

module NextGraph
  # The config composition loader — reads the config file(s) and their
  # `include:` graph (deliverable/output files, input.yml, processes.yml),
  # plus processors.yml and models.yml, and wraps every declaration in its
  # proper class: GraphInput, Processor / ProcessorMethod / ProcessorInput /
  # ProcessorOutput / ProcessorMethodArgument, GraphProcess, GraphOutput,
  # GraphTarget, GraphKind.
  #
  # A config file is a deliverable or a module: its `include:` list pulls
  # in other config files relative to it; their declarations compose
  # (unioned) into one graph. The same input.yml can be included by
  # output1.yml and output2.yml — one shared data declaration, many
  # deliverables.
  class GraphConfigLoader
    attr_reader :sample, :documents, :roots, :catalogue_path, :source_root_origin,
                :schema_diagnostics, :kinds_path, :nested_descriptor_paths

    def initialize(config_paths, catalogue_path: File.join(NextGraph::ROOT, "processors.yml"),
                   kinds_path: File.join(NextGraph::ROOT, "models.yml"))
      roots = Array(config_paths).map { |path| File.expand_path(path) }
      raise GraphConfigError, "no config file given" if roots.empty?

      @roots = roots
      @sample = File.dirname(roots.first)
      @catalogue_path = catalogue_path
      @documents = []
      @loaded_paths = []
      @visiting = []
      @schema_diagnostics = []
      @nested_descriptor_paths = []
      roots.each { |root| load_root(root) }
      @processors_file = parse_processors(catalogue_path)
      validate_catalogue_version
      @kinds_path = kinds_path
    end

    # the strict diagnostic policy declared by any composed config file
    def strict?
      @documents.any? { |document| document.declaration.strict == true }
    end

    # the execution profile name declared by the composed config, if any
    def execution_profile
      found = nil
      @documents.each do |document|
        value = document.declaration.execution_profile
        found = value.to_s unless value.to_s.empty?
      end
      found
    end

    # the merged diagnostics profile overrides declared across the
    # composed config documents (later declarations override earlier keys)
    def diagnostics_config
      merged = ExecutionProfile.new(
        on_level: {}, on_category: {}, warnings_as_errors: nil,
        max_errors: nil, console: nil, structured: nil, suppression: nil,
      )
      @documents.each do |document|
        declaration = document.declaration.diagnostics
        next unless declaration

        data = declaration.respond_to?(:to_override_hash) ? declaration.to_override_hash : declaration
        next if data.nil? || data.empty?

        hashes = (merged.on_level || {}).merge(data["on_level"] || data[:on_level] || {})
        cats = (merged.on_category || {}).merge(data["on_category"] || data[:on_category] || {})
        merged = ExecutionProfile.new(
          name: data["name"] || data[:name] || merged.name,
          on_level: hashes,
          on_category: cats,
          warnings_as_errors: data.key?("warnings_as_errors") || data.key?(:warnings_as_errors) ? data["warnings_as_errors"] || data[:warnings_as_errors] : merged.warnings_as_errors,
          max_errors: data["max_errors"] || data[:max_errors] || merged.max_errors,
          console: data["console"] || data[:console] || merged.console,
          structured: data["structured"] || data[:structured] || merged.structured,
          suppression: data["suppression"] || data[:suppression] || merged.suppression,
        )
      end
      merged
    end

    # the diagnostics block explicitly declared (nil when none)
    def diagnostics_declared?
      @documents.any? { |document| !document.declaration.diagnostics.nil? }
    end

    # the source root: the first declared source_root (expanded) or the
    # sample directory
    def source_root
      document = @documents.find { |doc| doc.declaration.source_root }
      document ? File.expand_path(document.declaration.source_root, document.dir) : @sample
    end

    def kinds
      @kinds ||= begin
        loaded = GraphKinds.load(@kinds_path)
        unless loaded.schema_version.to_s.empty? || loaded.schema_version.to_s == SCHEMA_VERSION
          raise GraphConfigError.new(
            "models.yml: unsupported schema_version #{loaded.schema_version.inspect} " \
            "(this runner supports #{SCHEMA_VERSION.inspect})",
            origin: GraphOrigin.new(path: @kinds_path, line: 1),
          )
        end
        loaded
      end
    end

    def processors
      @processors ||= GraphCollection.new(key: :name).tap do |collection|
        @processors_file.processors.each { |declaration| collection << build_processor(declaration) }
      end
    end

    def inputs
      @inputs ||= begin
        collection = GraphCollection.new
        each_declaration(:data_sources) do |declaration, document|
          base_dir = document.declaration.source_root ?
            File.expand_path(document.declaration.source_root, document.dir) : document.dir
          add_input(collection, declaration, base_dir, nil, document.dir)
        end
        collection
      end
    end

    def processes
      @processes ||= begin
        collection = GraphCollection.new
        each_declaration(:processes) do |declaration, _document|
          process = build_process(declaration)
          if collection.key?(process.id)
            raise GraphConfigError.new("step id #{process.id.inspect} is declared twice",
                                       origin: declaration.origin)
          end
          collection << process
        end
        expanded.processes.each do |declaration|
          process = build_process(declaration)
          if collection.key?(process.id)
            raise GraphConfigError.new("step id #{process.id.inspect} is declared twice",
                                       origin: declaration.origin)
          end
          collection << process
        end
        collection
      end
    end

    def outputs
      @outputs ||= begin
        collection = GraphCollection.new
        each_declaration(:outputs) do |declaration, _document|
          output = build_output_process(declaration)
          if collection.key?(output.id)
            raise GraphConfigError.new("output id #{output.id.inspect} is declared twice",
                                       origin: declaration.origin)
          end
          collection << output
        end
        collection
      end
    end

    def model_targets
      @model_targets ||= begin
        collection = GraphCollection.new
        each_declaration(:models) do |declaration, _document|
          target = build_target(declaration)
          add_target(collection, target)
        end
        expanded.models.each do |declaration|
          target = build_target(declaration)
          add_target(collection, target)
        end
        collection
      end
    end

    def components
      @components ||= begin
        list = []
        each_declaration(:components) { |declaration, _document| list << declaration }
        list
      end
    end

    def expansions
      @expansions ||= begin
        list = []
        each_declaration(:expansions) { |declaration, _document| list << declaration }
        list
      end
    end

    def expanded
      @expanded ||= GraphExpander.new(components: components,
                                      expansions: expansions,
                                      inputs: inputs).expand
    end

    # --- the composed rendering / projection sections (#15) --------------

    def views
      @views ||= named_declarations(:views)
    end

    def layouts
      @layouts ||= named_declarations(:layouts)
    end

    def profiles
      @profiles ||= named_declarations(:profiles)
    end

    def parameters
      @parameters ||= named_declarations(:parameters)
    end

    def transforms
      @transforms ||= named_declarations(:transforms)
    end

    def projections
      @projections ||= named_declarations(:projections)
    end

    def variants
      @variants ||= begin
        merged = GraphRecord.new
        @documents.each do |document|
          data = document.declaration.variants
          merged = merged.merge(GraphRecord.from(data || {}))
        end
        merged.empty? ? nil : merged
      end
    end

    def site
      @site ||= begin
        found = nil
        @documents.each do |document|
          declaration = document.declaration.site
          found = declaration if declaration
        end
        found
      end
    end

    private

    def load_root(root)
      load_file(root)
      root_document = @documents.find { |doc| doc.path == root }
      return unless root_document && input_only?(root_document)

      %w[processes.yml output.yml].each do |name|
        sibling = File.join(root_document.dir, name)
        load_file(sibling) if File.exist?(sibling)
      end
    end

    # an input.yml root with no composition of its own picks up its sibling
    # processes.yml / output.yml (the single-config default)
    def input_only?(document)
      declaration = document.declaration
      declaration.data_sources && !declaration.data_sources.empty? &&
        (declaration.processes.nil? || declaration.processes.empty?) &&
        (declaration.outputs.nil? || declaration.outputs.empty?) &&
        (declaration.models.nil? || declaration.models.empty?) &&
        (declaration.components.nil? || declaration.components.empty?) &&
        (declaration.expansions.nil? || declaration.expansions.empty?) &&
        (declaration.includes.nil? || declaration.includes.empty?)
    end

    def load_file(path)
      return if @loaded_paths.include?(path)
      raise GraphConfigError, "config include cycle at #{path}" if @visiting.include?(path)

      @visiting << path
      text = read_config(path)
      declaration = parse_config(path, text)
      @schema_diagnostics.concat(GraphConfigSchema.new(path, text).diagnostics)
      document = GraphConfigDocument.new(path: path, declaration: declaration)
      positions = GraphConfigPositions.new(path, text)
      positions.assign(document)
      record_source_root_origin(path, declaration, positions)
      Array(document.declaration.includes).each do |include_path|
        load_file(File.expand_path(include_path, document.dir))
      end
      @documents << document
      @loaded_paths << path
      @visiting.delete(path)
    end

    def read_config(path)
      File.read(path)
    rescue SystemCallError => e
      raise GraphConfigError, "config file cannot be read: #{path}: #{e.message}"
    end

    def parse_config(path, text)
      Config::File.from_yaml(text)
    rescue Psych::SyntaxError => e
      origin = GraphOrigin.new(path: path, line: e.line)
      raise GraphConfigError.new(
        "invalid YAML: #{e.problem} (line #{e.line}, column #{e.column})",
        origin: origin
      )
    rescue Lutaml::Model::Error => e
      raise GraphConfigError.new("invalid config: #{e.message}",
                                origin: GraphOrigin.new(path: path))
    end

    def parse_processors(path)
      Config::ProcessorsFile.from_yaml(File.read(path))
    rescue StandardError => e
      raise GraphConfigError.new("processors.yml cannot be read: #{e.message}",
                                origin: GraphOrigin.new(path: path))
    end

    def validate_catalogue_version
      version = @processors_file.schema_version
      return if version.to_s.empty? || version.to_s == SCHEMA_VERSION

      raise GraphConfigError.new(
        "processors.yml: unsupported schema_version #{version.inspect} " \
        "(this runner supports #{SCHEMA_VERSION.inspect})",
        origin: GraphOrigin.new(path: @catalogue_path, line: 1),
      )
    end

    def record_source_root_origin(path, declaration, positions)
      return unless declaration.source_root && @source_root_origin.nil?

      @source_root_origin = GraphOrigin.new(
        path: path, line: positions.line_of_key("source_root"),
        section: "source_root"
      )
    end

    # a named section (views/layouts/profiles/parameters/transforms/
    # projections): lists append across includes, named entries merge
    # entry-by-entry (a later declaration of the same name replaces the
    # earlier one)
    def named_declarations(section)
      by_name = {}
      each_declaration(section) do |declaration, _document|
        key = declaration.name.to_s
        by_name[key] = declaration
      end
      collection = GraphCollection.new(key: :name)
      by_name.each_value { |declaration| collection << declaration }
      collection
    end

    def each_declaration(section)
      @documents.each do |document|
        declared = document.declaration.public_send(section)
        next unless declared

        declared.each { |declaration| yield declaration, document }
      end
    end

    # a data source is a model; a metanorma:collection@1 data source whose
    # file is a nested input.yml is a nested descriptor — its data sources
    # become children, qualified <descriptor-id>/<child-id>; the
    # descriptor's declared aliases and config attributes cascade to its
    # documents (a descriptor with a namesake child — the child whose id
    # equals the descriptor id — carries its own aliases on that document)
    def add_input(collection, declaration, base_dir, prefix, config_dir = nil,
                  inherited_aliases = [], inherited_attributes = nil)
      id = prefix ? "#{prefix}/#{declaration.id}" : declaration.id
      attributes = merge_attributes(inherited_attributes,
                                    declaration.config_attributes)
      aliases = merge_aliases(inherited_aliases, declaration.aliases)
      if declaration.kind == "metanorma:collection@1"
        path = declaration.file && File.expand_path(declaration.file, base_dir)
        unless path && File.exist?(path)
          raise GraphConfigError.new(
            "nested descriptor #{id.inspect}: file not found: #{path}",
            origin: declaration.origin
          )
        end
        @nested_visiting ||= []
        raise GraphConfigError, "nested descriptor cycle at #{path}" if @nested_visiting.include?(path)

        @nested_visiting << path
        @nested_descriptor_paths << path unless @nested_descriptor_paths.include?(path)
        nested_text = read_config(path)
        nested = parse_config(path, nested_text)
        @schema_diagnostics.concat(GraphConfigSchema.new(path, nested_text).diagnostics)
        GraphConfigPositions.new(path, nested_text).assign(
          GraphConfigDocument.new(path: path, declaration: nested)
        )
        nested_dir = File.dirname(path)
        nested_base = nested.source_root ? File.expand_path(nested.source_root, nested_dir) : nested_dir
        children = Array(nested.data_sources)
        namesake = children.find { |child| child.id.to_s == declaration.id.to_s }
        Array(children).each do |child|
          child_aliases = inherited_aliases
          child_aliases = aliases unless namesake && child.id.to_s != namesake.id.to_s
          add_input(collection, child, nested_base, id, nested_dir,
                    child_aliases, attributes)
        end
        @nested_visiting.pop
      else
        if collection.key?(id)
          raise GraphConfigError.new("data source id #{id.inspect} is declared twice",
                                     origin: declaration.origin)
        end
        collection << GraphInput.new(id: id, kind: declaration.kind,
                                     file: declaration.file, root: declaration.root,
                                     base_dir: base_dir, config_dir: config_dir,
                                     attributes: attributes,
                                     aliases: aliases,
                                     attach_to: declaration.attach_to,
                                     origin: declaration.origin)
      end
    end

    def merge_attributes(inherited, own)
      inherited_record = inherited.is_a?(GraphRecord) ? inherited : GraphRecord.from(inherited)
      own_record = own.is_a?(GraphRecord) ? own : GraphRecord.from(own)
      return own_record unless inherited_record

      inherited_record.merge(own_record)
    end

    def merge_aliases(inherited, own)
      (Array(inherited) + Array(own)).map(&:to_s).map(&:strip)
        .reject(&:empty?).uniq
    end

    def add_target(collection, target)
      if collection.key?(target.id)
        raise GraphConfigError.new("model target #{target.id.inspect} is declared twice",
                                   origin: target.origin)
      end
      collection << target
    end

    def build_processor(declaration)
      catalogue_origin = GraphOrigin.new(path: @catalogue_path)
      processor_class = Processor.for_name(declaration.name) or
        raise GraphConfigError.new(
          "processors.yml: no processor class for #{declaration.name.inspect}",
          origin: catalogue_origin
        )
      processor = processor_class.new(name: declaration.name, description: declaration.description)
      (declaration.method_declarations || {}).each do |method_name, method_hash|
        method_declaration = Config::Method.from_hash(method_hash)
        processor.add_method(build_method(processor, method_name, method_declaration))
      end
      processor
    end

    def build_method(processor, name, declaration)
      ProcessorMethod.new(
        processor: processor,
        name: name,
        description: declaration.description,
        inputs: build_inputs(declaration.input),
        output: build_output_port(processor, name, declaration.output),
        args: build_args(declaration.args)
      )
    end

    def build_inputs(ports)
      return [] unless ports

      ports.map do |port_name, port_hash|
        declaration = Config::Port.from_hash(port_hash)
        ProcessorInput.new(name: port_name, kinds: declaration.kind,
                           description: declaration.description,
                           optional: declaration.optional == true)
      end
    end

    def build_output_port(processor, method_name, outputs)
      outputs ||= {}
      unless outputs.size == 1
        raise GraphConfigError,
              "processors.yml: #{processor.name}.#{method_name} declares #{outputs.size} output ports " \
              "(a step produces one target)"
      end
      out_name, out_hash = outputs.first
      declaration = Config::Port.from_hash(out_hash)
      ProcessorOutput.new(name: out_name, kinds: declaration.kind,
                          description: declaration.description)
    end

    def build_args(arguments)
      return [] unless arguments

      arguments.map do |arg_name, arg_hash|
        build_argument(arg_name.to_s, arg_hash)
      end
    end

    def build_argument(name, declaration)
      declaration = Config::Argument.from_hash(declaration) unless declaration.is_a?(Config::Argument)
      properties = (declaration.properties || {}).each_with_object({}) do |(key, value), map|
        map[key.to_s] = build_argument(key.to_s, value)
      end
      ProcessorMethodArgument.new(name: name, type: declaration.type,
                                  default: declaration.default,
                                  values: declaration.allowed_values,
                                  description: declaration.description,
                                  collection: declaration.collection == true,
                                  properties: properties)
    end

    def build_process(declaration)
      processor = processors[declaration.processor] or
        raise GraphConfigError.new("processors.yml: no processor #{declaration.processor.inspect}",
                                   origin: declaration.origin)
      method = processor.method(declaration.processor_method) or
        raise GraphConfigError.new("processors.yml: no method #{declaration.processor}.#{declaration.processor_method}",
                                   origin: declaration.origin)
      input = resolve_expansion_tokens(declaration.input)
      GraphProcess.new(id: declaration.id, processor: processor, method: method,
                       input: GraphRecord.from(input),
                       args: method.resolve_args(GraphRecord.from(declaration.args)),
                       output: declaration.output, origin: declaration.origin)
    end

    def resolve_expansion_tokens(input)
      return input unless input

      input.each_with_object({}) do |(port, value), memo|
        memo[port] = resolve_expansion_value(value)
      end
    end

    def resolve_expansion_value(value)
      case value
      when String
        if value.start_with?("$expansion.")
          parts = value.split(".")
          unless parts.size == 3
            raise GraphConfigError, "bad expansion reference #{value.inspect}"
          end

          targets = expanded.output(parts[1], parts[2])
          raise GraphConfigError, "unknown expansion output #{value.inspect}" if targets.nil?

          targets
        else
          value
        end
      when Array
        value.flat_map { |item| Array(resolve_expansion_value(item)) }
      else
        value
      end
    end

    def build_output_process(declaration)
      processor = processors[declaration.processor] or
        raise GraphConfigError.new("processors.yml: no processor #{declaration.processor.inspect}",
                                   origin: declaration.origin)
      method = processor.method(declaration.processor_method) or
        raise GraphConfigError.new("processors.yml: no method #{declaration.processor}.#{declaration.processor_method}",
                                   origin: declaration.origin)
      GraphOutput.new(id: declaration.id, processor: processor, method: method,
                      input: GraphRecord.from(declaration.input),
                      args: method.resolve_args(GraphRecord.from(declaration.args)),
                      origin: declaration.origin)
    end

    def build_target(declaration)
      children = (declaration.children || []).map { |child| build_target(child) }
      GraphTarget.new(declaration.id, declaration.kind, children: children,
                      attributes: GraphRecord.from(declaration.config_attributes),
                      aliases: declaration.aliases,
                      origin: declaration.origin)
    end
  end
end
