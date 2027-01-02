# frozen_string_literal: true

require "date"

module NextGraph
  module AdhocLml
    # The result of registering one adhoc declaration: the normalized
    # declaration, the compiled Lutaml model class, the NodeFamily
    # registered for its namespace and the governance diagnostics.
    class RegistrationResult
      attr_reader :declaration, :klass, :family, :diagnostics, :registered

      def initialize(declaration:, klass: nil, family: nil, diagnostics: [],
                     registered: false)
        @declaration = declaration
        @klass = klass
        @family = family
        @diagnostics = Array(diagnostics)
        @registered = registered == true
      end

      def valid?
        @diagnostics.none?(&:error?)
      end

      def registered?
        @registered && valid?
      end

      def kind
        @declaration.kind.to_s
      end

      def report
        {
          "kind" => kind,
          "registered" => registered?,
          "family" => @family&.report,
          "declaration" => @declaration.report,
          "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
        }.compact
      end
    end

    # The result of hydrating data against a registered adhoc declaration:
    # the compiled model instance (Lutaml::Model::Serializable) and the
    # validation diagnostics for required fields, types and allowed values.
    class HydrationResult
      attr_reader :declaration, :instance, :diagnostics, :data

      def initialize(declaration:, instance: nil, diagnostics: [], data: {})
        @declaration = declaration
        @instance = instance
        @diagnostics = Array(diagnostics)
        @data = data || {}
      end

      def valid?
        @diagnostics.none?(&:error?)
      end

      def report
        {
          "kind" => @declaration&.kind.to_s,
          "valid" => valid?,
          "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
        }.compact
      end
    end

    # The result of building a graph node from adhoc data: the GraphModel
    # (kind = the adhoc kind reference, content = the compiled instance,
    # attributes = the field data) and any diagnostics.
    class NodeResult
      attr_reader :declaration, :node, :instance, :diagnostics

      def initialize(declaration:, node: nil, instance: nil, diagnostics: [])
        @declaration = declaration
        @node = node
        @instance = instance
        @diagnostics = Array(diagnostics)
      end

      def valid?
        @diagnostics.none?(&:error?)
      end

      def report
        {
          "kind" => @declaration&.kind.to_s,
          "id" => @node&.id,
          "valid" => valid?,
          "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
        }.compact
      end
    end

    # The adhoc declaration registry: registers declarations into the
    # NodeFamilies registry (via the additive NodeFamilies.register
    # extension point), compiles them, checks governance/version
    # compatibility against the latest registered version of the same
    # kind base, hydrates data and builds graph nodes.
    class Registry
      attr_reader :declarations, :classes, :families

      def initialize(node_families: NodeFamilies)
        @node_families = node_families
        @declarations = {}
        @classes = {}
        @families = {}
        @by_base = {}
      end

      def register(value, namespaces: nil)
        declaration = Declaration.coerce(value).normalize!
        previous = previous_for(declaration)
        diagnostics = Validator.new(namespaces: namespaces).validate(
          declaration, previous: previous
        )
        return failed_registration(declaration, diagnostics) if diagnostics.any?(&:error?)

        if @declarations.key?(declaration.kind)
          existing = @declarations[declaration.kind]
          if existing.report == declaration.report
            family = @families[existing.effective_namespace] ||
                     register_family(existing)
            return RegistrationResult.new(
              declaration: declaration,
              klass: @classes[declaration.kind], family: family,
              diagnostics: diagnostics, registered: true
            )
          end
        end

        klass = Compiler.compile(declaration)
        @declarations[declaration.kind] = declaration
        @classes[declaration.kind] = klass
        (@by_base[declaration.base_key] ||= []) << declaration
        family = register_family(declaration)
        RegistrationResult.new(
          declaration: declaration, klass: klass, family: family,
          diagnostics: diagnostics, registered: true
        )
      end

      def declaration_for(kind)
        @declarations[kind.to_s]
      end

      def class_for(kind)
        @classes[kind.to_s]
      end

      def family_for(kind)
        declaration = declaration_for(kind)
        return nil if declaration.nil?

        @families[declaration.effective_namespace]
      end

      def known_kinds
        @declarations.keys.sort
      end

      # the GraphKind entries of the registered declarations (for
      # catalogues that combine models.yml kinds with adhoc kinds)
      def graph_kinds
        @declarations.values.sort_by(&:kind).map(&:graph_kind)
      end

      # add the registered adhoc kinds to a GraphKinds catalogue (e.g. a
      # loaded models.yml) so config/model kind validation accepts them
      # without an engine release
      def apply_to_catalogue(catalogue)
        entries = graph_kinds
        return catalogue if entries.empty?

        existing = Array(catalogue.kinds).reject do |kind|
          entries.any? { |entry| entry.kind == kind.kind }
        end
        catalogue.kinds = (existing + entries).sort_by { |kind| kind.kind.to_s }
        catalogue
      end

      # validate and hydrate data against a registered declaration
      def hydrate(value, data)
        declaration = resolve(value)
        return unknown_kind_result(value, data) if declaration.nil?

        klass = @classes[declaration.kind]
        return unknown_kind_result(declaration.kind, data) if klass.nil?

        normalized = normalize_data(data)
        diagnostics = validate_data(declaration, normalized)
        unless diagnostics.none?(&:error?)
          return HydrationResult.new(
            declaration: declaration, instance: nil,
            diagnostics: diagnostics, data: normalized
          )
        end

        begin
          instance = klass.from_hash(normalized)
        rescue StandardError => e
          diagnostics << error(
            "adhoc instance for #{declaration.kind.inspect} could not be built: #{e.message}",
            code: "mxg:adhoc/invalid-value",
            params: { "kind" => declaration.kind.to_s },
          )
          return HydrationResult.new(
            declaration: declaration, instance: nil,
            diagnostics: diagnostics, data: normalized
          )
        end
        HydrationResult.new(
          declaration: declaration, instance: instance,
          diagnostics: diagnostics, data: normalized
        )
      end

      # hydrate and build a GraphModel node of the adhoc kind
      def node(value, data, id: nil, attributes: nil, extra_attributes: {})
        hydrated = hydrate(value, data)
        declaration = hydrated.declaration
        unless hydrated.valid?
          return NodeResult.new(
            declaration: declaration, node: nil, instance: nil,
            diagnostics: hydrated.diagnostics
          )
        end

        node_id = id || hydrated.data["id"]
        if node_id.nil? || node_id.to_s.empty?
          diagnostics = hydrated.diagnostics + [
            error(
              "adhoc node of kind #{declaration.kind.inspect} has no id",
              code: "mxg:adhoc/missing-id",
              params: { "kind" => declaration.kind.to_s },
              remediation: "pass id: or include an id field in the data",
            )
          ]
          return NodeResult.new(
            declaration: declaration, node: nil,
            instance: hydrated.instance, diagnostics: diagnostics
          )
        end

        attrs = node_attributes(declaration, hydrated.data, attributes,
                                extra_attributes)
        graph_node = GraphModel.new(
          id: node_id.to_s, kind: declaration.kind,
          content: hydrated.instance, attributes: GraphRecord.from(attrs),
        )
        NodeResult.new(
          declaration: declaration, node: graph_node,
          instance: hydrated.instance, diagnostics: hydrated.diagnostics
        )
      end

      private

      def failed_registration(declaration, diagnostics)
        RegistrationResult.new(
          declaration: declaration, diagnostics: diagnostics, registered: false
        )
      end

      def previous_for(declaration)
        return @declarations[declaration.kind] if @declarations.key?(declaration.kind)

        versions = @by_base[declaration.base_key]
        return nil if versions.nil? || versions.empty?

        versions.max do |left, right|
          Versioning.compare(left.effective_version, right.effective_version)
        end
      end

      def register_family(declaration)
        namespace = declaration.effective_namespace
        return @families[namespace] if @families.key?(namespace)

        family = NodeFamily.new(
          name: "adhoc:#{namespace}",
          namespaces: [namespace],
          description: "Adhoc LML node family #{namespace} " \
                       "(user-defined declarations)",
          category: "adhoc",
        )
        @node_families.register(family)
        @families[namespace] = family
      end

      def resolve(value)
        return value if value.is_a?(Declaration)
        return declaration_for(value) if value.is_a?(String) || value.is_a?(Symbol)

        nil
      end

      def unknown_kind_result(value, data)
        kind = value.is_a?(Declaration) ? value.kind.to_s : value.to_s
        HydrationResult.new(
          declaration: value.is_a?(Declaration) ? value : nil,
          instance: nil, data: data || {},
          diagnostics: [
            error(
              "adhoc kind #{kind.inspect} is not registered",
              code: "mxg:adhoc/unknown-kind",
              params: { "kind" => kind },
              remediation: "register the declaration first",
            )
          ],
        )
      end

      def normalize_data(data)
        return {} if data.nil?
        return GraphCanonical.value(data) if data.is_a?(Hash) || data.is_a?(GraphRecord)

        data
      end

      def validate_data(declaration, data)
        diagnostics = []
        unless data.is_a?(Hash)
          diagnostics << error(
            "adhoc data for #{declaration.kind.inspect} must be a mapping",
            code: "mxg:adhoc/invalid-value",
            params: { "kind" => declaration.kind.to_s, "value_class" => data.class.name.to_s },
          )
          return diagnostics
        end

        fields = declaration.field_map
        (data.keys - fields.keys).sort.each do |key|
          diagnostics << error(
            "adhoc field #{key.inspect} is not declared on #{declaration.kind.inspect}",
            code: "mxg:adhoc/unknown-field",
            params: { "kind" => declaration.kind.to_s, "field" => key.to_s },
            remediation: "declare the field in the declaration or remove it from the data",
          )
        end

        fields.each do |name, field|
          present = data.key?(name) && !data[name].nil?
          unless present
            next unless field.default.nil? && field.required?

            diagnostics << error(
              "adhoc field #{name.inspect} is required on #{declaration.kind.inspect}",
              code: "mxg:adhoc/missing-field",
              params: { "kind" => declaration.kind.to_s, "field" => name.to_s },
            )
            next
          end
          value = data[name]
          if field.collection?
            unless value.is_a?(Array)
              diagnostics << invalid_value(declaration, name, value,
                                           "must be a collection")
              next
            end
            value.each do |item|
              diagnostics.concat(validate_scalar(declaration, field, item))
            end
          else
            if value.is_a?(Array)
              diagnostics << invalid_value(declaration, name, value,
                                           "must be a single value")
              next
            end
            diagnostics.concat(validate_scalar(declaration, field, value))
          end
        end
        diagnostics
      end

      def validate_scalar(declaration, field, value)
        name = field.name.to_s
        valid = case field.type_value
                when "string" then value.is_a?(String)
                when "integer" then value.is_a?(Integer)
                when "float" then value.is_a?(Numeric)
                when "boolean" then value == true || value == false
                when "date" then value.is_a?(Date) || value.is_a?(String)
                when "date_time" then value.is_a?(DateTime) || value.is_a?(Time) || value.is_a?(String)
                when "time" then value.is_a?(Time) || value.is_a?(String)
                else false
                end
        unless valid
          return [invalid_value(declaration, name, value,
                                "expects #{field.type_value}")]
        end

        allowed = field.allowed_values
        if !allowed.empty? && !allowed.include?(value.to_s)
          return [invalid_value(declaration, name, value,
                                "must be one of #{allowed.join(', ')}")]
        end

        []
      end

      def invalid_value(declaration, name, value, detail)
        error(
          "adhoc field #{name.inspect} on #{declaration.kind.inspect} #{detail}, " \
          "got #{value.inspect}",
          code: "mxg:adhoc/invalid-value",
          params: {
            "kind" => declaration.kind.to_s, "field" => name.to_s,
            "value" => value.to_s, "detail" => detail,
          },
        )
      end

      def node_attributes(declaration, data, attributes, extra_attributes)
        attrs = data.dup
        if attributes.is_a?(Hash) || attributes.is_a?(GraphRecord)
          GraphCanonical.value(attributes).each { |key, value| attrs[key] = value }
        end
        extra_attributes.each { |key, value| attrs[key.to_s] = value }
        if attrs["title"].to_s.empty? && !declaration.title.to_s.empty?
          attrs["title"] = declaration.title.to_s
        end
        if attrs["title"].to_s.empty?
          candidate = attrs["name"] || attrs["label"] || declaration.effective_name
          attrs["title"] = candidate.to_s unless candidate.to_s.empty?
        end
        attrs
      end

      def error(message, code:, params: nil, remediation: nil)
        GraphDiagnostic.error(
          message, code: code, params: params, remediation: remediation,
          channel: Validator::CHANNEL,
        )
      end
    end
  end
end
