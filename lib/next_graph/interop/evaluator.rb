# frozen_string_literal: true

module NextGraph
  module Interop
    # The interop projection evaluator (#44): pure, deterministic
    #   (interop definition, projection OutputModel entries)
    #     → (Interop::OutputModel, Diagnostics, Lineage).
    # Every entry is mapped through its kind mapping to one or more RDF
    # resources: subject IRI (address/stem translation or a unit IRI),
    # target types, language-tagged labels, translated aliases, properties
    # (with unit conversion), minted identifiers (URN/DOI) and federated
    # external identifiers. Entries that share a subject IRI (locale
    # variants of one address) merge into one resource; triples are sorted
    # deterministically. Unknown kinds, units, mappings and invalid IRIs are
    # typed mxg:interop/* diagnostics.
    class Evaluator
      attr_reader :definition, :entries

      def initialize(definition:, entries: nil, output_model: nil, projection: nil)
        @definition = Definition.coerce(definition)
        @entries = extract_entries(entries: entries, output_model: output_model,
                                   projection: projection)
        @diagnostics = []
        @vocabularies = @definition.vocabulary_map
        @resources = {}
        @warned_locales = {}
      end

      def evaluate
        @diagnostics = Validator.new(@definition).validate
        @entries.each { |entry| map_entry(entry) }
        output_model = build_output_model
        Result.new(
          output_model: output_model, diagnostics: @diagnostics,
          lineage: lineage_for(output_model)
        )
      end

      private

      # --- input -----------------------------------------------------------

      def extract_entries(entries:, output_model:, projection:)
        return Array(entries).compact unless entries.nil?

        model = output_model || projection
        model = model.output_model if model.is_a?(NextGraph::Projection::Result)
        if model.is_a?(NextGraph::Projection::OutputModel)
          return Array(model.entries)
        end
        return Array(model) if model.is_a?(Array)
        return [model] if model.is_a?(NextGraph::Projection::Entry)

        []
      end

      # --- mapping one entry ----------------------------------------------

      def map_entry(entry)
        mapping = @definition.kind_mapping_for(entry.kind)
        if mapping.nil?
          @diagnostics << Diagnostics.error(
            "no interop kind mapping for node kind #{entry.kind.inspect} " \
            "(entry #{entry.id.inspect})",
            code: "mxg:interop/unknown-kind",
            params: { "kind" => entry.kind.to_s, "entry" => entry.id.to_s },
            remediation: "add a kind_mappings entry for the kind or a '*' mapping",
          )
          return
        end

        iri = subject_iri(entry, mapping)
        return if iri.nil?

        types = rdf_types_for(mapping)
        return if types.empty?

        resource = resource_for(iri, entry)
        types.each { |type| resource[:types] << type unless resource[:types].include?(type) }
        emit_title(entry, mapping, iri)
        emit_aliases(entry, mapping, iri)
        emit_properties(entry, mapping, iri)
        emit_identifiers(entry, iri)
        emit_federations(entry, iri)
      end

      # --- subject IRI / address translation ------------------------------

      def subject_iri(entry, mapping)
        address = @definition.address
        scheme = address.nil? ? "iri" : address.scheme_value
        template = mapping.address_template.to_s
        if template.empty? && !address.nil?
          template = address.template.to_s
        end
        if template.empty?
          if address.nil? || address.base.to_s.empty?
            fallback = entry.address.to_s
            return fallback if absolute_reference?(fallback)
            return nil if fallback.empty?

            return invalid_address(entry, fallback, scheme,
                                   "is not an absolute IRI and no address template is declared")
          end
          template = "{base}/{kind}/{stem}"
        end

        values = template_values(entry)
        if template.include?("{unit}") && values["unit"].to_s.empty?
          attribute = address.unit_attribute.to_s
          attribute = "symbol" if attribute.empty?
          symbol = lookup(entry, attribute).to_s
          @diagnostics << Diagnostics.error(
            "unit #{symbol.inspect} is not mapped for entry #{entry.id.inspect}",
            code: "mxg:interop/unknown-unit",
            params: { "unit" => symbol, "entry" => entry.id.to_s },
            remediation: "declare the unit under units:",
          )
          return nil
        end

        unknown = template.scan(/\{([^}]+)\}/).flatten.uniq - AddressTranslation::PLACEHOLDERS
        unless unknown.empty?
          @diagnostics << Diagnostics.error(
            "address template #{template.inspect} has unknown placeholder(s) #{unknown.join(', ')}",
            code: "mxg:interop/invalid-template",
            params: { "template" => template, "placeholders" => unknown },
          )
          return nil
        end

        rendered = render_template(template, values)
        validate_address(entry, rendered, scheme)
      end

      def validate_address(entry, rendered, scheme)
        case scheme
        when "urn"
          return rendered if rendered.start_with?("urn:")

          invalid_address(entry, rendered, scheme, "must be a urn: URN")
        when "doi"
          return rendered if rendered.start_with?("https://doi.org/", "doi:")

          invalid_address(entry, rendered, scheme, "must be a DOI (https://doi.org/… or doi:…)")
        else
          return rendered if absolute_reference?(rendered)

          invalid_address(entry, rendered, scheme, "is not an absolute IRI")
        end
      end

      def invalid_address(entry, rendered, scheme, reason)
        @diagnostics << Diagnostics.error(
          "minted address #{rendered.inspect} for entry #{entry.id.inspect} #{reason}",
          code: "mxg:interop/invalid-address",
          params: {
            "entry" => entry.id.to_s, "address" => rendered.to_s,
            "scheme" => scheme.to_s,
          },
          remediation: "fix the address template/base or scheme of the mapping",
        )
        nil
      end

      def template_values(entry)
        address = @definition.address
        title = entry.title.to_s.empty? ? entry.id.to_s : entry.title.to_s
        {
          "base" => address&.base.to_s,
          "address" => entry.address.to_s,
          "kind" => entry.kind.to_s,
          "id" => entry.id.to_s,
          "stem" => stem_for(entry),
          "slug" => slug(title),
          "title_slug" => slug(title),
          "namespace" => @definition.target_vocabulary.to_s,
          "locale" => locale_tag(entry, warn: false).to_s,
          "edition" => entry_variant(entry, "edition"),
          "unit" => unit_iri_for_entry(entry).to_s,
        }
      end

      def render_template(template, values)
        template.gsub(/\{([^}]+)\}/) do
          values[Regexp.last_match(1)].to_s
        end
      end

      def stem_for(entry)
        rule = Array(@definition.stems).find { |candidate| candidate.matches?(entry.kind) }
        return rule.apply(entry) unless rule.nil?

        default_stem(entry)
      end

      def default_stem(entry)
        raw = entry.address.to_s
        raw = entry.id.to_s if raw.empty?
        segment = raw.split(%r{[#/]}).last
        segment = raw if segment.to_s.empty?
        slug(segment)
      end

      def slug(text)
        value = text.to_s.downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-+|-+\z/, "")
        value.empty? ? "entry" : value
      end

      # --- references / RDF types -----------------------------------------

      def rdf_types_for(mapping)
        mapping.rdf_types.filter_map { |type| expand_reference(type) }.uniq
      end

      def expand_reference(value)
        text = value.to_s
        return nil if text.empty?
        return text if absolute_reference?(text)

        prefix, local = text.split(":", 2)
        namespace = @vocabularies[prefix]
        return nil if namespace.nil? || local.to_s.empty?

        "#{namespace}#{local}"
      end

      def absolute_reference?(value)
        text = value.to_s
        return true if text.match?(%r{\A[a-z][a-z0-9+.-]*://\S+\z})
        return true if %w[urn: mailto: tag: info:].any? { |scheme| text.start_with?(scheme) }

        false
      end

      # --- labels ----------------------------------------------------------

      def emit_title(entry, mapping, subject)
        title = entry.title.to_s
        return if title.empty?

        predicate_value = mapping.label_predicate.to_s
        predicate_value = "rdfs:label" if predicate_value.empty?
        predicate = expand_reference(predicate_value)
        return if predicate.nil?

        add_triple(subject, predicate,
                   Literal.new(value: title, language: language_for(entry, true)))
      end

      # --- aliases ---------------------------------------------------------

      def emit_aliases(entry, mapping, subject)
        aliases = Array(entry.aliases).map(&:to_s).reject(&:empty?)
        return if aliases.empty?

        address = @definition.address
        mode = address.nil? ? "literal" : address.alias_mode_value
        predicate_value = first_present(mapping.alias_predicate, address&.alias_predicate)
        if predicate_value.empty?
          predicate_value = mode == "iri" ? "owl:sameAs" : "skos:altLabel"
        end
        predicate = expand_reference(predicate_value)
        return if predicate.nil?

        aliases.each do |value|
          if mode == "iri"
            iri = alias_iri(entry, value)
            add_triple(subject, predicate, IriTerm.new(iri: iri)) unless iri.nil?
          else
            add_triple(subject, predicate,
                       Literal.new(value: value, language: language_for(entry, true)))
          end
        end
      end

      def alias_iri(entry, value)
        return value if absolute_reference?(value)

        template = @definition.address&.alias_template.to_s
        if template.empty?
          @diagnostics << Diagnostics.error(
            "alias #{value.inspect} on entry #{entry.id.inspect} is not an IRI " \
            "and address.alias_template is not declared",
            code: "mxg:interop/invalid-alias",
            params: { "alias" => value, "entry" => entry.id.to_s },
            remediation: "declare address.alias_template or use literal aliases",
          )
          return nil
        end
        values = template_values(entry).merge("alias" => value)
        rendered = render_template(template, values)
        unless absolute_reference?(rendered)
          @diagnostics << Diagnostics.error(
            "alias template rendered #{rendered.inspect} for entry #{entry.id.inspect}, not an IRI",
            code: "mxg:interop/invalid-alias",
            params: { "alias" => value, "rendered" => rendered, "entry" => entry.id.to_s },
          )
          return nil
        end
        rendered
      end

      # --- properties ------------------------------------------------------

      def emit_properties(entry, mapping, subject)
        Array(mapping.properties).each do |property|
          value = lookup(entry, property.source)
          if property.required? && blank_value?(value)
            @diagnostics << Diagnostics.error(
              "required property #{property.source.inspect} is missing on entry #{entry.id.inspect}",
              code: "mxg:interop/missing-property",
              params: {
                "entry" => entry.id.to_s,
                "source" => property.source.to_s,
                "predicate" => property.predicate.to_s,
              },
            )
            next
          end
          next if blank_value?(value)

          predicate = expand_reference(property.predicate)
          next if predicate.nil?

          values = value.is_a?(Array) ? value : [value]
          values = values.reject { |item| blank_value?(item) }
          next if values.empty?

          if property.as_iri?
            values.each do |item|
              object = iri_object_for(entry, property, item)
              add_triple(subject, predicate, object) unless object.nil?
            end
          elsif property.unit.to_s.empty?
            values.each do |item|
              literal = literal_for(entry, property, item)
              add_triple(subject, predicate, literal) unless literal.nil?
            end
          else
            emit_unit_property(entry, property, predicate, subject, values)
          end
        end
      end

      def iri_object_for(entry, property, item)
        if !item.is_a?(String) && !item.is_a?(Symbol)
          @diagnostics << Diagnostics.error(
            "property #{property.source.inspect} on entry #{entry.id.inspect} " \
            "expects an IRI, got #{item.inspect}",
            code: "mxg:interop/invalid-value",
            params: {
              "entry" => entry.id.to_s, "source" => property.source.to_s,
              "value" => item.to_s,
            },
          )
          return nil
        end
        value = item.to_s
        expanded = expand_reference(value)
        return IriTerm.new(iri: expanded) unless expanded.nil?

        @diagnostics << Diagnostics.error(
          "property #{property.source.inspect} on entry #{entry.id.inspect} " \
          "holds #{value.inspect}, which is not an IRI or known CURIE",
          code: "mxg:interop/invalid-value",
          params: {
            "entry" => entry.id.to_s, "source" => property.source.to_s,
            "value" => value,
          },
        )
        nil
      end

      def literal_for(entry, property, item)
        if item.is_a?(Hash) || item.is_a?(GraphRecord)
          @diagnostics << Diagnostics.error(
            "property #{property.source.inspect} on entry #{entry.id.inspect} holds a " \
            "nested structure; map it through a property path",
            code: "mxg:interop/invalid-value",
            params: { "entry" => entry.id.to_s, "source" => property.source.to_s },
          )
          return nil
        end

        language = language_for(entry, property.language_tagged?)
        return Literal.new(value: item.to_s, language: language) unless language.nil?

        datatype = nil
        unless property.datatype.to_s.empty?
          datatype = expand_reference(property.datatype)
          return nil if datatype.nil?
        end
        datatype ||= default_datatype_for(item)
        Literal.new(value: scalar_value(item), datatype: datatype)
      end

      def scalar_value(item)
        case item
        when true then "true"
        when false then "false"
        else item.to_s
        end
      end

      def default_datatype_for(item)
        case item
        when Integer then expand_reference("xsd:integer")
        when Float then expand_reference("xsd:decimal")
        when true, false then expand_reference("xsd:boolean")
        else nil
        end
      end

      def emit_unit_property(entry, property, predicate, subject, values)
        symbol = lookup(entry, property.unit).to_s
        mappings = unit_mappings_for(symbol)
        if symbol.empty? || mappings.empty?
          @diagnostics << Diagnostics.error(
            "unit #{symbol.inspect} is not mapped for entry #{entry.id.inspect}",
            code: "mxg:interop/unknown-unit",
            params: {
              "unit" => symbol, "entry" => entry.id.to_s,
              "source" => property.source.to_s,
            },
            remediation: "declare the unit under units:",
          )
          return
        end

        conversion = mappings.find(&:conversion?) || mappings.first
        values.each do |item|
          numeric = numeric_value(item)
          if numeric.nil?
            @diagnostics << Diagnostics.error(
              "property #{property.source.inspect} on entry #{entry.id.inspect} holds " \
              "non-numeric value #{item.inspect} for unit conversion",
              code: "mxg:interop/invalid-value",
              params: {
                "entry" => entry.id.to_s, "source" => property.source.to_s,
                "value" => item.to_s,
              },
            )
            next
          end
          converted = apply_conversion(numeric, conversion)
          datatype = if property.datatype.to_s.empty?
                       expand_reference("xsd:decimal")
                     else
                       expand_reference(property.datatype)
                     end
          next if datatype.nil?

          add_triple(
            subject, predicate,
            Literal.new(value: format_number(converted), datatype: datatype)
          )
        end

        mappings.each do |unit|
          unit_predicate = unit.predicate.to_s
          unit_predicate = property.unit_predicate.to_s if unit_predicate.empty?
          unit_predicate = default_unit_predicate(unit) if unit_predicate.empty?
          unit_predicate_iri = expand_reference(unit_predicate)
          target = expand_reference(unit.target)
          next if unit_predicate_iri.nil? || target.nil?

          add_triple(subject, unit_predicate_iri, IriTerm.new(iri: target))
        end
      end

      def numeric_value(item)
        return item.to_f if item.is_a?(Numeric)

        Float(item.to_s)
      rescue ArgumentError, TypeError
        nil
      end

      def apply_conversion(value, unit)
        factor = unit.nil? || unit.factor.nil? ? 1.0 : unit.factor.to_f
        offset = unit.nil? || unit.offset.nil? ? 0.0 : unit.offset.to_f
        value * factor + offset
      end

      def format_number(value)
        return value.to_i.to_s if value.finite? && value == value.round

        value.to_s
      end

      def default_unit_predicate(unit)
        case unit.vocabulary.to_s
        when "om" then "om:hasUnit"
        when "", "qudt" then "qudt:unit"
        else "#{unit.vocabulary}:unit"
        end
      end

      def unit_mappings_for(symbol)
        Array(@definition.units).select { |unit| unit.matches?(symbol) }
      end

      def unit_iri_for_entry(entry)
        address = @definition.address
        attribute = address.nil? ? "symbol" : address.unit_attribute.to_s
        attribute = "symbol" if attribute.empty?
        symbol = lookup(entry, attribute).to_s
        return nil if symbol.empty?

        mapping = unit_mappings_for(symbol).first
        mapping.nil? ? nil : expand_reference(mapping.target)
      end

      # --- locale ----------------------------------------------------------

      def locale_tag(entry, warn: true)
        policy = @definition.locale
        raw = entry_variant(entry, "locale")
        raw = entry_variant(entry, "language") if raw.empty?
        if policy.nil?
          return raw.empty? ? nil : raw
        end
        if raw.empty?
          fallback = policy.default.to_s
          return fallback.empty? ? nil : fallback
        end
        if policy.mapped?(raw)
          tag = policy.tag_for(raw).to_s
          return tag.empty? ? nil : tag
        end
        fallback = policy.default.to_s.empty? ? raw : policy.default.to_s
        warn_unmapped_locale(entry, raw, fallback) if warn
        fallback.empty? ? nil : fallback
      end

      def warn_unmapped_locale(entry, raw, fallback)
        key = [entry.id.to_s, raw]
        return if @warned_locales[key]

        @warned_locales[key] = true
        @diagnostics << Diagnostics.warning(
          "locale #{raw.inspect} on entry #{entry.id.inspect} is not mapped; " \
          "using #{fallback.inspect}",
          code: "mxg:interop/unmapped-locale",
          params: { "locale" => raw, "entry" => entry.id.to_s, "fallback" => fallback },
          remediation: "declare the locale under locale.tags",
        )
      end

      def tagged_literals?
        policy = @definition.locale
        policy.nil? || policy.tagged_literals?
      end

      def language_for(entry, tagged)
        return nil unless tagged && tagged_literals?

        locale_tag(entry, warn: true)
      end

      # --- identifiers -----------------------------------------------------

      def emit_identifiers(entry, subject)
        Array(@definition.identifiers).each do |rule|
          next unless rule.matches?(entry.kind)

          source_key = rule.source.to_s
          source_key = "address" if source_key.empty?
          source_value = lookup(entry, source_key)
          next if blank_value?(source_value)

          source_value = source_value.compact.first if source_value.is_a?(Array)
          next if blank_value?(source_value)

          iri = mint_identifier(entry, rule, source_value)
          next if iri.nil?

          predicate_value = rule.predicate.to_s
          predicate_value = "dcterms:identifier" if predicate_value.empty?
          predicate = expand_reference(predicate_value)
          next if predicate.nil?

          add_triple(
            subject, predicate,
            Literal.new(value: iri, datatype: expand_reference("xsd:anyURI"))
          )
        end
      end

      def mint_identifier(entry, rule, source_value)
        scheme = rule.scheme_value
        template = rule.template.to_s
        if template.empty?
          case scheme
          when "urn"
            template = "urn:{namespace}:{kind}:{stem}"
          when "doi"
            return nil
          else
            return source_value.to_s
          end
        end

        values = template_values(entry).merge("value" => source_value.to_s)
        unknown = template.scan(/\{([^}]+)\}/).flatten.uniq - IdentifierMinting::PLACEHOLDERS
        unless unknown.empty?
          @diagnostics << Diagnostics.error(
            "identifier template #{template.inspect} has unknown placeholder(s) #{unknown.join(', ')}",
            code: "mxg:interop/invalid-template",
            params: { "template" => template, "placeholders" => unknown },
          )
          return nil
        end
        rendered = render_template(template, values)

        valid = case scheme
                when "urn" then rendered.start_with?("urn:")
                when "doi" then rendered.start_with?("https://doi.org/", "doi:")
                else absolute_reference?(rendered)
                end
        return rendered if valid

        @diagnostics << Diagnostics.error(
          "minted #{scheme} identifier #{rendered.inspect} for entry #{entry.id.inspect} is invalid",
          code: "mxg:interop/invalid-identifier",
          params: {
            "entry" => entry.id.to_s, "scheme" => scheme,
            "identifier" => rendered.to_s,
          },
        )
        nil
      end

      # --- federation ------------------------------------------------------

      def emit_federations(entry, subject)
        Array(@definition.federations).each do |hook|
          next unless hook.matches?(entry.kind)

          source_key = hook.source.to_s
          source_key = "identifiers" if source_key.empty?
          source = lookup(entry, source_key)
          next if blank_value?(source)

          federation_entries(source, hook).each do |item|
            iri = federation_iri(entry, hook, item[:value], item[:vocabulary])
            next if iri.nil?

            predicate_value = hook.predicate.to_s
            predicate_value = "skos:exactMatch" if predicate_value.empty?
            predicate = expand_reference(predicate_value)
            next if predicate.nil?

            add_triple(subject, predicate, IriTerm.new(iri: iri))
          end
        end
      end

      def federation_entries(source, hook)
        items = if source.is_a?(Hash) || source.is_a?(GraphRecord)
                  source.to_a.flat_map do |key, value|
                    list = value.is_a?(Array) ? value : [value]
                    list.map { |item| { vocabulary: key.to_s, value: item.to_s } }
                  end
                else
                  list = source.is_a?(Array) ? source : [source]
                  list.map { |item| { vocabulary: hook.vocabulary.to_s, value: item.to_s } }
                end
        wanted = hook.vocabulary.to_s
        return items if wanted.empty?

        items.select { |item| item[:vocabulary].casecmp?(wanted) }
      end

      def federation_iri(entry, hook, value, vocabulary)
        template = hook.template.to_s
        namespace = hook.namespace.to_s
        if namespace.empty? && @vocabularies.key?(vocabulary)
          namespace = @vocabularies[vocabulary].to_s
        end
        if template.empty?
          return value if absolute_reference?(value)
          if namespace.empty?
            @diagnostics << Diagnostics.error(
              "federation value #{value.inspect} on entry #{entry.id.inspect} is not an IRI " \
              "and no template or namespace is declared",
              code: "mxg:interop/invalid-federation",
              params: { "entry" => entry.id.to_s, "value" => value },
              remediation: "declare a federation template or namespace",
            )
            return nil
          end
          return "#{namespace}#{value}"
        end

        unknown = template.scan(/\{([^}]+)\}/).flatten.uniq - FederationHook::PLACEHOLDERS
        unless unknown.empty?
          @diagnostics << Diagnostics.error(
            "federation template #{template.inspect} has unknown placeholder(s) #{unknown.join(', ')}",
            code: "mxg:interop/invalid-template",
            params: { "template" => template, "placeholders" => unknown },
          )
          return nil
        end
        values = template_values(entry).merge(
          "value" => value, "vocabulary" => vocabulary, "namespace" => namespace,
        )
        rendered = render_template(template, values)
        return rendered if absolute_reference?(rendered)

        @diagnostics << Diagnostics.error(
          "federation template rendered #{rendered.inspect} for entry #{entry.id.inspect}, not an IRI",
          code: "mxg:interop/invalid-federation",
          params: { "entry" => entry.id.to_s, "value" => value, "rendered" => rendered },
        )
        nil
      end

      # --- entry value lookup ---------------------------------------------

      def lookup(entry, source)
        key = source.to_s
        return nil if key.empty?

        case key
        when "$id" then entry.id
        when "$title" then entry.title
        when "$address" then entry.address
        when "$content_hash" then entry.content_hash
        else
          path = key.delete_prefix("attributes.")
          value = attribute_path(entry.attributes, path)
          if value.nil? && path.start_with?("metadata.")
            value = attribute_path(entry.attributes, path.delete_prefix("metadata."))
          end
          return value unless value.nil?

          case key
          when "id" then entry.id
          when "title" then entry.title
          when "address" then entry.address
          end
        end
      end

      def attribute_path(attributes, path)
        return nil if attributes.nil?

        path = path.to_s
        return attributes if path.empty?

        path.split(".").reduce(attributes) do |current, part|
          break nil if current.nil?

          if current.is_a?(GraphRecord)
            if current.key?(part)
              current[part]
            elsif current.key?(part.to_sym)
              current[part.to_sym]
            end
          elsif current.is_a?(Hash)
            if current.key?(part)
              current[part]
            else
              current[part.to_sym]
            end
          end
        end
      end

      def blank_value?(value)
        case value
        when nil then true
        when String, Array, Hash, GraphRecord then value.empty?
        else false
        end
      end

      def entry_variant(entry, field)
        if entry.is_a?(NextGraph::Projection::Entry)
          entry.variant_value(field).to_s
        elsif entry.is_a?(NextGraph::Projection::Node)
          entry.variant(field).to_s
        else
          ""
        end
      end

      def first_present(*values)
        values.map(&:to_s).find { |value| !value.empty? }.to_s
      end

      # --- resources -------------------------------------------------------

      def resource_for(iri, entry)
        @resources[iri] ||= { types: [], triples: [], source_ids: [] }
        @resources[iri][:source_ids] << entry.id.to_s
        @resources[iri]
      end

      def add_triple(subject, predicate, object)
        resource = @resources[subject]
        return if resource.nil?

        resource[:triples] << Triple.new(
          subject: subject, predicate: predicate, object: object
        )
      end

      def build_output_model
        resources = @resources.keys.sort.map do |iri|
          data = @resources[iri]
          triples = data[:triples].uniq { |t| [t.predicate, t.object.sort_key] }
          Resource.new(
            iri: iri, types: data[:types], triples: triples,
            source_ids: data[:source_ids]
          )
        end
        OutputModel.new(
          name: @definition.name, resources: resources,
          vocabularies: @vocabularies, definition: @definition
        )
      end

      def lineage_for(output_model)
        {
          "schema_version" => "1",
          "mapping" => {
            "name" => @definition.name.to_s,
            "schema_version" => @definition.schema_version.to_s,
            "sha256" => GraphCanonical.digest(@definition.report),
          },
          "resources" => output_model.resources.size,
          "triples" => output_model.triples.size,
          "node_set" => output_model.resources.flat_map do |resource|
            resource.source_ids.map do |id|
              { "id" => id, "iri" => resource.iri }
            end
          end,
        }
      end
    end
  end
end
