# frozen_string_literal: true

module NextGraph
  module AdhocLml
    # Version-token comparison for adhoc kind governance: numeric segments
    # ("1", "1.0", "2.1") compare numerically; opaque tokens compare as
    # strings. A breaking change needs a higher major version.
    module Versioning
      module_function

      def segments(version)
        version.to_s.split(/[.\-]/).reject(&:empty?)
      end

      def numeric?(version)
        parts = segments(version)
        !parts.empty? && parts.all? { |part| part.match?(/\A\d+\z/) }
      end

      def compare(left, right)
        return 0 if left.to_s == right.to_s

        if numeric?(left) && numeric?(right)
          left_parts = segments(left).map(&:to_i)
          right_parts = segments(right).map(&:to_i)
          size = [left_parts.size, right_parts.size].max
          (left_parts + Array.new(size - left_parts.size, 0)) <=>
            (right_parts + Array.new(size - right_parts.size, 0))
        else
          left.to_s <=> right.to_s
        end
      end

      def major(version)
        segments(version).first.to_s
      end
    end

    # Governance validation of an adhoc LML declaration (#45): minting
    # authority, reserved/unbound namespaces, kind reference syntax, field
    # types and names, version conflicts, version regression and
    # compatibility (breaking changes require a major version bump). Every
    # finding is a typed mxg:adhoc/* GraphDiagnostic on the adhoc channel.
    class Validator
      CHANNEL = "adhoc"

      def initialize(namespaces: nil)
        @namespaces = namespaces
        @diagnostics = []
      end

      def validate(declaration, previous: nil)
        @diagnostics = []
        match = check_schema_version(declaration)
        match = check_kind(declaration, match)
        check_namespace(declaration, match)
        check_governance(declaration, match)
        check_fields(declaration)
        check_compatibility(declaration, previous) if previous
        @diagnostics
      end

      private

      def error(message, code:, params: nil, remediation: nil)
        @diagnostics << GraphDiagnostic.error(
          message, code: code, params: params, remediation: remediation,
          channel: CHANNEL,
        )
      end

      def warning(message, code:, params: nil, remediation: nil)
        @diagnostics << GraphDiagnostic.warning(
          message, code: code, params: params, remediation: remediation,
          channel: CHANNEL,
        )
      end

      def check_schema_version(declaration)
        version = declaration.schema_version.to_s
        if !version.empty? && version != Declaration::SCHEMA_VERSION
          error(
            "unsupported adhoc declaration schema_version #{version.inspect} " \
            "(supported: #{Declaration::SCHEMA_VERSION.inspect})",
            code: "mxg:adhoc/unsupported-schema-version",
            params: { "schema_version" => version },
          )
        end
        Declaration::KIND_REF.match(declaration.kind.to_s)
      end

      def check_kind(declaration, match)
        kind = declaration.kind.to_s
        if match.nil?
          error(
            "adhoc declaration has an invalid kind reference #{kind.inspect}",
            code: "mxg:adhoc/invalid-kind",
            params: { "kind" => kind },
            remediation: "use namespace:type@version (e.g. acme:requirement@1)",
          )
          return nil
        end

        check_stated_part(declaration.namespace, match[:namespace],
                          field: "namespace", kind: kind)
        check_stated_part(declaration.name, match[:name],
                          field: "name", kind: kind)
        check_stated_part(declaration.version, match[:version],
                          field: "version", kind: kind)
        match
      end

      def check_stated_part(stated, derived, field:, kind:)
        value = stated.to_s
        return if value.empty? || value == derived

        error(
          "adhoc kind #{kind.inspect} states #{field} #{value.inspect} but its " \
          "kind reference declares #{derived.inspect}",
          code: "mxg:adhoc/kind-mismatch",
          params: { "kind" => kind, "field" => field, "stated" => value,
                    "declared" => derived },
          remediation: "make the stated #{field} match the kind reference",
        )
      end

      def check_namespace(declaration, match)
        namespace = match ? match[:namespace] : declaration.effective_namespace
        return if namespace.empty?

        if Declaration::RESERVED_NAMESPACES.include?(namespace)
          error(
            "namespace #{namespace.inspect} is minted by the engine and cannot be " \
            "claimed by an adhoc declaration",
            code: "mxg:adhoc/reserved-namespace",
            params: { "namespace" => namespace },
            remediation: "declare a user namespace bound under namespaces:",
          )
        end
        return if @namespaces.nil?

        bindings = @namespaces.each_with_object({}) do |(prefix, path), map|
          map[prefix.to_s] = path
        end
        return if bindings.key?(namespace) &&
                  !bindings[namespace].to_s.strip.empty?

        error(
          "adhoc namespace #{namespace.inspect} is not bound in the configuration namespaces:",
          code: "mxg:adhoc/unbound-namespace",
          params: { "namespace" => namespace },
          remediation: "bind the namespace prefix in namespaces: (prefix → base path)",
        )
      end

      def check_governance(declaration, match)
        governance = declaration.governance
        if governance.nil? || !governance.valid?
          error(
            "adhoc kind #{declaration.kind.inspect} declares no minting authority",
            code: "mxg:adhoc/missing-authority",
            params: { "kind" => declaration.kind.to_s },
            remediation: "declare governance.authority (who mints the kind), maintainer and license",
          )
          return
        end
        namespace = match ? match[:namespace] : declaration.effective_namespace
        return if namespace.empty? || governance.authority.to_s.casecmp?(namespace)

        warning(
          "adhoc kind #{declaration.kind.inspect} is minted by authority " \
          "#{governance.authority.inspect} in namespace #{namespace.inspect}",
          code: "mxg:adhoc/authority-namespace-mismatch",
          params: {
            "kind" => declaration.kind.to_s,
            "authority" => governance.authority.to_s,
            "namespace" => namespace,
          },
          remediation: "make governance.authority match the namespace or bind the namespace",
        )
      end

      def check_fields(declaration)
        seen = {}
        Array(declaration.fields).each do |field|
          name = field.name.to_s
          if name.empty? || !name.match?(Field::NAME)
            error(
              "adhoc field name #{name.inspect} is invalid",
              code: "mxg:adhoc/invalid-field",
              params: { "kind" => declaration.kind.to_s, "field" => name },
              remediation: "use a lowercase identifier ([a-z][a-z0-9_]*)",
            )
          end
          if seen.key?(name)
            error(
              "adhoc field #{name.inspect} is declared twice",
              code: "mxg:adhoc/duplicate-field",
              params: { "kind" => declaration.kind.to_s, "field" => name },
            )
          end
          seen[name] = true unless name.empty?

          unless Field::TYPES.include?(field.type_value)
            error(
              "adhoc field #{name.inspect} has unsupported type #{field.type_value.inspect} " \
              "(supported: #{Field::TYPES.join(', ')})",
              code: "mxg:adhoc/unsupported-type",
              params: {
                "kind" => declaration.kind.to_s, "field" => name,
                "type" => field.type_value,
              },
              remediation: "use #{Field::TYPES.join(', ')}",
            )
          end
          next if Field::XML_ROLES.include?(field.xml_role_value)

          error(
            "adhoc field #{name.inspect} has unsupported xml_role " \
            "#{field.xml_role.inspect} (supported: #{Field::XML_ROLES.join(', ')})",
            code: "mxg:adhoc/invalid-field",
            params: {
              "kind" => declaration.kind.to_s, "field" => name,
              "xml_role" => field.xml_role.to_s,
            },
          )
        end
      end

      def check_compatibility(declaration, previous)
        return unless previous.base_key == declaration.base_key

        if previous.effective_version == declaration.effective_version
          return if previous.report == declaration.report

          error(
            "adhoc kind #{declaration.kind.inspect} is already registered with a " \
            "different declaration for version #{declaration.effective_version.inspect}",
            code: "mxg:adhoc/version-conflict",
            params: {
              "kind" => declaration.kind.to_s,
              "version" => declaration.effective_version,
            },
            remediation: "keep an existing version immutable and publish the change under a new version",
          )
          return
        end

        comparison = Versioning.compare(
          declaration.effective_version, previous.effective_version
        )
        if comparison.negative?
          error(
            "adhoc kind #{declaration.kind.inspect} version " \
            "#{declaration.effective_version.inspect} precedes registered version " \
            "#{previous.effective_version.inspect}",
            code: "mxg:adhoc/version-regression",
            params: {
              "kind" => declaration.kind.to_s,
              "version" => declaration.effective_version,
              "previous" => previous.effective_version,
            },
          )
          return
        end

        return if Versioning.major(declaration.effective_version) !=
                  Versioning.major(previous.effective_version)

        changes = breaking_changes(previous, declaration)
        return if changes.empty?

        error(
          "adhoc kind #{declaration.kind.inspect} version " \
          "#{declaration.effective_version.inspect} makes breaking change(s): " \
          "#{changes.join('; ')}",
          code: "mxg:adhoc/incompatible-version",
          params: {
            "kind" => declaration.kind.to_s,
            "version" => declaration.effective_version,
            "previous" => previous.effective_version,
            "changes" => changes,
          },
          remediation: "make the change backward-compatible or bump the major version",
        )
      end

      def breaking_changes(previous, declaration)
        old_fields = previous.field_map
        new_fields = declaration.field_map
        changes = []
        (old_fields.keys - new_fields.keys).sort.each do |name|
          changes << "removed field #{name}"
        end
        (new_fields.keys - old_fields.keys).sort.each do |name|
          changes << "added required field #{name}" if new_fields[name].required?
        end
        (old_fields.keys & new_fields.keys).sort.each do |name|
          old_field = old_fields[name]
          new_field = new_fields[name]
          if old_field.type_value != new_field.type_value
            changes << "field #{name} type changed from #{old_field.type_value} " \
                       "to #{new_field.type_value}"
          end
          if old_field.collection? != new_field.collection?
            changes << "field #{name} collection changed"
          end
          if !old_field.required? && new_field.required?
            changes << "field #{name} became required"
          end
        end
        changes
      end
    end
  end
end
