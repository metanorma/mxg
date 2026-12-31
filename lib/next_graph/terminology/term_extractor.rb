# frozen_string_literal: true

require "fileutils"
require "pathname"

module NextGraph
  module Terminology
    # Extracts every EXPRESS declaration (entity, type, function, rule,
    # constant) of the schemas in a schema manifest into Glossarist v3
    # concept documents: entity definitions with URN cross-references,
    # cleaned remarks as notes, domain/section classification, provenance
    # (schema citation, entity URN under sourced_from, owning edition),
    # stable UUIDv5 identifiers and linked localizations for the requested
    # language codes.
    class TermExtractor
      # Emitted in place of a supertype cross-reference the interface walk
      # cannot resolve: a URN would fabricate an owner for the declaration.
      UNRESOLVED_TARGET = "target unresolved"

      # The declared-element collections the citation closure accepts:
      # remarks cite types, functions and rules exactly like entities, and
      # the mis-qualification class does not care which kind carries the
      # name. EXPRESS names are unique per schema, so the broader check
      # cannot shadow the entity-only one the supertype walk relies on.
      DECLARED_ELEMENT_COLLECTIONS = %i[entities types functions rules
                                        subtype_constraints constants].freeze

      def initialize(schema_manifest_file, output_path, urn:,
                     language_code: "eng", profile: nil, edition: nil,
                     language_codes: nil)
        Terminology.ensure_ready!
        @schema_manifest_file = File.expand_path(schema_manifest_file)
        @output_path = output_path
        @language_code = language_code
        @language_codes = normalize_languages(language_code, language_codes)
        @urn = Urn.new(urn)
        @profile = SchemaProfile.fetch(profile)
        @edition = edition
      end

      # @return [Array<Array<Glossarist::V3::ManagedConcept>>] one concept
      #   list per schema in the manifest
      def call
        validate_inputs
        get_exp_files.map do |exp_file|
          extract(exp_file)
        end
      end

      private

      # The primary language is always first; additional languages produce
      # linked localizations of the same managed concept.
      def normalize_languages(primary, extra)
        ([primary] + Array(extra).map(&:to_s)).map(&:to_s).uniq
      end

      def validate_inputs
        unless File.exist?(@schema_manifest_file)
          raise Errno::ENOENT, "Specified SCHEMA_MANIFEST_FILE " \
                               "`#{@schema_manifest_file}` not found."
        end
        unless File.file?(@schema_manifest_file)
          raise Errno::ENOENT, "Specified SCHEMA_MANIFEST_FILE " \
                               "`#{@schema_manifest_file}` is not a file."
        end
      end

      def get_exp_files
        config = Expressir::SchemaManifest.from_file(@schema_manifest_file)
        paths = config.schemas.map(&:path)

        if paths.empty?
          raise Errno::ENOENT,
                "No EXPRESS files found in `#{@schema_manifest_file}`."
        end

        paths
      end

      def extract(exp_file)
        repo = Expressir::Express::Parser.from_file(exp_file)
        schema = repo.schemas.first

        raise Error, "Schema must have an associated file" unless schema.file

        classification = TermClassification.for_schema(
          id: schema.id, path: schema.file, profile: @profile,
        )
        collection = build_managed_concepts(schema, classification)
        output_data(collection)
        collection
      end

      def output_data(collection)
        output_dir = File.expand_path(@output_path)
        FileUtils.mkdir_p(output_dir)

        collection.each do |concept|
          doc = Glossarist::V3::ConceptDocument.from_managed_concept(concept)
          doc.localizations = concept.data.localizations.keys.map do |lang|
            concept.localization(lang)
          end

          # Key files by the stable identifier (schema.entity), not the
          # UUID: unchanged concepts keep their filename across
          # regenerations, and diffs of generated datasets stay readable.
          filename = "#{concept.data.id}.yaml"
          File.write(File.join(output_dir, filename), doc.to_yamls,
                     encoding: "utf-8")
        end
      end

      def build_managed_concepts(schema, classification)
        section_ref = get_section_ref(schema)

        # The citable surface is every named declaration, not only
        # entities: schema remarks cite types, functions, rules and
        # constants exactly like entities, and a concept set without them
        # leaves those citations without an anchor to resolve to.
        declaration_kinds = {
          types: :type,
          functions: :function,
          rules: :rule,
          constants: :constant,
        }

        collection = []
        Array(schema.entities).each do |declaration|
          store_declaration_concept(collection, schema, declaration,
                                    :entity, section_ref, classification)
        end
        declaration_kinds.each do |collection_attr, kind|
          Array(schema.public_send(collection_attr)).each do |declaration|
            store_declaration_concept(collection, schema, declaration, kind,
                                      section_ref, classification)
          end
        end
        collection
      end

      def store_declaration_concept(collection, schema, declaration, kind,
                                    section_ref, classification)
        managed_data = build_managed_data(schema, declaration, kind,
                                          section_ref, classification)

        managed_concept = Glossarist::V3::ManagedConcept.new.tap do |concept|
          concept.id = managed_data.id
          concept.uuid = Glossarist::Utilities::UUID.uuid_v5(
            Glossarist::Utilities::UUID::OID_NAMESPACE,
            managed_data.id,
          )
          concept.data = managed_data
          concept.schema_version = "v3"
        end

        collection << managed_concept
      end

      def build_managed_data(schema, declaration, kind, section_ref,
                             classification)
        Glossarist::V3::ManagedConceptData.new.tap do |data|
          data.id = "#{schema.id}.#{declaration.id}"
          data.localized_concepts = {}

          @language_codes.each do |language|
            localized_id = localized_concept_id(schema, declaration, language)
            localized = build_localized_concept(
              schema: schema,
              entity: declaration,
              kind: kind,
              language: language,
              uuid: localized_id,
              classification: classification,
            )
            data.localizations.store(language, localized)
            data.localized_concepts[language] = localized_id
          end

          data.domains = [section_ref] if section_ref
        end
      end

      def localized_concept_id(schema, entity, language)
        Glossarist::Utilities::UUID.uuid_v5(
          Glossarist::Utilities::UUID::OID_NAMESPACE,
          "#{schema.id}.#{entity.id}-#{language}",
        )
      end

      def build_localized_concept(schema:, entity:, kind:, language:, uuid:,
                                  classification:)
        schema_domain = classification.domain_for(schema.id)

        localized_concept_data = Glossarist::V3::ConceptData.new.tap do |data|
          data.terms = get_entity_terms(entity)
          data.definition =
            get_entity_definitions(entity, schema, classification, kind)
          data.language_code = language
          data.domain = schema_domain
          data.sources = [build_source_ref(schema, entity)]

          notes = NoteProcessor.call(
            Array(entity.remarks),
            definitions: data.definition,
            xref_to_mention: lambda do |full_ref, display|
              xref_to_mention(full_ref, display)
            end,
          )
          data.notes = notes if notes && !notes.empty?
          data.examples = []
        end

        Glossarist::V3::LocalizedConcept.new(
          data: localized_concept_data, uuid: uuid,
        )
      end

      def schema_urn(schema)
        @urn.for_schema(schema.id)
      end

      def term_urn(concept_identifier)
        @urn.for_term(concept_identifier)
      end

      def express_entity_urn(full_ref)
        @urn.for_entity(full_ref)
      end

      def urn_mention(urn, display)
        "{{#{urn},#{display}}}"
      end

      # A schema-level xref names no anchor the rendered document carries —
      # concepts anchor per declaration — so it stays plain text rather
      # than a citation that can never resolve.
      def xref_to_mention(full_ref, display)
        return display unless full_ref.include?(".")

        urn_mention(express_entity_urn(citation_ref(full_ref)), display)
      end

      # full_ref: "<qualifier>.<declaration>[.<attribute>]". The remark
      # pipeline qualifies source names with the citing schema regardless
      # of the true declarer, so a citation naming a declaration the
      # qualifier only imports mis-cites its owner. Three repairs apply,
      # each verified before it fires:
      #
      # - the qualifier canonicalizes against the manifest's schema ids
      #   case-insensitively;
      # - the interface closure re-qualifies with the declaring schema
      #   when it proves one;
      # - an attribute tail drops to its declared entity - the anchors the
      #   rendered document carries are concept anchors, so an
      #   attribute-level target can never resolve.
      def citation_ref(full_ref)
        parts = full_ref.split(".")
        return full_ref if parts.length < 2

        schema = loaded_schema(parts[0])
        return full_ref unless schema

        owner = declaring_schema_id(schema, parts[1])
        return full_ref unless owner

        [owner, parts[1]].join(".")
      end

      def get_section_ref(schema)
        return nil unless @urn

        Glossarist::ConceptReference.new(
          concept_id: "section-#{schema.id}",
          source: schema_urn(schema),
          ref_type: "section",
        )
      end

      # Provenance: the schema is the authoritative source, the entity URN
      # is what the concept is about, and the edition/version identifies
      # the owning release.
      def build_source_ref(schema, entity)
        ref = Glossarist::Citation::Ref.new
        ref.source = schema_urn(schema)
        ref.version = edition_label(schema)

        origin = Glossarist::V3::Citation.new
        origin.ref = ref
        Glossarist::V3::ConceptSource.new(
          id: schema.id,
          type: "authoritative",
          origin: origin,
          sourced_from: [entity_citation(schema, entity)],
        )
      end

      def entity_citation(schema, entity)
        ref = Glossarist::Citation::Ref.new
        ref.source = express_entity_urn("#{schema.id}.#{entity.id}")
        ref.version = edition_label(schema)

        Glossarist::V3::Citation.new.tap { |citation| citation.ref = ref }
      end

      def edition_label(schema)
        return @edition.to_s if @edition

        build_custom_locality(schema)
          .find { |locality| locality.name == "version" }&.value
      end

      def build_custom_locality(schema)
        localities = []

        version_item = Array(schema.version&.items).detect do |item|
          item.name == "version"
        end
        if version_item
          localities << Glossarist::CustomLocality.new(name: "version",
                                                       value: version_item.value)
        end

        localities
      end

      def get_entity_terms(entity)
        [
          Glossarist::Designation::Base.new(
            designation: entity.id,
            type: "expression",
            normative_status: "preferred",
          ),
        ]
      end

      def get_entity_definitions(entity, schema, classification, kind = :entity)
        definition = generate_entity_definition(entity, schema, classification,
                                                kind)
        [Glossarist::V3::DetailedDefinition.new(content: definition)]
      end

      def entity_name_to_text(entity_id)
        entity_id.downcase.gsub("_", " ")
      end

      def generate_entity_definition(entity, schema, classification,
                                     kind = :entity)
        return "" if entity.nil?

        return generate_declaration_definition(entity, kind) if
          kind != :entity

        entity_type = urn_mention(
          term_urn(classification.entity_term),
          classification.entity_display,
        )

        entity_ref = urn_mention(term_urn("express-language.entity"), "entity")

        subtypes = entity.subtype_of || []

        if subtypes.empty?
          "#{entity_type} " \
            "that represents the " \
            "#{entity_name_to_text(entity.id)} #{entity_ref}"
        else
          entity_subtypes = subtypes.map do |subtype|
            supertype_mention(schema, subtype.id)
          end

          "#{entity_type} that is a type of " \
            "#{entity_subtypes.join(' and ')} " \
            "that represents the " \
            "#{entity_name_to_text(entity.id)} #{entity_ref}"
        end
      end

      # Non-entity declarations (types, functions, rules) carry the same
      # citation surface as entities; their definitions keep the generic
      # shape - no subtype clause, no profile entity term.
      def generate_declaration_definition(declaration, kind)
        "#{kind.to_s.capitalize} that represents the " \
          "#{entity_name_to_text(declaration.id)}."
      end

      # The citation for a supertype named in +schema+: qualified with the
      # declaring schema resolved through the interface closure, or the
      # literal "target unresolved". A name the closure does not resolve —
      # absent, ambiguous, or case-variant — has no verifiable declarer.
      def supertype_mention(schema, entity_id)
        owner = declaring_schema_id(schema, entity_id)
        return UNRESOLVED_TARGET unless owner

        urn_mention(express_entity_urn("#{owner}.#{entity_id}"), entity_id)
      end

      # The schema an imported declaration is declared in, resolved through
      # +schema+'s USE-FROM closure: a local declaration wins; otherwise
      # the USE FROM edges (item-naming ones first, then bare ones) are
      # walked transitively, and a single distinct declaring schema wins.
      def declaring_schema_id(schema, entity_id)
        @declaring_schema_cache ||= {}
        @declaring_schema_cache.fetch([schema.id, entity_id]) do
          declarers = declaring_schemas(schema, entity_id, [])
          @declaring_schema_cache[[schema.id, entity_id]] =
            canonical_declarer_id(declarers.uniq.one? ? declarers.first : nil)
        end
      end

      def canonical_declarer_id(id)
        loaded_schema(id)&.id || id if id
      end

      # Distinct schema ids within +schema+'s USE-FROM closure declaring
      # +entity_id+. An interface whose item list names the declaration
      # claims it outright — those sources are terminal candidates. Bare
      # USE FROMs carry no claim, so they are walked; a bare source outside
      # the manifest cannot be verified and stands as its own candidate.
      # Each branch tracks its own visited list so sibling imports are
      # searched independently; re-entering a schema on the same branch
      # ends it.
      def declaring_schemas(schema, entity_id, visited)
        return [] if visited.include?(schema.id)

        visited << schema.id
        return [schema.id] if declares?(schema, entity_id)

        item_matches, bare_sources = use_from_sources(schema, entity_id)
        return item_matches.uniq if item_matches.any?

        walk_bare_sources(bare_sources, entity_id, visited)
      end

      def declares?(schema, name)
        DECLARED_ELEMENT_COLLECTIONS.any? do |collection|
          Array(schema.public_send(collection)).any? do |element|
            element.id == name
          end
        end
      end

      def walk_bare_sources(bare_sources, entity_id, visited)
        bare_sources.uniq.flat_map do |source|
          loaded = loaded_schema(source)
          if loaded
            declaring_schemas(loaded, entity_id, visited.dup)
          else
            [source]
          end
        end
      end

      # The interface edges of +schema+ relevant to +entity_id+: the
      # sources whose item list names it, and the bare-interface sources.
      def use_from_sources(schema, entity_id)
        item_matches = []
        bare_sources = []
        Array(schema.interfaces).each do |interface|
          case interface_claim(interface, entity_id)
          when :item then item_matches << interface.schema.id
          when :bare then bare_sources << interface.schema.id
          end
        end

        [item_matches, bare_sources]
      end

      # :item when the interface's item list names the declaration, :bare
      # for a bare interface, nil when the interface is irrelevant to it.
      def interface_claim(interface, entity_id)
        source = interface.schema&.id
        return nil unless source && %w[USE REFERENCE].include?(interface.kind)

        items = Array(interface.items)
        return :bare if items.empty?
        return :item if item_names?(items, entity_id)

        nil
      end

      def item_names?(items, entity_id)
        items.any? { |item| import_item_id(item) == entity_id }
      end

      # Sibling schema by EXPRESS id, parsed on demand from the schema
      # manifest and memoized — the walk only touches schemas a citation
      # chain actually names.
      def loaded_schema(id)
        @loaded_schemas ||= {}
        return @loaded_schemas[id] if @loaded_schemas.key?(id)

        path = manifest_path_for(id)
        @loaded_schemas[id] =
          path && Expressir::Express::Parser.from_file(path)&.schemas&.first
      end

      # The manifest path for +id+: exact match first, then case-insensitive.
      def manifest_path_for(id)
        schema_manifest_paths[id] ||
          schema_manifest_paths[canonical_schema_id(id)]
      end

      def schema_manifest_paths
        @schema_manifest_paths ||=
          Expressir::SchemaManifest.from_file(@schema_manifest_file).schemas
            .to_h { |entry| [entry.id, entry.path] }
      end

      # The manifest's canonical spelling for +id+, matched
      # case-insensitively: WG 12 sources spell the same schema both ways,
      # and the rendered anchors carry the canonical id only.
      def canonical_schema_id(id)
        schema_ids_by_lowercase[id.downcase]
      end

      def schema_ids_by_lowercase
        @schema_ids_by_lowercase ||=
          schema_manifest_paths.keys.each_with_object({}) do |known, map|
            map[known.downcase] ||= known
          end
      end

      # The imported declaration's name as written in the USE FROM list:
      # InterfaceItem carries it on #ref (the reference node), with #id
      # holding the local rename when present.
      def import_item_id(item)
        item.ref&.id || item.id
      end
    end
  end
end
