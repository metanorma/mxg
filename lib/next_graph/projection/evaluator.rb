# frozen_string_literal: true

module NextGraph
  module Projection
    # The projection evaluator (#29): pure, deterministic evaluation
    #   (graph, definition, parameter bindings, profiles)
    #     → (OutputModel, Diagnostics, Lineage).
    # It selects nodes with the typed query, composes the entries (order,
    # include/exclude, context, subtree collapse), applies the registered
    # derive transforms, binds label/presentation profiles, assigns the
    # emit routes and reports unresolved queries, empty selections and
    # duplicate/ambiguous layout paths as diagnostics.
    class Evaluator
      VARIANT_FIELDS = Predicate::VARIANT_FIELDS
      PLACEHOLDERS = %w[
        slug id kind ancestor_path edition locale script language stage
        amendment direction
      ].freeze

      attr_reader :definition, :graph, :parameters, :profiles, :bindings

      def initialize(definition:, graph: nil, nodes: nil, parameters: {},
                     profiles: {})
        @definition = definition
        @graph = graph
        @raw_nodes = nodes
        @parameters = parameters || {}
        @profiles = profiles || {}
        @bindings = {}
      end

      def evaluate
        diagnostics = []
        resolve_bindings(diagnostics)
        validate_query(diagnostics)
        validate_compose(diagnostics)
        validate_derives(diagnostics)
        validate_emissions(diagnostics)
        validate_presentations(diagnostics)
        validate_label(diagnostics)

        nodes = load_nodes(diagnostics)
        query = @definition.select
        selected = query ? select_nodes(query, nodes, diagnostics) : []
        composed = compose_nodes(selected)
        entries = composed.map { |node| entry_for(node, nodes) }
        entries = apply_derives(entries, nodes, diagnostics)
        emissions = build_emissions(entries, diagnostics)

        output_model = OutputModel.new(
          name: @definition.name,
          entries: entries,
          emissions: emissions,
          label: @definition.label&.report,
          presentations: Array(@definition.present).map(&:report),
          parameters: @bindings,
          fidelity: @definition.fidelity&.report,
          stages: stages,
        )
        Result.new(
          output_model: output_model, diagnostics: diagnostics,
          parameters: @bindings, lineage: lineage_for(output_model)
        )
      end

      private

      def error(message, code:, params: nil, remediation: nil)
        GraphDiagnostic.error(
          message, code: code, params: params, remediation: remediation,
          channel: "projection",
        )
      end

      # --- parameters ------------------------------------------------------

      def resolve_bindings(diagnostics)
        declared = Array(@definition.parameters).each_with_object({}) do |parameter, map|
          map[parameter.name.to_s] = parameter
        end
        provided = @parameters.each_with_object({}) do |(key, value), map|
          map[key.to_s] = value
        end
        (provided.keys - declared.keys).each do |name|
          diagnostics << error(
            "unknown projection parameter #{name.inspect}",
            code: "mxg:projection/unknown-parameter",
            params: { "parameter" => name },
            remediation: "declare the parameter under parameters:",
          )
        end
        declared.each do |name, parameter|
          value = parameter.resolve(provided[name])
          next if value.nil?

          constraint = parameter.constraint_error(value)
          if constraint
            diagnostics << error(
              constraint,
              code: "mxg:projection/invalid-parameter",
              params: { "parameter" => name, "value" => value.to_s },
            )
          else
            @bindings[name] = value.to_s
          end
        end
      end

      # variant fields from query predicates plus parameter bindings (a
      # binding resolves against the graph as a variant filter; the query's
      # own variant predicate takes precedence)
      def effective_variant_filter(query)
        filter = query.variant_filter
        VARIANT_FIELDS.each do |field|
          next if filter.key?(field)

          value = @bindings[field]
          filter[field] = value.to_s unless value.nil? || value.to_s.empty?
        end
        filter
      end

      # --- definition validation ------------------------------------------

      def validate_query(diagnostics)
        query = @definition.select
        unless query
          diagnostics << error(
            "projection definition declares no select stage",
            code: "mxg:projection/missing-select",
            remediation: "add a select: query",
          )
          return
        end

        Array(query.predicates).each do |predicate|
          field = predicate.field.to_s
          if field.empty?
            diagnostics << error(
              "projection predicate has no field",
              code: "mxg:projection/unknown-field",
              params: { "field" => field },
            )
          elsif !Predicate.supported_field?(field)
            diagnostics << error(
              "unsupported projection predicate field #{field.inspect}",
              code: "mxg:projection/unknown-field",
              params: { "field" => field },
              remediation: "use id, kind, title, anchor, address, content_hash, metadata.<key> or a variant field",
            )
          elsif !predicate.operator_valid?
            diagnostics << error(
              "unsupported projection predicate operator #{predicate.operator.inspect} " \
              "(supported: #{Predicate::OPERATORS.join(', ')})",
              code: "mxg:projection/invalid-predicate",
              params: { "operator" => predicate.operator.to_s, "field" => field },
            )
          end
        end
      end

      def validate_compose(diagnostics)
        compose = @definition.compose
        return unless compose

        return if Compose::ORDERS.include?(compose.order.to_s)

        diagnostics << error(
          "unsupported compose order #{compose.order.inspect} " \
          "(supported: #{Compose::ORDERS.join(', ')})",
          code: "mxg:projection/invalid-compose",
          params: { "order" => compose.order.to_s },
        )
      end

      def validate_derives(diagnostics)
        Array(@definition.derives).each do |derive|
          klass = Transforms.lookup(derive.name)
          unless klass
            diagnostics << error(
              "unknown derive transform #{derive.name.inspect} " \
              "(registered: #{Transforms.names.join(', ')})",
              code: "mxg:projection/unknown-transform",
              params: { "transform" => derive.name.to_s },
            )
            next
          end
          parameters = (derive.parameters || {}).keys.map(&:to_s)
          unknown = parameters - klass::PARAMETERS
          next if unknown.empty?

          diagnostics << error(
            "transform #{derive.name.inspect} has unknown parameter(s) #{unknown.join(', ')} " \
            "(accepted: #{klass::PARAMETERS.join(', ')})",
            code: "mxg:projection/unknown-transform-parameter",
            params: { "transform" => derive.name.to_s, "parameters" => unknown },
          )
        end
      end

      def validate_emissions(diagnostics)
        Array(@definition.emits).each do |emit|
          validate_artifact_kind(emit.kind, diagnostics)
          validate_profile(emit.profile, diagnostics)
          template = emit.path_template.to_s
          next if template.empty?

          unknown = template.scan(/\{([^}]+)\}/).flatten.uniq - PLACEHOLDERS
          next if unknown.empty?

          diagnostics << error(
            "emit path_template #{template.inspect} has unknown placeholder(s) #{unknown.join(', ')}",
            code: "mxg:projection/invalid-path-template",
            params: { "template" => template, "placeholders" => unknown },
            remediation: "use #{PLACEHOLDERS.map { |key| "{#{key}}" }.join(', ')}",
          )
        end
      end

      def validate_presentations(diagnostics)
        Array(@definition.present).each do |binding|
          validate_artifact_kind(binding.kind, diagnostics) unless binding.kind.to_s.empty?
          validate_profile(binding.profile, diagnostics)
        end
      end

      def validate_label(diagnostics)
        validate_profile(@definition.label&.profile, diagnostics)
      end

      def validate_artifact_kind(kind, diagnostics)
        return if !kind.to_s.empty? && ArtifactKinds.lookup(kind)

        diagnostics << error(
          "unknown artifact kind #{kind.inspect} " \
          "(registered: #{ArtifactKinds.names.join(', ')})",
          code: "mxg:projection/unknown-artifact-kind",
          params: { "kind" => kind.to_s },
          remediation: "register the artifact kind or use a registered kind",
        )
      end

      def validate_profile(profile, diagnostics)
        name = profile.to_s
        return if name.empty?
        return if @profiles.empty? || @profiles.key?(name) || @profiles.key?(name.to_sym)

        diagnostics << error(
          "unresolved profile #{name.inspect} in the projection definition",
          code: "mxg:projection/unresolved-profile",
          params: { "profile" => name },
        )
      end

      # --- select / compose ------------------------------------------------

      def load_nodes(diagnostics)
        raw = @raw_nodes || (@graph ? @graph.nodes : [])
        raw.filter_map do |node|
          begin
            Node.new(node, graph: @graph)
          rescue GraphResolutionError, ArgumentError => e
            diagnostics << error(
              "node cannot join the projection: #{e.message}",
              code: "mxg:projection/unknown-node-family",
              params: { "node" => node.inspect[0, 120] },
            )
            nil
          end
        end
      end

      def select_nodes(query, nodes, diagnostics)
        filter = effective_variant_filter(query)
        selected = nodes.select { |node| query.matches?(node, effective_variant: filter) }
        if selected.empty?
          diagnostics << error(
            "projection select matched no nodes",
            code: "mxg:projection/empty-selection",
            params: query_params(query, filter),
            remediation: "check the query kind/ids/predicates and variant parameter bindings",
          )
        end
        selected
      end

      def query_params(query, filter)
        {
          "kind" => query.kind.to_s,
          "ids" => Array(query.ids),
          "ancestor_kinds" => Array(query.ancestor_kinds),
          "variant" => filter,
        }.compact
      end

      def compose_nodes(selected)
        compose = @definition.compose
        nodes = selected
        if compose
          include_kinds = Array(compose.include_kinds).map(&:to_s).reject(&:empty?)
          exclude_kinds = Array(compose.exclude_kinds).map(&:to_s).reject(&:empty?)
          nodes = nodes.select { |node| include_kinds.empty? || include_kinds.include?(node.kind) }
          nodes = nodes.reject { |node| exclude_kinds.include?(node.kind) }
          collapse_kinds = Array(compose.collapse_kinds).map(&:to_s).reject(&:empty?)
          unless collapse_kinds.empty?
            selected_ids = nodes.map(&:id)
            nodes = nodes.reject do |node|
              node.ancestors.any? do |ancestor|
                selected_ids.include?(ancestor.id.to_s) &&
                  collapse_kinds.include?(ancestor.kind.to_s)
              end
            end
          end
          if compose.order.to_s == "spine"
            nodes = nodes.each_with_index
                         .sort_by { |node, index| [node.level, index] }
                         .map(&:first)
          end
        end
        nodes
      end

      def entry_for(node, all_nodes)
        context = @definition.compose.nil? || @definition.compose.context_enabled?
        ancestors = context ? ancestor_hashes(node, all_nodes) : []
        Entry.new(
          id: node.id, kind: node.kind, family: node.family&.name.to_s,
          address: node.address, title: node.title, variant: node.variants,
          aliases: node.aliases,
          content_hash: node.contract.content_hash,
          attributes: node.attributes,
          ancestors: ancestors,
          relations: node.contract.relations.map(&:to_report),
        )
      end

      def ancestor_hashes(node, all_nodes)
        node.ancestors.map do |ancestor|
          wrapped = all_nodes.find { |item| item.id == ancestor.id.to_s }
          if wrapped
            {
              "id" => wrapped.id, "kind" => wrapped.kind,
              "title" => wrapped.title, "address" => wrapped.address,
            }
          else
            {
              "id" => ancestor.id.to_s, "kind" => ancestor.kind.to_s,
              "title" => ancestor.title.to_s,
            }
          end
        end
      end

      # --- derive ----------------------------------------------------------

      def apply_derives(entries, nodes, diagnostics)
        result = entries
        Array(@definition.derives).each do |derive|
          klass = Transforms.lookup(derive.name)
          next unless klass

          parameters = GraphDiagnosticReport.record_value(
            GraphRecord.from(derive.parameters || {})
          )
          begin
            transform = klass.new(parameters: parameters)
            context = TransformContext.new(nodes: nodes, entries: result)
            result = transform.apply(result, context)
          rescue ArgumentError => e
            diagnostics << error(
              "transform #{derive.name.inspect}: #{e.message}",
              code: "mxg:projection/invalid-transform-parameter",
              params: { "transform" => derive.name.to_s },
            )
          end
        end
        result
      end

      # --- emit ------------------------------------------------------------

      def build_emissions(entries, diagnostics)
        Array(@definition.emits).filter_map do |emit|
          kind = ArtifactKinds.lookup(emit.kind)
          next unless kind

          template = emit.path_template.to_s.empty? ? "{slug}.html" : emit.path_template.to_s
          routes = entries.map do |entry|
            Route.new(entry_id: entry.id, path: render_path(template, entry))
          end
          duplicate_routes(routes).each do |path, list|
            diagnostics << error(
              "duplicate route #{path.inspect} for entries #{list.map(&:entry_id).join(', ')}",
              code: "mxg:projection/duplicate-route",
              params: { "path" => path, "entries" => list.map(&:entry_id) },
              remediation: "adjust the layout path_template or select fewer entries per route",
            )
          end
          Emission.new(
            kind: kind.name, layout: emit.layout.to_s,
            destination: emit.destination, profile: emit.profile,
            path_template: template, routes: routes,
          )
        end
      end

      def duplicate_routes(routes)
        routes.group_by(&:path).select { |_, list| list.size > 1 }
      end

      def render_path(template, entry)
        values = {
          "slug" => slug(entry.title.empty? ? entry.id : entry.title),
          "id" => entry.id,
          "kind" => entry.kind,
          "ancestor_path" => entry.ancestors.map do |ancestor|
            slug(ancestor["title"].to_s.empty? ? ancestor["id"].to_s : ancestor["title"].to_s)
          end.join("/"),
        }
        VARIANT_FIELDS.each { |field| values[field] = entry.variant_value(field) }
        template.gsub(/\{([^}]+)\}/) do
          key = Regexp.last_match(1).to_s
          values[key].to_s
        end
      end

      def slug(text)
        value = text.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
        value.empty? ? "entry" : value
      end

      # --- output ----------------------------------------------------------

      def stages
        stages = ["select"]
        stages << "compose" if @definition.compose
        stages << "derive" unless Array(@definition.derives).empty?
        stages << "label" if @definition.label
        stages << "present" unless Array(@definition.present).empty?
        stages << "emit" unless Array(@definition.emits).empty?
        stages
      end

      def lineage_for(output_model)
        profile_lineage = {}
        @profiles.each do |name, value|
          profile_lineage[name.to_s] = GraphCanonical.value(value)
        end
        {
          "schema_version" => "1",
          "projection" => {
            "name" => @definition.name.to_s,
            "schema_version" => @definition.schema_version.to_s,
            "sha256" => GraphCanonical.digest(@definition.report),
          },
          "parameters" => @bindings,
          "profiles" => profile_lineage,
          "node_set" => output_model.entries.map do |entry|
            {
              "id" => entry.id, "kind" => entry.kind,
              "address" => entry.address, "variant" => entry.variant,
            }
          end,
          "emissions" => output_model.emissions.map do |emission|
            {
              "kind" => emission.kind, "layout" => emission.layout,
              "routes" => emission.routes.map(&:report),
            }
          end,
        }
      end
    end
  end
end
