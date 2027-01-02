# frozen_string_literal: true

module NextGraph
  module FleetConversion
    # Maps a legacy flavor gem's resource directory (`lib/metanorma/<id>/`)
    # onto the canonical v1 package layout (#51): themes/<id>/* to
    # outputs/theme/ (the presentation site profile to presentation/),
    # label styles to ladl/, i18n tables to i18n/, boilerplate to
    # boilerplate/, PDF XSL to outputs/pdf/, DOCX data to outputs/docx/,
    # STS data to outputs/sts/, RNG grammars to inputs/ and validation/,
    # validation policy/profile data to validation/ and rendering style
    # configuration to presentation/.
    #
    # Ruby source files (.rb) and other code are never mapped: the package
    # is a data package and the legacy gem remains the code shim. The
    # mapping is read-only; legacy source files are never moved or deleted.
    class LegacyLayoutMapping
      MEDIA_EXTENSIONS = %w[
        .svg .png .jpg .jpeg .gif .pdf .emf .woff .woff2 .ttf .otf
      ].freeze

      DOCX_DATA_FILES = %w[
        cover_layout numbering sections style_inventory style_mapping
        doctype_overrides document_properties doc_defaults
        document_metadata styles
      ].freeze

      DOCX_EXTENSIONS = %w[.docx .dotx .docm].freeze

      STEP_BY_FIELD = {
        "ladl" => "ladl",
        "i18n" => "i18n",
        "boilerplate" => "boilerplate",
        "presentation" => "presentation",
        "outputs" => "outputs",
        "inputs" => "inputs",
        "model" => "model",
        "validation" => "validation",
      }.freeze

      # One mapped legacy data file: the legacy relative path, its absolute
      # source path, the canonical package-relative destination and the
      # conversion step that copies it.
      class Entry
        attr_reader :source, :source_path, :canonical, :field, :step

        def initialize(source:, source_path:, canonical:, field:, step:)
          @source = source.to_s
          @source_path = source_path
          @canonical = canonical.to_s
          @field = field.to_s
          @step = step.to_s
        end

        def report
          {
            "source" => source,
            "canonical" => canonical,
            "field" => field,
            "step" => step,
          }
        end
      end

      attr_reader :source_dir, :id

      def initialize(source_dir:, id: nil)
        @source_dir = File.expand_path(source_dir.to_s)
        @id = id.to_s
      end

      def entries
        @entries ||= build_entries
      end

      # [absolute source path, canonical package-relative destination] pairs
      # for one conversion step
      def pairs_for_step(step)
        entries.select { |entry| entry.step == step.to_s }
               .map { |entry| [entry.source_path, entry.canonical] }
      end

      def report
        entries.map(&:report)
      end

      private

      def build_entries
        return [] unless File.directory?(source_dir)

        GraphCanonical.directory_files(source_dir).filter_map do |relative|
          next if code_file?(relative)

          destination = destination_for(relative)
          next if destination.nil?

          canonical, field = destination
          Entry.new(
            source: relative,
            source_path: File.join(source_dir, relative),
            canonical: canonical,
            field: field,
            step: STEP_BY_FIELD.fetch(field, field),
          )
        end
      end

      def code_file?(relative)
        name = File.basename(relative)
        return true if name.start_with?(".") && name != "."

        %w[.rb .rake .gemspec].include?(File.extname(name)) ||
          %w[Gemfile Rakefile].include?(name) ||
          relative.split("/").include?("node_modules")
      end

      # [canonical destination, declaration field] of a legacy data file
      def destination_for(relative)
        name = File.basename(relative)

        if (match = relative.match(%r{\Athemes/[^/]+/(.+)\z}))
          rest = match[1]
          return ["presentation/site.yaml", "presentation"] if site_yaml?(rest)
          return ["outputs/theme/#{rest}", "outputs"]
        end
        if (match = relative.match(%r{\Ai18n/(.+)\z}))
          return ["i18n/#{match[1]}", "i18n"]
        end
        if (match = relative.match(%r{\Aladl/(.+)\z}))
          return ["ladl/#{match[1]}", "ladl"]
        end
        if (match = relative.match(%r{\Aboilerplate/(.+)\z}))
          return ["boilerplate/#{match[1]}", "boilerplate"]
        end
        if (match = relative.match(%r{\Apresentation/(.+)\z}))
          return ["presentation/#{match[1]}", "presentation"]
        end
        if (match = relative.match(%r{\A(?:pdf/(?:xsl/)?|)([^/]+\.xsl)\z}))
          return ["outputs/pdf/#{File.basename(match[1])}", "outputs"]
        end
        if (match = relative.match(%r{\Adocx/(.+)\z}))
          return ["outputs/docx/#{match[1]}", "outputs"]
        end
        if (match = relative.match(%r{\Asts/(.+)\z}))
          return ["outputs/sts/#{match[1]}", "outputs"]
        end
        if (match = relative.match(%r{\Ahtml/(.+)\z}))
          return ["outputs/theme/#{match[1]}", "outputs"]
        end
        if (match = relative.match(%r{\Avalidation_policy/(.+)\z}))
          return ["validation/policy/#{match[1]}", "validation"]
        end
        if (match = relative.match(%r{\Avalidation_profile/(.+)\z}))
          return ["validation/profile/#{match[1]}", "validation"]
        end
        if (match = relative.match(%r{\Avalidate/(.+)\z}))
          return ["validation/grammars/#{match[1]}", "validation"]
        end
        if (match = relative.match(%r{\Aschema/(.+)\z}))
          return ["inputs/schema/#{match[1]}", "inputs"]
        end
        return nil if relative.include?("/")

        root_destination(name)
      end

      def root_destination(name)
        return ["ladl/#{name}", "ladl"] if name.end_with?(".lml")
        if name.end_with?(".rng")
          return ["inputs/grammars/#{name}", "inputs"]
        end
        if name.match?(/\A(?:boilerplate[^\/]*|copyright[^\/]*|colophon)\.(?:adoc|xml)\z/)
          return ["boilerplate/#{name}", "boilerplate"]
        end
        if name.match?(/\Aconfig\.ya?ml\z/)
          return ["model/config.yaml", "model"]
        end
        if name.match?(/\Ametanorma\.ya?ml\z/)
          return ["outputs/theme/#{name}", "outputs"]
        end
        if name.match?(/\Ai18n[^\/]*\.ya?ml\z/)
          return name == "i18n.yaml" || name == "i18n.yml" ?
            ["i18n.yaml", "i18n"] : ["i18n/#{name}", "i18n"]
        end
        if style_config?(name)
          return ["presentation/#{name}", "presentation"]
        end
        extension = File.extname(name).downcase
        if DOCX_EXTENSIONS.include?(extension)
          return ["outputs/docx/#{name}", "outputs"]
        end
        if docx_data_file?(name)
          return ["outputs/docx/#{name}", "outputs"]
        end
        if MEDIA_EXTENSIONS.include?(extension)
          return ["outputs/theme/assets/#{name}", "outputs"]
        end
        return ["presentation/#{name}", "presentation"] if name.match?(/\.(?:html|htm|liquid)\z/)

        nil
      end

      def site_yaml?(path)
        %w[site.yaml site.yml].include?(path)
      end

      def style_config?(name)
        return false unless name.match?(/\.ya?ml\z/)

        name.include?("-style") || name.include?("style-") ||
          name.include?("footnotes") ||
          name == "relaton-render-config.yaml"
      end

      def docx_data_file?(name)
        base = File.basename(name, File.extname(name))
        DOCX_DATA_FILES.include?(base)
      end
    end
  end
end
