# frozen_string_literal: true

module NextGraph
  module Interop
    # Validates an interop mapping definition before any entry is mapped:
    # vocabulary declarations and references, kind mappings and property
    # mappings, address/alias and identifier templates, stem regexes, unit
    # conversions and locale tags. Produces typed diagnostics; evaluation
    # still proceeds for valid parts.
    class Validator
      ABSOLUTE_IRI = /\A[a-z][a-z0-9+.-]*:\S+\z/.freeze
      URI_SCHEME_IRI = %w[urn: mailto: tag: info:].freeze

      def initialize(definition)
        @definition = definition
        @vocabularies = definition.vocabulary_map
        @diagnostics = []
      end

      def validate
        check_schema_version
        check_vocabularies
        check_kind_mappings
        check_address
        check_stems
        check_units
        check_locale
        check_identifiers
        check_federations
        @diagnostics
      end

      private

      def error(message, code:, params: nil, remediation: nil)
        @diagnostics << Diagnostics.error(
          message, code: code, params: params, remediation: remediation,
        )
      end

      def check_schema_version
        version = @definition.schema_version.to_s
        return if version.empty? || version == Definition::SCHEMA_VERSION

        error(
          "unsupported interop mapping schema_version #{version.inspect} " \
          "(supported: #{Definition::SCHEMA_VERSION.inspect})",
          code: "mxg:interop/unsupported-schema-version",
          params: { "schema_version" => version },
        )
      end

      def check_vocabularies
        seen = {}
        Array(@definition.vocabularies).each do |vocabulary|
          prefix = vocabulary.prefix.to_s
          namespace = vocabulary.namespace.to_s
          unless vocabulary.valid?
            error(
              "vocabulary declaration has no prefix or namespace",
              code: "mxg:interop/invalid-vocabulary",
              params: { "prefix" => prefix, "namespace" => namespace },
            )
            next
          end
          if seen.key?(prefix)
            error(
              "vocabulary prefix #{prefix.inspect} is declared twice",
              code: "mxg:interop/duplicate-vocabulary",
              params: { "prefix" => prefix },
            )
          end
          seen[prefix] = true
          next if absolute_iri?(namespace)

          error(
            "vocabulary #{prefix.inspect} has a non-IRI namespace #{namespace.inspect}",
            code: "mxg:interop/invalid-vocabulary",
            params: { "prefix" => prefix, "namespace" => namespace },
          )
        end
      end

      def check_kind_mappings
        seen_sources = {}
        mappings = Array(@definition.kind_mappings)
        error(
          "interop mapping declares no kind_mappings",
          code: "mxg:interop/empty-mappings",
          remediation: "add kind_mappings: mapping source kinds to target RDF types",
        ) if mappings.empty?

        mappings.each_with_index do |mapping, index|
          context = "kind_mappings[#{index}]"
          source = mapping.source.to_s
          if source.empty?
            error(
              "kind mapping #{index} has no source kind",
              code: "mxg:interop/invalid-kind-mapping",
              params: { "index" => index },
            )
          elsif seen_sources.key?(source)
            error(
              "kind source #{source.inspect} is mapped twice",
              code: "mxg:interop/duplicate-kind-mapping",
              params: { "source" => source },
            )
          end
          seen_sources[source] = true unless source.empty?

          types = mapping.rdf_types
          if types.empty?
            error(
              "kind mapping #{source.inspect} declares no target RDF type",
              code: "mxg:interop/missing-target-type",
              params: { "source" => source },
              remediation: "set target: or targets: to a vocabulary CURIE",
            )
          end
          types.each do |type|
            check_reference(type, field: "target", context: context)
          end

          check_reference(mapping.label_predicate, field: "label_predicate",
                                                  context: context) unless mapping.label_predicate.to_s.empty?
          check_reference(mapping.alias_predicate, field: "alias_predicate",
                                                  context: context) unless mapping.alias_predicate.to_s.empty?
          check_template(
            mapping.address_template, AddressTranslation::PLACEHOLDERS,
            field: "#{context}.address_template",
          )
          check_properties(source, mapping, context)
        end
      end

      def check_properties(source, mapping, context)
        Array(mapping.properties).each_with_index do |property, index|
          label = "#{context}.properties[#{index}]"
          if property.source.to_s.empty?
            error(
              "property mapping #{label} has no source",
              code: "mxg:interop/invalid-property-mapping",
              params: { "mapping" => source, "index" => index },
            )
          end
          if property.predicate.to_s.empty?
            error(
              "property mapping #{label} has no predicate",
              code: "mxg:interop/invalid-property-mapping",
              params: { "mapping" => source, "source" => property.source.to_s },
            )
          else
            check_reference(property.predicate, field: "predicate", context: label)
          end
          unless property.datatype.to_s.empty?
            check_reference(property.datatype, field: "datatype", context: label)
          end
          unless property.unit_predicate.to_s.empty?
            check_reference(property.unit_predicate, field: "unit_predicate", context: label)
          end

          if property.as_iri? &&
             (property.language_tagged? || !property.datatype.to_s.empty? ||
              !property.unit.to_s.empty?)
            error(
              "property mapping #{label} cannot be an IRI object and also " \
              "language-tagged, datatyped or unit-converted",
              code: "mxg:interop/invalid-property-mapping",
              params: { "mapping" => source, "source" => property.source.to_s },
            )
          end

          next unless property.language_tagged? &&
                      (!property.datatype.to_s.empty? || !property.unit.to_s.empty?)

          error(
            "property mapping #{label} cannot be both language-tagged and " \
            "#{property.datatype.to_s.empty? ? 'unit-converted' : 'datatyped'}",
            code: "mxg:interop/conflicting-literal",
            params: {
              "mapping" => source, "source" => property.source.to_s,
              "datatype" => property.datatype, "unit" => property.unit,
            },
          )
        end
      end

      def check_address
        address = @definition.address
        return if address.nil?

        unless AddressTranslation::SCHEMES.include?(address.scheme_value)
          error(
            "address scheme #{address.scheme.inspect} is unsupported " \
            "(supported: #{AddressTranslation::SCHEMES.join(', ')})",
            code: "mxg:interop/invalid-address-scheme",
            params: { "scheme" => address.scheme.to_s },
          )
        end
        unless AddressTranslation::ALIAS_MODES.include?(address.alias_mode_value)
          error(
            "address alias_mode #{address.alias_mode.inspect} is unsupported " \
            "(supported: #{AddressTranslation::ALIAS_MODES.join(', ')})",
            code: "mxg:interop/invalid-alias-mode",
            params: { "alias_mode" => address.alias_mode.to_s },
          )
        end
        unless address.alias_predicate.to_s.empty?
          check_reference(address.alias_predicate, field: "alias_predicate",
                                                    context: "address")
        end
        check_template(
          address.template, AddressTranslation::PLACEHOLDERS,
          field: "address.template",
        )
        check_template(
          address.alias_template, AddressTranslation::ALIAS_PLACEHOLDERS,
          field: "address.alias_template",
        )
      end

      def check_stems
        Array(@definition.stems).each_with_index do |rule, index|
          next if rule.pattern.to_s.empty?

          begin
            Regexp.new(rule.pattern.to_s)
          rescue RegexpError => e
            error(
              "stem rule #{index} has an invalid pattern #{rule.pattern.inspect}: #{e.message}",
              code: "mxg:interop/invalid-stem",
              params: { "index" => index, "pattern" => rule.pattern.to_s },
            )
          end
        end
      end

      def check_units
        seen = {}
        Array(@definition.units).each_with_index do |unit, index|
          source = unit.source.to_s
          if source.empty?
            error(
              "unit mapping #{index} has no source symbol",
              code: "mxg:interop/invalid-unit",
              params: { "index" => index },
            )
          end
          if unit.target.to_s.empty?
            error(
              "unit mapping #{source.inspect} has no target unit IRI",
              code: "mxg:interop/invalid-unit",
              params: { "source" => source },
            )
          else
            check_reference(unit.target, field: "target",
                                          context: "units[#{index}]")
          end
          unless unit.predicate.to_s.empty?
            check_reference(unit.predicate, field: "predicate",
                                            context: "units[#{index}]")
          end
          next if source.empty?

          conversion = [unit.factor, unit.offset]
          if seen.key?(source) && seen[source] != conversion
            error(
              "unit #{source.inspect} declares conflicting conversions",
              code: "mxg:interop/conflicting-unit",
              params: { "source" => source },
              remediation: "give all mappings of one unit symbol the same factor/offset",
            )
          end
          seen[source] = conversion
        end
      end

      def check_locale
        policy = @definition.locale
        return if policy.nil?

        seen = {}
        Array(policy.tags).each do |tag|
          source = tag.source.to_s
          target = tag.target.to_s
          if source.empty? || target.empty?
            error(
              "locale mapping needs both source and target tags",
              code: "mxg:interop/invalid-locale",
              params: { "source" => source, "target" => target },
            )
            next
          end
          if seen.key?(source)
            error(
              "locale #{source.inspect} is mapped twice",
              code: "mxg:interop/duplicate-locale",
              params: { "source" => source },
            )
          end
          seen[source] = true
        end
      end

      def check_identifiers
        Array(@definition.identifiers).each_with_index do |rule, index|
          context = "identifiers[#{index}]"
          scheme = rule.scheme_value
          unless IdentifierMinting::SCHEMES.include?(scheme)
            error(
              "identifier scheme #{rule.scheme.inspect} is unsupported " \
              "(supported: #{IdentifierMinting::SCHEMES.join(', ')})",
              code: "mxg:interop/invalid-identifier-scheme",
              params: { "index" => index, "scheme" => rule.scheme.to_s },
            )
          end
          check_reference(rule.predicate, field: "predicate", context: context) unless rule.predicate.to_s.empty?
          check_template(
            rule.template, IdentifierMinting::PLACEHOLDERS,
            field: "#{context}.template",
          )
          template = rule.template.to_s
          if scheme == "urn" && !template.empty? && !template.start_with?("urn:")
            error(
              "URN identifier template #{template.inspect} must start with urn:",
              code: "mxg:interop/invalid-identifier-template",
              params: { "index" => index, "template" => template },
            )
          elsif scheme == "doi" && template.empty?
            error(
              "DOI identifier rule #{index} needs a template (e.g. https://doi.org/10.1000/{stem})",
              code: "mxg:interop/invalid-identifier-template",
              params: { "index" => index },
            )
          elsif scheme == "doi" && template.match?(/\Ahttps:\/\/doi\.org\//) == false &&
                template.start_with?("doi:") == false
            error(
              "DOI identifier template #{template.inspect} must start with https://doi.org/ or doi:",
              code: "mxg:interop/invalid-identifier-template",
              params: { "index" => index, "template" => template },
            )
          end
        end
      end

      def check_federations
        Array(@definition.federations).each_with_index do |hook, index|
          context = "federations[#{index}]"
          check_reference(hook.predicate, field: "predicate", context: context) unless hook.predicate.to_s.empty?
          check_template(
            hook.template, FederationHook::PLACEHOLDERS,
            field: "#{context}.template",
          )
          namespace = hook.namespace.to_s
          next if namespace.empty? || absolute_iri?(namespace)

          error(
            "federation namespace #{namespace.inspect} is not an IRI",
            code: "mxg:interop/invalid-federation",
            params: { "index" => index, "namespace" => namespace },
          )
        end
      end

      def check_reference(value, field:, context:)
        text = value.to_s
        return if text.empty?
        return if absolute_iri?(text)

        if text.include?(":")
          prefix = text.split(":", 2).first
          return if @vocabularies.key?(prefix)

          error(
            "#{context} #{field} #{text.inspect} uses undeclared vocabulary prefix #{prefix.inspect}",
            code: "mxg:interop/unknown-prefix",
            params: { "prefix" => prefix, "field" => field, "context" => context },
            remediation: "declare the vocabulary under vocabularies:",
          )
        else
          error(
            "#{context} #{field} #{text.inspect} is not a CURIE or IRI",
            code: "mxg:interop/invalid-reference",
            params: { "value" => text, "field" => field, "context" => context },
          )
        end
      end

      def check_template(template, allowed, field:)
        text = template.to_s
        return if text.empty?

        unknown = text.scan(/\{([^}]+)\}/).flatten.uniq - allowed
        return if unknown.empty?

        error(
          "#{field} #{text.inspect} has unknown placeholder(s) #{unknown.join(', ')}",
          code: "mxg:interop/invalid-template",
          params: { "field" => field, "template" => text, "placeholders" => unknown },
          remediation: "use #{allowed.map { |key| "{#{key}}" }.join(', ')}",
        )
      end

      def absolute_iri?(value)
        text = value.to_s
        return true if text.match?(ABSOLUTE_IRI) && text.include?("://")
        return true if URI_SCHEME_IRI.any? { |scheme| text.start_with?(scheme) }

        false
      end
    end
  end
end
