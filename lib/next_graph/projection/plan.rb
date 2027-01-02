# frozen_string_literal: true

require "psych"
require "date"

module NextGraph
  module Projection
    # The build-level projection plan (#13/#15/#29): collects the projection
    # definitions declared by the composed build configuration
    # (resolver.projections) and by the rendering configurations the graph's
    # data sources declare (file:yaml views declarations), binds the
    # configuration's variants / parameter defaults and profiles, validates
    # every definition statically (`validate_diagnostics`), and evaluates
    # each against the collection graphs the build produced (`evaluate`).
    class Plan
      attr_reader :resolver, :workspace

      # binds a definition's declared parameters from the configuration's
      # variants, then the configuration's parameter defaults; a parameter
      # with no bound value resolves from its own declared default in the
      # evaluator. Variant-axis aliases (amendment_state ↔ amendment) bind
      # either spelling of the configuration variant. Shared with the
      # collection-site locale-variant bridge so both bind identically.
      def self.bindings_for(definition, variants, defaults)
        Array(definition.parameters).each_with_object({}) do |parameter, map|
          name = parameter.name.to_s
          next if name.empty?

          value = variant_axis_value(name, variants)
          if value.nil? || value.to_s.empty?
            value = variant_axis_value(name, defaults)
          end
          map[name] = value.to_s unless value.nil? || value.to_s.empty?
        end
      end

      def self.variant_axis_value(name, source)
        value = source[name]
        return value unless value.nil? || value.to_s.empty?

        axis = VariantAxes.canonical_field(name)
        return nil unless axis

        VariantAxes.names_for(axis).each do |candidate|
          candidate_value = source[candidate]
          return candidate_value unless candidate_value.nil? || candidate_value.to_s.empty?
        end
        nil
      end

      def initialize(resolver:, workspace: nil)
        @resolver = resolver
        @workspace = workspace
        @declaration_diagnostics = {}
      end

      # the declared projection definitions with their configuration context
      def declarations
        @declarations ||= config_declarations + rendering_configuration_declarations
      end

      # static validation before the build runs (no graph needed): unknown
      # fields/operators/transforms/artifact kinds/profiles, invalid path
      # templates, invalid parameter bindings, invalid fidelity contracts
      # and duplicate definition names
      def validate_diagnostics
        diagnostics = []
        seen = {}
        declarations.each do |declaration|
          if seen.key?(declaration.name)
            diagnostics << duplicate_diagnostic(declaration,
                                                seen[declaration.name])
          end
          seen[declaration.name] ||= declaration
          diagnostics.concat(validate_declaration(declaration))
        end
        diagnostics
      end

      # evaluate every declaration against the collection graphs in the
      # built target store (or an explicit list of graph models); when a
      # result cache is given (#17), a clean cached evaluation whose
      # cache_key is unchanged is hydrated instead of re-evaluated
      def evaluate(store: nil, graphs: nil, cache: nil)
        graph_models = graphs || collection_graph_models(store)
        return [] if graph_models.empty?

        declarations.each_with_object([]) do |declaration, evaluations|
          next unless validate_declaration(declaration).none?(&:error?)

          evaluations.concat(evaluate_declaration(declaration, graph_models,
                                                  cache))
        end
      end

      private

      def validate_declaration(declaration)
        @declaration_diagnostics[declaration.object_id] ||= Evaluator.new(
          definition: declaration.definition,
          parameters: declaration.bindings,
          profiles: declaration.profiles,
        ).validate
      end

      # --- declarations ----------------------------------------------------

      def config_declarations
        profiles = profiles_map(@resolver.profiles)
        variants = variants_hash(@resolver.variants)
        defaults = parameter_defaults(@resolver.parameters)
        Array(@resolver.projections).map do |definition|
          Declaration.new(
            definition: definition,
            source: Declaration::SOURCE_CONFIG,
            bindings: self.class.bindings_for(definition, variants, defaults),
            profiles: profiles,
          )
        end
      end

      def rendering_configuration_declarations
        rendering_configurations.flat_map do |entry|
          declaration = entry[:declaration]
          profiles = profiles_map(declaration.profiles)
          variants = variants_hash(declaration.variants)
          defaults = parameter_defaults(declaration.parameters)
          Array(declaration.projections).map do |definition|
            Declaration.new(
              definition: definition,
              source: Declaration::SOURCE_RENDERING,
              bindings: self.class.bindings_for(definition, variants, defaults),
              profiles: profiles,
            )
          end
        end
      end

      # the rendering configuration data sources: a `file:yaml` input whose
      # YAML declares the rendering configuration's views and outputs (the
      # same discovery the build's lineage uses); parsed through the typed
      # Config::File model with its declaration origins assigned
      def rendering_configurations
        @rendering_configurations ||= begin
          config_paths = @resolver.config_document_paths.map do |path|
            File.expand_path(path.to_s)
          end
          seen = {}
          @resolver.inputs.filter_map do |input|
            next unless input.kind.to_s == "file:yaml"
            next unless input.file

            path = resolve_input_path(input)
            next unless path && File.file?(path)

            expanded = File.expand_path(path)
            next if seen[expanded] || config_paths.include?(expanded)

            seen[expanded] = true
            load_rendering_configuration(expanded)
          end.compact
        end
      end

      def load_rendering_configuration(path)
        text = File.read(path)
        # most file:yaml inputs are document data, not rendering
        # configurations; skip the YAML parse unless a declaration key is
        # present at all
        unless text.include?("projections") ||
            (text.include?("outputs") && text.include?("views"))
          return nil
        end

        data = Psych.safe_load(text, permitted_classes: [Date, Time],
                               aliases: false)
        return nil unless data.is_a?(Hash)
        return nil unless data["projections"].is_a?(Array) ||
                          (data["outputs"].is_a?(Array) &&
                           data["views"].is_a?(Array))

        declaration = Config::File.from_yaml(text)
        document = GraphConfigDocument.new(path: path, declaration: declaration)
        GraphConfigPositions.new(path, text).assign(document)
        { path: path, declaration: declaration }
      rescue Psych::Exception, SystemCallError, Lutaml::Model::Error
        nil
      end

      def resolve_input_path(input)
        if @workspace
          @workspace.resolve_data_path(input.file, input.base_dir,
                                       input.config_dir)
        else
          sample = File.dirname(@resolver.config_document_paths.first.to_s)
          base = input.base_dir || @resolver.source_root || sample
          path = File.expand_path(input.file, base)
          return path if File.exist?(path)

          if input.config_dir
            beside = File.expand_path(input.file, input.config_dir)
            return beside if File.exist?(beside)
          end
          local = File.expand_path(input.file, sample)
          File.exist?(local) ? local : path
        end
      end

      # --- evaluation ------------------------------------------------------

      def collection_graph_models(store)
        return [] unless store

        store.select do |model|
          model.respond_to?(:content) && collection_graph?(model.content)
        end
      end

      def collection_graph?(content)
        defined?(Metanorma::Document::Collection::Graph) &&
          content.is_a?(Metanorma::Document::Collection::Graph)
      end

      def evaluate_declaration(declaration, graph_models, cache = nil)
        evaluations = graph_models.map do |model|
          evaluator = Evaluator.new(
            definition: declaration.definition,
            graph: model.content,
            parameters: declaration.bindings,
            profiles: declaration.profiles,
          )
          key = cache ? evaluator.selection_cache_key : nil
          cached = cache ? cache.read(key, declaration: declaration,
                                          graph_id: model.id) : nil
          next cached if cached

          result = evaluator.evaluate
          evaluation = Evaluation.new(declaration: declaration, graph_id: model.id,
                                      result: result)
          if cache && evaluation.diagnostics.empty? &&
             evaluation.cache_key.to_s == key.to_s
            cache.write(key, evaluation)
          end
          evaluation
        end
        return evaluations if evaluations.size == 1

        matched = evaluations.reject do |evaluation|
          evaluation.output_model.entries.empty? &&
            evaluation.diagnostics.any? do |diagnostic|
              diagnostic.code == "mxg:projection/empty-selection"
            end
        end
        matched.empty? ? [evaluations.first] : matched
      end

      # --- configuration context -------------------------------------------

      def profiles_map(profiles)
        Array(profiles).each_with_object({}) do |profile, map|
          name = profile.name.to_s
          next if name.empty?

          map[name] = GraphCanonical.value(profile.to_hash)
        end
      end

      def variants_hash(variants)
        value = GraphCanonical.value(variants)
        return {} unless value.is_a?(Hash)

        value.each_with_object({}) do |(key, item), map|
          map[key.to_s] = item
        end
      end

      def parameter_defaults(parameters)
        Array(parameters).each_with_object({}) do |parameter, map|
          name = parameter.name.to_s
          next if name.empty?

          default = parameter.default
          map[name] = default.to_s unless default.nil? || default.to_s.empty?
        end
      end

      # a definition's declared parameters bound from the configuration's
      # variants, then the configuration's parameter defaults; see
      # Plan.bindings_for

      def duplicate_diagnostic(declaration, first)
        GraphDiagnostic.error(
          "projection definition #{declaration.name.inspect} is declared twice " \
          "(#{first.source} and #{declaration.source})",
          code: "mxg:projection/duplicate-definition",
          params: { "name" => declaration.name,
                    "sources" => [first.source, declaration.source] },
          remediation: "declare each projection definition name once",
          channel: "projection",
          origin: declaration.origin,
        )
      end
    end
  end
end
