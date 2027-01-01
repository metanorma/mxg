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
      VARIANT_FIELDS = VariantAxes::FIELDS
      PLACEHOLDERS = (
        %w[slug title_slug id kind root root_id ancestor_path group
           group_slug index] +
        VariantAxes::FIELDS + VariantAxes::ALIASES.keys
      ).uniq.freeze

      attr_reader :definition, :graph, :parameters, :profiles, :bindings, :pins

      def initialize(definition:, graph: nil, nodes: nil, parameters: {},
                     profiles: {}, pins: [])
        @definition = definition
        @graph = graph
        @raw_nodes = nodes
        @parameters = parameters || {}
        @profiles = profiles || {}
        @bindings = {}
        @pins = Array(pins).map { |pin| normalize_pin(pin) }
      end

      # definition-only validation: every stage's declarations and references
      # (no graph needed) — parameters, query fields/operators, compose,
      # transforms, artifact kinds, profiles, path templates, pins and the
      # fidelity contract
      def validate
        diagnostics = []
        resolve_bindings(diagnostics)
        validate_query(diagnostics)
        validate_compose(diagnostics)
        validate_derives(diagnostics)
        validate_emissions(diagnostics)
        validate_presentations(diagnostics)
        validate_label(diagnostics)
        validate_pins(diagnostics)
        validate_fidelity_contract(diagnostics)
        diagnostics
      end

      def evaluate
        diagnostics = validate

        nodes = load_nodes(diagnostics)
        query = @definition.select
        selected = query ? select_nodes(query, nodes, diagnostics) : []
        composed = compose_nodes(selected)
        cache_node_set = node_set_for(composed)
        entries = composed.map { |node| entry_for(node, nodes) }
        entries = apply_derives(entries, nodes, diagnostics)
        pin_reports = resolve_pins(entries, nodes, diagnostics)
        derived_views = collect_derived_views(diagnostics)
        check_fidelity(entries, nodes, diagnostics)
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
          amendments: derived_views&.amendments,
          locale_variants: derived_views&.locale_variants,
          formulas: derived_views&.formulas,
        )
        Result.new(
          output_model: output_model, diagnostics: diagnostics,
          parameters: @bindings,
          lineage: lineage_for(output_model, pin_reports, cache_node_set)
        )
      end

      # The cache key the evaluation will carry (#17), computed from the
      # definition, bindings, profiles and the selected/composed node set
      # without running the derive/label/present/emit stages. It is
      # identical to the lineage cache_key of `evaluate`, so a projection
      # result cache can answer a hit before evaluating.
      def selection_cache_key
        diagnostics = validate
        nodes = load_nodes(diagnostics)
        query = @definition.select
        selected = query ? select_nodes(query, nodes, diagnostics) : []
        composed = compose_nodes(selected)
        cache_key_for(projection_lineage_report, profile_lineage_report,
                      node_set_for(composed))
      end

      private

      def error(message, code:, params: nil, remediation: nil)
        GraphDiagnostic.error(
          message, code: code, params: params, remediation: remediation,
          channel: "projection", origin: origin,
        )
      end

      def warning(message, code:, params: nil, remediation: nil)
        GraphDiagnostic.warning(
          message, code: code, params: params, remediation: remediation,
          channel: "projection", origin: origin,
        )
      end

      # the declaration's origin position (from the config loader), when set
      def origin
        @definition.respond_to?(:origin) ? @definition.origin : nil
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
      # binding resolves against the graph as a variant filter; variant-axis
      # aliases such as amendment_state bind the canonical amendment field;
      # the query's own variant predicate takes precedence)
      def effective_variant_filter(query)
        filter = query.variant_filter
        bindings = VariantAxes.filter_from_bindings(@bindings)
        VARIANT_FIELDS.each do |field|
          next if filter.key?(field)

          value = bindings[field]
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

      # a projection pin is a RevisionPin (or a PinnedReference wrapping one);
      # a plain mapping (address/edition/content hash, or a typed formula /
      # vocabulary identity) is read through the lutaml-model mapping
      def validate_pins(diagnostics)
        @pins.each_with_index do |pin, index|
          next if valid_pin?(pin)

          diagnostics << error(
            "projection pin #{index + 1} is not a revision pin " \
            "(got #{pin.class})",
            code: "mxg:projection/invalid-pin",
            params: { "index" => index + 1 },
            remediation: "declare pins as address, edition and optional content hash",
          )
        end
      end

      def valid_pin?(pin)
        pin.is_a?(RevisionPin) || pin.is_a?(PinnedReference)
      end

      def normalize_pin(pin)
        return pin unless pin.is_a?(Hash)

        RevisionPin.from_hash(pin)
      rescue Lutaml::Model::Error, ArgumentError
        pin
      end

      def validate_fidelity_contract(diagnostics)
        fidelity = @definition.fidelity
        return unless fidelity

        unknown_preserves = Array(fidelity.preserves).map(&:to_s) - Fidelity::PRESERVES
        unless unknown_preserves.empty?
          diagnostics << error(
            "unsupported fidelity preserves dimension(s) #{unknown_preserves.join(', ')} " \
            "(supported: #{Fidelity::PRESERVES.join(', ')})",
            code: "mxg:projection/invalid-fidelity",
            params: { "section" => "preserves", "values" => unknown_preserves },
            remediation: "declare only supported fidelity dimensions",
          )
        end
        unknown_allows = Array(fidelity.allows).map(&:to_s) - Fidelity::ALLOWS
        return if unknown_allows.empty?

        diagnostics << error(
          "unsupported fidelity allows reshaping(s) #{unknown_allows.join(', ')} " \
          "(supported: #{Fidelity::ALLOWS.join(', ')})",
          code: "mxg:projection/invalid-fidelity",
          params: { "section" => "allows", "values" => unknown_allows },
          remediation: "declare only supported fidelity reshapings",
        )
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
        return if @profiles.key?(name) || @profiles.key?(name.to_sym)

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
        @derived_view_results = []
        Array(@definition.derives).each do |derive|
          klass = Transforms.lookup(derive.name)
          next unless klass

          parameters = resolve_derive_parameters(derive.parameters)
          begin
            transform = klass.new(parameters: parameters)
            context = TransformContext.new(nodes: nodes, entries: result)
            result = transform.apply(result, context)
            if transform.is_a?(DerivedViewTransform)
              view = transform.derived_view(result, context)
              @derived_view_results << view if view
            end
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

      # a derive parameter may bind a projection parameter by reference:
      # `${edition}` / `${amendment_state}` resolve from the parameter bindings
      def resolve_derive_parameters(raw)
        parameters = GraphDiagnosticReport.record_value(
          GraphRecord.from(raw || {})
        )
        return parameters unless parameters.is_a?(Hash)

        parameters.each_with_object({}) do |(key, value), map|
          map[key] = resolve_derive_value(value)
        end
      end

      def resolve_derive_value(value)
        return value unless value.is_a?(String)

        match = value.match(/\A\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))\z/)
        return value unless match

        name = match[1] || match[2]
        bound = @bindings[name]
        bound.nil? || bound.to_s.empty? ? value : bound
      end

      # collect the OutputModel-level derived views contributed by transforms
      # (amendment-state fold / RoU, locale-variant routing and parity,
      # formula evaluations at usage)
      def collect_derived_views(diagnostics)
        results = Array(@derived_view_results)
        return nil if results.empty?

        views = DerivedViews.from_results(results)
        diagnostics.concat(views.diagnostics)
        views
      end

      # --- fidelity --------------------------------------------------------

      # verify the OutputModel against the definition's declared fidelity
      # contract: what it promises to preserve must still hold after
      # selection, composition and the derives
      def check_fidelity(entries, nodes, diagnostics)
        fidelity = @definition.fidelity
        return unless fidelity

        check_fidelity_ids(entries, diagnostics) if fidelity.preserves?("ids")
        check_fidelity_addresses(entries, diagnostics) if fidelity.preserves?("addresses")
        check_fidelity_anchors(entries, nodes, diagnostics) if fidelity.preserves?("anchors")
        check_fidelity_links(entries, nodes, diagnostics) if fidelity.preserves?("links")
        check_fidelity_titles(entries, diagnostics) if fidelity.preserves?("titles")
        check_fidelity_variants(entries, diagnostics) if fidelity.preserves?("variants")
        check_fidelity_semantics(entries, diagnostics) if fidelity.preserves?("semantics")
      end

      def check_fidelity_ids(entries, diagnostics)
        entries.each do |entry|
          next unless entry.id.to_s.empty?

          diagnostics << error(
            "projection fidelity violation: entry has no id",
            code: "mxg:projection/fidelity-violation",
            params: { "dimension" => "ids" },
          )
        end
        entries.map(&:id).tally.each do |id, count|
          next if id.to_s.empty? || count < 2

          diagnostics << error(
            "projection fidelity violation: entry id #{id.inspect} appears #{count} times",
            code: "mxg:projection/fidelity-violation",
            params: { "dimension" => "ids", "entry" => id, "count" => count },
            remediation: "keep node identities unique in the OutputModel",
          )
        end
      end

      def check_fidelity_addresses(entries, diagnostics)
        entries.each do |entry|
          next unless entry.address.to_s.empty?

          diagnostics << error(
            "projection fidelity violation: entry #{entry.id.inspect} has no address",
            code: "mxg:projection/fidelity-violation",
            params: { "dimension" => "addresses", "entry" => entry.id },
          )
        end
      end

      def check_fidelity_anchors(entries, nodes, diagnostics)
        by_id = {}
        nodes.each { |node| by_id[node.id.to_s] ||= node }
        entries.each do |entry|
          node = by_id[entry.id]
          next unless node

          expected = node.metadata_value("anchor").to_s
          next if expected.empty?

          actual = entry.attributes["anchor"].to_s
          actual = entry.attributes[:anchor].to_s if actual.empty?
          next if actual == expected

          diagnostics << error(
            "projection fidelity violation: anchor #{expected.inspect} of entry " \
            "#{entry.id.inspect} was not preserved",
            code: "mxg:projection/fidelity-violation",
            params: { "dimension" => "anchors", "entry" => entry.id,
                      "anchor" => expected },
            remediation: "preserve the node's authored anchor in the entry attributes",
          )
        end
      end

      def check_fidelity_links(entries, nodes, diagnostics)
        references = {}
        nodes.each do |node|
          [node.id, node.address, *node.aliases].each do |reference|
            value = reference.to_s
            references[value] = true unless value.empty?
          end
        end
        entries.each do |entry|
          entry.relations.each do |relation|
            target = relation["target"].to_s
            next if target.empty? || references.key?(target)

            diagnostics << warning(
              "projection fidelity violation: relation target #{target.inspect} " \
              "of entry #{entry.id.inspect} is not in the graph",
              code: "mxg:projection/fidelity-violation",
              params: { "dimension" => "links", "entry" => entry.id,
                        "target" => target },
              remediation: "select the target node or adjust the fidelity contract",
            )
          end
        end
      end

      def check_fidelity_titles(entries, diagnostics)
        entries.each do |entry|
          next unless entry.title.to_s.empty?

          diagnostics << warning(
            "projection fidelity violation: entry #{entry.id.inspect} has no title",
            code: "mxg:projection/fidelity-violation",
            params: { "dimension" => "titles", "entry" => entry.id },
            remediation: "preserve the node title or adjust the fidelity contract",
          )
        end
      end

      def check_fidelity_variants(entries, diagnostics)
        entries.each do |entry|
          next unless entry.variant.nil? || entry.variant.empty?

          diagnostics << warning(
            "projection fidelity violation: entry #{entry.id.inspect} has no variant",
            code: "mxg:projection/fidelity-violation",
            params: { "dimension" => "variants", "entry" => entry.id },
          )
        end
      end

      def check_fidelity_semantics(entries, diagnostics)
        entries.each do |entry|
          next unless entry.kind.to_s.empty? || entry.family.to_s.empty?

          diagnostics << error(
            "projection fidelity violation: entry #{entry.id.inspect} lost its kind/family",
            code: "mxg:projection/fidelity-violation",
            params: { "dimension" => "semantics", "entry" => entry.id },
            remediation: "preserve the node kind and family on the entry",
          )
        end
      end

      # --- emit ------------------------------------------------------------

      def build_emissions(entries, diagnostics)
        Array(@definition.emits).filter_map do |emit|
          kind = ArtifactKinds.lookup(emit.kind)
          next unless kind

          template = emit.path_template.to_s.empty? ? "{slug}.html" : emit.path_template.to_s
          group_by = emit.group_by.to_s.strip
          routes = if group_by.empty?
                     per_entry_routes(entries, template, diagnostics)
                   else
                     grouped_routes(entries, template, group_by, diagnostics)
                   end
          Emission.new(
            kind: kind.name, layout: emit.layout.to_s,
            destination: emit.destination, profile: emit.profile,
            path_template: template, routes: routes,
          )
        end
      end

      def per_entry_routes(entries, template, diagnostics)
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
        routes
      end

      # grouped layout (#13/#15): entries sharing a group key
      # (root/parent/kind/attribute) share one route whose path expands the
      # first entry's placeholders plus {group} and {group_slug}
      def grouped_routes(entries, template, group_by, diagnostics)
        groups = {}
        order = []
        entries.each do |entry|
          key = group_key_for(entry, group_by)
          if key.empty?
            diagnostics << error(
              "grouped emit cannot resolve group_by #{group_by.inspect} for entry #{entry.id.inspect}",
              code: "mxg:projection/missing-group-key",
              params: { "group_by" => group_by, "entry" => entry.id.to_s },
              remediation: "use root, parent, kind or an existing attribute field",
            )
            next
          end
          order << key unless groups.key?(key)
          (groups[key] ||= []) << entry
        end

        paths_by_group = {}
        routes = order.each_with_index.flat_map do |key, index|
          group_entries = groups[key]
          path = render_path(template, group_entries.first, group: key, index: index)
          paths_by_group[path] ||= []
          paths_by_group[path] << key
          group_entries.map { |entry| Route.new(entry_id: entry.id, path: path) }
        end
        paths_by_group.each do |path, keys|
          next if keys.size == 1

          ids = keys.flat_map { |key| groups[key].map(&:id) }
          diagnostics << error(
            "duplicate grouped route #{path.inspect} for groups #{keys.join(', ')}",
            code: "mxg:projection/duplicate-route",
            params: { "path" => path, "entries" => ids },
            remediation: "include {group_slug} or {group} in the layout path_template",
          )
        end
        routes
      end

      def group_key_for(entry, group_by)
        value = case group_by
                when "root"
                  ancestor = entry.ancestors.first
                  ancestor ? ancestor["id"].to_s : entry.id.to_s
                when "parent"
                  ancestor = entry.ancestors.last
                  ancestor ? ancestor["id"].to_s : entry.id.to_s
                when "kind"
                  entry.kind.to_s
                else
                  field = group_by.sub(/\Aattributes?\./, "")
                  entry.attributes[field].to_s
                end
        value.to_s.strip
      end

      def duplicate_routes(routes)
        routes.group_by(&:path).select { |_, list| list.size > 1 }
      end

      # Path tokens follow the metanorma OutputLayout semantics: `slug` is
      # the node id's slug, `title_slug` the title's slug, `ancestor_path`
      # the ancestor ids joined, and `root`/`root_id` the root ancestor's id
      # (the entry's own id for a root entry).
      def render_path(template, entry, group: nil, index: nil)
        ancestor_ids = entry.ancestors.map { |ancestor| ancestor["id"].to_s }
                               .reject(&:empty?)
        root = ancestor_ids.first || entry.id
        values = {
          "slug" => slug(entry.id),
          "title_slug" => slug(entry.title),
          "id" => entry.id,
          "kind" => entry.kind,
          "root" => root,
          "root_id" => root,
          "ancestor_path" => ancestor_ids.join("/"),
          "group" => group.to_s,
          "group_slug" => group.nil? ? "" : slug(group.to_s),
        }
        values["index"] = index.to_s unless index.nil?
        VARIANT_FIELDS.each { |field| values[field] = entry.variant_value(field) }
        VariantAxes::ALIASES.each do |alias_key, field|
          values[alias_key] = values[field]
        end
        path = template.gsub(/\{([^}]+)\}/) do
          key = Regexp.last_match(1).to_s
          values[key].to_s
        end
        # a root entry (no ancestor_path) emits a relative route, not "/slug"
        path.gsub(%r{\A/+}, "")
      end

      # the collection Graph.slug semantics (metanorma OutputLayout)
      def slug(text)
        text.to_s.downcase.gsub(/[^a-z0-9]+/, "-")
            .gsub(/\A-+/, "").gsub(/-+\z/, "")
      end

      # --- output ----------------------------------------------------------

      def stages
        stages = ["select"]
        stages << "compose" if @definition.compose
        stages << "derive" unless Array(@definition.derives).empty?
        stages << "pin" unless @pins.empty?
        stages << "label" if @definition.label
        stages << "present" unless Array(@definition.present).empty?
        stages << "emit" unless Array(@definition.emits).empty?
        stages
      end

      def lineage_for(output_model, pin_reports = [], cache_node_set = nil)
        profile_lineage = profile_lineage_report
        projection_lineage = projection_lineage_report
        node_set = output_model.entries.map do |entry|
          {
            "id" => entry.id, "kind" => entry.kind,
            "address" => entry.address, "variant" => entry.variant,
            "content_hash" => entry.content_hash,
          }
        end
        lineage = {
          "schema_version" => "1",
          "cache_key" => cache_key_for(projection_lineage, profile_lineage,
                                       cache_node_set || node_set),
          "projection" => projection_lineage,
          "parameters" => @bindings,
          "profiles" => profile_lineage,
          "node_set" => node_set,
          "emissions" => output_model.emissions.map do |emission|
            {
              "kind" => emission.kind, "layout" => emission.layout,
              "routes" => emission.routes.map(&:report),
            }
          end,
        }
        lineage["pins"] = pin_reports unless pin_reports.empty?
        lineage
      end

      def profile_lineage_report
        @profiles.each_with_object({}) do |(name, value), map|
          map[name.to_s] = GraphCanonical.value(value)
        end
      end

      def projection_lineage_report
        {
          "name" => @definition.name.to_s,
          "schema_version" => @definition.schema_version.to_s,
          "sha256" => GraphCanonical.digest(@definition.report),
        }
      end

      def node_set_for(nodes)
        nodes.map do |node|
          {
            "id" => node.id, "kind" => node.kind,
            "address" => node.address, "variant" => node.variants,
            "content_hash" => node.contract.content_hash,
          }
        end
      end

      # The projection cache key (#17): schema/engine/contract versions, the
      # projection definition hash, the parameter bindings, the resolved
      # profiles and the selected node content hashes. Same inputs yield
      # the same key; changing an unselected node does not move it.
      def cache_key_for(projection_lineage, profile_lineage, node_set)
        GraphCanonical.digest(
          "schema_version" => OutputModel::SCHEMA_VERSION,
          "engine" => NextGraph::VERSION,
          "contract" => NodeContract::SCHEMA_VERSION,
          "projection" => projection_lineage,
          "parameters" => @bindings,
          "profiles" => profile_lineage,
          "node_set" => node_set,
        )
      end

      # --- revision pins (#43) ---------------------------------------------

      # resolve the declared revision pins against the loaded projection
      # nodes: mismatches/staleness become evaluation diagnostics, and a
      # resolved (or stale) pin is attached as derived data on its entry.
      # Formula and vocabulary pins resolve their typed identity against the
      # payloads the projection nodes carry (the shared RevisionPinResolver);
      # a pin rejected by #validate_pins is reported there and skipped here
      def resolve_pins(entries, nodes, diagnostics)
        pins = @pins.select { |pin| valid_pin?(pin) }
        return [] if pins.empty?

        resolver = RevisionPinResolver.new(nodes: nodes)
        entries_by_key = {}
        entries.each do |entry|
          entries_by_key[entry.id.to_s] = entry
          entries_by_key[entry.address.to_s] = entry
        end
        pins.map do |pin|
          resolve_pin_entry(pin, resolver, entries_by_key, diagnostics)
        end
      end

      def resolve_pin_entry(pin, resolver, entries_by_key, diagnostics)
        resolution =
          begin
            resolver.resolve(pin)
          rescue ArgumentError => e
            diagnostics << error(
              e.message, code: "mxg:projection/invalid-pin",
            )
            return { "status" => "invalid" }
          end
        diagnostics << resolution.diagnostic if resolution.diagnostic
        report = {
          "pin" => pin_report(resolution.pin),
          "status" => resolution.status.to_s,
          "node" => pin_node_report(resolution.node),
        }.compact
        entry = pin_entry(resolution.node, entries_by_key)
        if entry && resolution.status != :unresolved
          entry.set_derived("revision_pin", report)
        end
        report
      end

      def pin_report(pin)
        pin.is_a?(RevisionPin) ? pin.to_hash : nil
      end

      def pin_node_report(node)
        return nil if node.nil?

        case node
        when Node
          { "id" => node.id.to_s, "address" => node.address.to_s,
            "kind" => node.kind.to_s }
        when Formula::FormulaNode
          { "id" => node.id.to_s, "address" => node.address.to_s,
            "kind" => "formula" }
        when Formula::VocabularyTier
          { "kind" => "vocabulary",
            "vocabulary" => node.vocabulary.to_s,
            "version" => node.version.to_s }
        else
          { "class" => node.class.name.to_s }
        end
      end

      def pin_entry(node, entries_by_key)
        return nil if node.nil?

        keys =
          case node
          when Node
            [node.id.to_s, node.address.to_s]
          when Formula::FormulaNode
            [node.id.to_s, node.address.to_s]
          when Formula::VocabularyTier
            identity = VocabularyPinIdentity.new(
              vocabulary: node.vocabulary, version: node.version,
            )
            [identity.identity_address, "#{node.vocabulary}@#{node.version}"]
          else
            []
          end
        keys.each do |key|
          next if key.empty?

          entry = entries_by_key[key]
          return entry if entry
        end
        nil
      end
    end
  end
end
