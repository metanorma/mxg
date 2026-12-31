# frozen_string_literal: true

require "pathname"
require "expressir"
require "lutaml/model"

module NextGraph
  module Validation
    # One mapping-drift finding: its stable identity key
    # ("<module mapping path>|<kind>|<detail>"), the mapping file (relative
    # to the documents path), the finding kind and the detail text.
    class MappingDriftEntry < Lutaml::Model::Serializable
      attribute :key, :string
      attribute :file, :string
      attribute :kind, :string
      attribute :detail, :string

      key_value do
        map "key", to: :key
        map "file", to: :file
        map "kind", to: :kind
        map "detail", to: :detail
      end
    end

    # The mapping-drift report: the scanned drift entries.
    class MappingDriftReport < Lutaml::Model::Serializable
      include PrettyJson

      attribute :entries, MappingDriftEntry, collection: true

      key_value do
        map "entries", to: :entries, value_map: EMPTY
      end

      def keys
        Array(entries).map(&:key)
      end
    end

    # Mapping validation surfaced in builds (expressir
    # TODO.suma-improvements/05): validate every module mapping.yaml — its
    # <<express:...>> links and reference paths — against the parsed module
    # corpus, and compare the drift against a committed baseline so only NEW
    # drift fails a build.
    #
    # Owns: module discovery, the shared repository parse, per-module
    # validation, and the baseline comparison. Does not own: presentation
    # and exit codes (the CLI adapter), or the validation rules
    # (Expressir::Mapping does).
    class MappingDrift
      ModuleRecord = Struct.new(:mapping, :schemas, keyword_init: true)

      MAPPING_GLOB = "**/mapping.yaml"
      MODULE_SCHEMAS = %w[arm.exp mim.exp].freeze

      attr_reader :documents_path, :stepmod

      # +stepmod+ overrides where closure schema resolution looks up
      # USE/REFERENCE dependencies (STEPmod `schemas/**/<name>.exp`
      # layout); it defaults to +documents_path+ itself.
      def initialize(documents_path, stepmod: nil)
        @documents_path = Pathname.new(documents_path.to_s).expand_path
        @stepmod = stepmod
      end

      # Every module mapping under documents_path that has arm/mim schemas
      # next to it.
      def discover
        Dir[documents_path.join(MAPPING_GLOB).to_s].filter_map do |mapping|
          schemas = module_schemas(File.dirname(mapping))
          ModuleRecord.new(mapping: mapping, schemas: schemas) if schemas.any?
        end
      end

      # Validate every discovered module against one shared repository.
      # @return [MappingDriftReport]
      def scan
        modules = discover
        return MappingDriftReport.new(entries: []) if modules.empty?

        paths, gaps = closure(modules)
        repository = Expressir::Express::Parser.from_files(paths)
        entries = gaps + modules.flat_map do |mod|
          drift_for(mod, repository)
        end
        MappingDriftReport.new(entries: entries)
      end

      # Scan and compare against the baseline file.
      # @return [[MappingDriftReport, Array<MappingDriftEntry>]] the full
      #   report and the entries not present in the baseline (the NEW drift)
      def check(baseline_path)
        known = KeyBaseline.load(baseline_path).keys
        report = scan
        fresh = Array(report.entries).reject { |entry| known.include?(entry.key) }
        [report, fresh]
      end

      private

      def module_schemas(dir)
        MODULE_SCHEMAS
          .map { |name| File.join(dir, name) }
          .select { |path| File.file?(path) }
      end

      # The repository covers every module schema plus its transitive
      # USE/REFERENCE closure — reference paths name resource-schema types
      # the modules themselves never declare. A schema the corpus does not
      # carry (e.g. external PLIB templates) becomes a closure gap entry
      # instead of aborting the whole scan; the affected module still
      # validates against its own schemas.
      def closure(modules)
        paths = []
        gaps = []
        modules.each do |mod|
          mod.schemas.each do |root|
            paths.concat(closure_of(root, mod.mapping, gaps))
          end
        end
        [paths.compact.uniq, gaps]
      end

      def closure_of(root, mapping_path, gaps)
        Expressir::Commands::ParityInputs.closure_paths(root,
                                                        stepmod: stepmod_root)
      rescue StandardError => e
        gaps << entry_for(mapping_path, "closure", e.message)
        [root]
      end

      def stepmod_root
        stepmod || documents_path.to_s
      end

      def drift_for(mod, repository)
        mapping_path = mod.mapping
        document = begin
          Expressir::Mapping.load_file(mapping_path)
        rescue StandardError => e
          return [entry_for(mapping_path, "load", e.message)]
        end

        unknown = Expressir::Mapping.unknown_links(document, repository)
        unknown.map do |link|
          entry_for(mapping_path, "unknown_link", link.text)
        end + refpath_issues(mapping_path, document, repository)
      end

      def refpath_issues(mapping_path, document, repository)
        Expressir::Mapping.refpaths(document).flat_map do |location, content|
          parsed = Expressir::Mapping::RefPath.parse(content)
          parse_error_entries(mapping_path, location, parsed) +
            validate_entries(mapping_path, location, parsed, repository)
        end
      end

      def parse_error_entries(mapping_path, location, parsed)
        parsed.parse_errors.map do |error|
          entry_for(mapping_path, "refpath", "#{location}: #{error}")
        end
      end

      def validate_entries(mapping_path, location, parsed, repository)
        Expressir::Mapping::RefPath.validate(parsed, repository).map do |issue|
          detail = "#{location} [step #{issue.step}]: #{issue.message}"
          entry_for(mapping_path, "refpath", detail)
        end
      end

      def entry_for(mapping_path, kind, detail)
        relative_path = relative(mapping_path)
        MappingDriftEntry.new(
          key: "#{relative_path}|#{kind}|#{detail}",
          file: relative_path,
          kind: kind,
          detail: detail,
        )
      end

      def relative(path)
        Pathname.new(path).expand_path.relative_path_from(documents_path).to_s
      end
    end
  end
end
