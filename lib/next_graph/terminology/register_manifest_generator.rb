# frozen_string_literal: true

require "fileutils"

module NextGraph
  module Terminology
    # Generates a Glossarist v3 register.yaml from an EXPRESS schema
    # manifest: the schema manifest is the single source of truth for
    # schema identities and paths; each schema is classified by type
    # (resource / module / application protocol), named through
    # SchemaNaming, and emitted as a hierarchical Glossarist::Section
    # tree in the profile's category order (resources before modules).
    class RegisterManifestGenerator
      DEFAULT_OWNER = "ISO/TC 184/SC 4"
      DEFAULT_STATUS = "current"
      DEFAULT_ORDERING = "systematic"
      DEFAULT_SCHEMA_TYPE = "glossarist"
      DEFAULT_SCHEMA_VERSION = "3"

      def initialize(schema_manifest_file, output_path, urn:, id:, ref:,
                     language_code: "eng", owner: DEFAULT_OWNER, profile: nil,
                     year: nil, supersedes: nil, edition: nil)
        Terminology.ensure_ready!
        @schema_manifest_file = File.expand_path(schema_manifest_file)
        @output_path = output_path
        @urn = Urn.new(urn)
        @id = id
        @ref = ref
        @language_code = language_code
        @owner = owner
        @profile = SchemaProfile.fetch(profile)
        @year = year
        @supersedes = supersedes
        @edition = edition
      end

      # Generate and write register.yaml.
      #
      # @return [Glossarist::DatasetRegister] the generated register
      def generate
        validate_inputs
        schemas = load_schemas
        register = build_register(schemas)

        FileUtils.mkdir_p(@output_path)
        output_file = File.join(@output_path, "register.yaml")
        File.write(output_file, register.to_yaml)
        register
      end

      private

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

      def load_schemas
        manifest = Expressir::SchemaManifest.from_file(@schema_manifest_file)
        schemas = manifest.schemas.sort_by { |schema| schema.id.downcase }
        if schemas.empty?
          raise ArgumentError, "No schemas found in manifest " \
                               "`#{@schema_manifest_file}`."
        end
        schemas
      end

      def build_register(schemas)
        Glossarist::DatasetRegister.new(
          schema_type: DEFAULT_SCHEMA_TYPE,
          schema_version: DEFAULT_SCHEMA_VERSION,
          id: @id,
          ref: @ref,
          urn: @urn.to_s,
          urn_aliases: @urn.aliases,
          status: DEFAULT_STATUS,
          owner: @owner,
          languages: [@language_code],
          ordering: DEFAULT_ORDERING,
          year: @year,
          supersedes: @supersedes,
          tags: edition_tags,
          sections: build_sections(schemas),
        )
      end

      # Edition metadata for the register: the dataset tag groups sibling
      # editions, and the edition number groups nothing on its own.
      def edition_tags
        tags = ["dataset:#{@id}"]
        tags << "edition:#{@edition}" if @edition
        tags
      end

      # Build a list of top-level sections, one per category, in the
      # schema profile's category order. Categories with no schemas are
      # omitted.
      def build_sections(schemas)
        groups = schemas.group_by do |schema|
          SchemaCategory.for_schema(id: schema.id, path: schema.path,
                                    profile: @profile)
        end

        SchemaCategory.for_profile(@profile).filter_map do |category|
          children = groups[category] || []
          next if children.empty?

          Glossarist::Section.new(
            id: category.id,
            names: { @language_code => category.label },
            children: section_children(category, children),
          )
        end
      end

      # Application protocols are grouped one level deeper: the schemas of
      # one AP publication (its `_arm`/`_mim` pair) become the children of
      # a per-AP parent section, so the register mirrors the publication
      # bundling.
      def section_children(category, schemas)
        if category == SchemaCategory::APPLICATION_PROTOCOLS
          build_ap_publication_sections(schemas)
        else
          schemas.map { |schema| build_section(schema) }
        end
      end

      # Build one parent section per AP publication, keyed by the AP's
      # base identity (the schema id with its ARM/MIM suffix stripped).
      def build_ap_publication_sections(schemas)
        schemas.group_by { |schema| ap_base_id(schema.id) }
          .sort_by { |base, _| base }
          .map do |base, members|
            Glossarist::Section.new(
              id: base,
              names: {
                @language_code => "Application Protocol: " \
                                  "#{SchemaNaming.display_name(base, profile: @profile)}",
              },
              children: members.sort_by { |schema| schema.id.downcase }
                .map { |schema| build_section(schema) },
            )
          end
      end

      def ap_base_id(id)
        %w[_arm _mim].each do |suffix|
          return id.delete_suffix(suffix) if id.downcase.end_with?(suffix)
        end
        id
      end

      def build_section(schema)
        Glossarist::Section.new(
          id: schema.id,
          names: {
            @language_code => SchemaNaming.prefixed_name(
              schema.id, path: schema.path, profile: @profile
            ),
          },
        )
      end
    end
  end
end
