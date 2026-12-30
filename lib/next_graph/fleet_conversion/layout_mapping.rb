# frozen_string_literal: true

module NextGraph
  module FleetConversion
    # The canonical outputs layout mapping (#51): maps an existing worktree
    # manifest's declaration paths (including flat declarations such as
    # site.yaml / theme.yaml / pdf.xsl / assets/ and relative paths pointing
    # outside the package directory such as ../../lib/...) to canonical
    # package layout paths under outputs/... and the package directories.
    #
    # The mapping is read-only: existing worktree files are never moved or
    # deleted, and the worktree's flat flavor.yaml remains valid as a
    # fallback for the runtime readers. Converted packages declare the
    # canonical paths.
    class LayoutMapping
      CANONICAL_DIRECTORIES = {
        "inputs" => "inputs",
        "model" => "model",
        "validation" => "validation",
        "ladl" => "ladl",
        "presentation" => "presentation",
        "boilerplate" => "boilerplate",
        "i18n" => "i18n",
        "templates" => "outputs/theme/templates",
        "site" => "outputs/site",
        "theme" => "outputs/theme",
        "docx" => "outputs/docx",
        "sts" => "outputs/sts",
        "pdf" => "outputs/pdf",
        "epub" => "outputs/epub",
        "assets" => "outputs/theme/assets",
      }.freeze

      STEP_FIELDS = {
        "ladl" => %w[ladl label_selection labels],
        "i18n" => %w[i18n],
        "boilerplate" => %w[boilerplate],
        "presentation" => %w[presentation],
        "outputs" => %w[site theme docx sts pdf epub assets],
        "inputs" => %w[inputs],
        "model" => %w[model],
        "validation" => %w[validation],
      }.freeze

      # One resolved declaration of the existing manifest: the declaration
      # field, its source path (relative to the package root), the resolved
      # absolute path, the canonical destination base and whether it exists.
      class Entry
        attr_reader :field, :source, :source_path, :canonical, :kind, :exists,
                    :label_name, :label_extends

        def initialize(field:, source:, source_path:, canonical:, kind:,
                       exists:, label_name: nil, label_extends: nil)
          @field = field.to_s
          @source = source.to_s
          @source_path = source_path
          @canonical = canonical.to_s
          @kind = kind.to_s
          @exists = exists == true
          @label_name = label_name
          @label_extends = label_extends
        end

        def file?
          @kind == "file"
        end

        def directory?
          @kind == "directory"
        end

        def report
          {
            "field" => @field,
            "source" => @source,
            "source_path" => @source_path,
            "canonical" => @canonical,
            "kind" => @kind,
            "exists" => @exists,
            "label_name" => @label_name,
            "label_extends" => @label_extends,
          }.compact
        end
      end

      attr_reader :target, :source_dir

      def initialize(target:, source_dir:)
        @target = target
        @source_dir = File.expand_path(source_dir.to_s)
      end

      # the canonical destination of a declared file
      def self.file_destination(field, declared_path)
        name = File.basename(declared_path.to_s)
        case field.to_s
        when "site"
          %w[site.yaml site.yml].include?(name) ? "outputs/site/site.yaml" : "outputs/site/#{name}"
        when "theme"
          %w[theme.yaml theme.yml].include?(name) ? "outputs/theme/theme.yaml" : "outputs/theme/#{name}"
        when "pdf" then "outputs/pdf/#{name}"
        when "docx" then "outputs/docx/#{name}"
        when "sts" then "outputs/sts/#{name}"
        when "epub" then "outputs/epub/#{name}"
        when "assets" then "outputs/theme/assets/#{name}"
        when "templates" then "outputs/theme/templates/#{name}"
        when "i18n"
          %w[i18n.yaml i18n.yml].include?(name) ? "i18n.yaml" : "i18n/#{name}"
        when "boilerplate" then "boilerplate/#{name}"
        when "presentation" then "presentation/#{name}"
        when "inputs", "model", "validation" then "#{field}/#{name}"
        when "ladl", "label_selection", "labels" then "ladl/#{name}"
        else "#{field}/#{name}"
        end
      end

      def self.directory_destination(field)
        CANONICAL_DIRECTORIES.fetch(field.to_s, field.to_s)
      end

      # resolve all declaration paths of target.declarations into entries
      def entries
        @entries ||= build_entries
      end

      # [absolute source path, canonical package-relative destination] pairs
      # for one conversion step
      def pairs_for_step(step)
        fields = STEP_FIELDS.fetch(step.to_s, [])
        entries.flat_map do |entry|
          next [] unless fields.include?(entry.field)
          next [] unless entry.exists

          if entry.file?
            [[entry.source_path, entry.canonical]]
          else
            GraphCanonical.directory_files(entry.source_path).map do |relative|
              [File.join(entry.source_path, relative), "#{entry.canonical}/#{relative}"]
            end
          end
        end
      end

      def report
        entries.map(&:report)
      end

      private

      def declarations
        target.declarations.is_a?(FlavorDeclarations) ? target.declarations : nil
      end

      def build_entries
        return [] unless declarations

        entries = []
        declarations.path_pairs.each do |field, value|
          next unless value.is_a?(String) && !value.strip.empty?

          entries << entry_for(field.to_s, value)
        end
        Array(declarations.labels).each do |label|
          source = label.path.to_s
          next if source.strip.empty?

          entries << label_entry(label, source)
        end
        entries
      end

      def entry_for(field, source)
        absolute = File.expand_path(source, source_dir)
        if File.directory?(absolute)
          Entry.new(
            field: field, source: source, source_path: absolute,
            canonical: self.class.directory_destination(field),
            kind: "directory", exists: true,
          )
        elsif File.file?(absolute)
          Entry.new(
            field: field, source: source, source_path: absolute,
            canonical: self.class.file_destination(field, source),
            kind: "file", exists: true,
          )
        else
          Entry.new(
            field: field, source: source, source_path: absolute,
            canonical: self.class.file_destination(field, source),
            kind: "missing", exists: false,
          )
        end
      end

      def label_entry(label, source)
        absolute = File.expand_path(source, source_dir)
        exists = File.file?(absolute)
        Entry.new(
          field: "labels", source: source, source_path: absolute,
          canonical: self.class.file_destination("labels", source),
          kind: exists ? "file" : "missing", exists: exists,
          label_name: label.name, label_extends: label.extends,
        )
      end
    end
  end
end
