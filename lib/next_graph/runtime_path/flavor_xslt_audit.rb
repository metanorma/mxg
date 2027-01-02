# frozen_string_literal: true

require "digest"
require "lutaml/model"

module NextGraph
  module RuntimePath
    # The audit record of one Metanorma flavor XSLT stylesheet: where it
    # ships, its declared XSLT version, the Java/Xalan/EXSLT/Saxon extension
    # functions it calls, whether the native Leptris XSLT compiler accepted
    # it, and the runtime-independence blockers the audit found.
    class FlavorStylesheetAudit < Lutaml::Model::Serializable
      attribute :name, :string
      attribute :gem, :string
      attribute :path, :string
      attribute :sha256, :string
      attribute :bytes, :integer
      attribute :version, :string
      attribute :java_calls, :integer
      attribute :xalan_calls, :integer
      attribute :exsl_calls, :integer
      attribute :saxon_calls, :integer
      attribute :java_functions, :string, collection: true, default: -> { [] }
      attribute :xalan_functions, :string, collection: true, default: -> { [] }
      attribute :exsl_functions, :string, collection: true, default: -> { [] }
      attribute :saxon_functions, :string, collection: true, default: -> { [] }
      attribute :xsl_functions, :integer
      attribute :leptris_compiled, :boolean
      attribute :leptris_error, :string
      attribute :blockers, :string, collection: true, default: -> { [] }

      key_value do
        map "name", to: :name
        map "gem", to: :gem
        map "path", to: :path
        map "sha256", to: :sha256
        map "bytes", to: :bytes
        map "version", to: :version
        map "java_calls", to: :java_calls
        map "xalan_calls", to: :xalan_calls
        map "exsl_calls", to: :exsl_calls
        map "saxon_calls", to: :saxon_calls
        map "java_functions", to: :java_functions
        map "xalan_functions", to: :xalan_functions
        map "exsl_functions", to: :exsl_functions
        map "saxon_functions", to: :saxon_functions
        map "xsl_functions", to: :xsl_functions
        map "leptris_compiled", to: :leptris_compiled
        map "leptris_error", to: :leptris_error
        map "blockers", to: :blockers
      end

      def compiled?
        leptris_compiled == true
      end

      def java?
        java_calls.to_i.positive?
      end

      def xalan?
        xalan_calls.to_i.positive?
      end

      def exsl?
        exsl_calls.to_i.positive?
      end

      def saxon?
        saxon_calls.to_i.positive?
      end

      def runnable_on_native_engine?
        compiled? && blockers.empty?
      end

      def report
        {
          "name" => name,
          "gem" => gem,
          "path" => path,
          "sha256" => sha256,
          "bytes" => bytes,
          "version" => version,
          "java_calls" => java_calls,
          "xalan_calls" => xalan_calls,
          "exsl_calls" => exsl_calls,
          "saxon_calls" => saxon_calls,
          "java_functions" => Array(java_functions),
          "xalan_functions" => Array(xalan_functions),
          "exsl_functions" => Array(exsl_functions),
          "saxon_functions" => Array(saxon_functions),
          "xsl_functions" => xsl_functions,
          "leptris_compiled" => compiled?,
          "leptris_error" => leptris_error,
          "runnable_on_native_engine" => runnable_on_native_engine?,
          "blockers" => Array(blockers),
        }.compact
      end
    end

    # Audits the real Metanorma flavor XSLT stylesheets installed by the
    # pinned flavor gems (#47 runtime independence): for each unique
    # stylesheet it records the declared XSLT version, the extension
    # functions the legacy 1.0 stylesheets depend on (Xalan Java extensions)
    # and whether the native Leptris XSLT compiler accepts it. The report
    # is the migration inventory: what compiles today and what still blocks
    # running Metanorma stylesheets without a Java/Xalan/Saxon runtime.
    class FlavorXsltAudit
      SCHEMA_VERSION = "1"

      EXCLUDED_GEMS = %w[
        metanorma-cli metanorma-docker metanorma-snap metanorma-mxg
        metanorma-utils metanorma-mko metanorma-ceradoc-frontend
        metanorma-document metanorma-ladl metanorma-numbering-profile
        metanorma-model-front
      ].freeze

      EXCLUDED_PATH_SEGMENTS = %w[
        spec test tests fixtures vendor target node_modules attics
      ].freeze

      EXTENSIONS = {
        "java" => /\bjava:[A-Za-z_$][A-Za-z0-9_$.]*/,
        "xalan" => /\bxalan:[A-Za-z_][A-Za-z0-9_.-]*/,
        "exsl" => /\bexsl:[A-Za-z_][A-Za-z0-9_.-]*/,
        "saxon" => /\bsaxon:[A-Za-z_][A-Za-z0-9_.-]*/,
      }.freeze

      XSL_FUNCTION = /<xsl:function\b/

      attr_reader :entries

      def self.installed
        new
      end

      def self.from_roots(roots)
        new(roots: Array(roots))
      end

      # @param entries [Array<FlavorStylesheetAudit>, nil] prebuilt entries
      # @param gems [Array<String>, nil] installed gem names to audit
      #   (default: every installed flavor gem)
      # @param roots [Array<String>, nil] directory trees to scan instead of
      #   installed gems
      def initialize(entries: nil, gems: nil, roots: nil)
        @entries = if entries
                     Array(entries)
                   elsif roots
                     discover_from_roots(roots)
                   else
                     discover_from_gems(gems)
                   end
        @entries = @entries.sort_by { |entry| [entry.gem.to_s, entry.name.to_s] }
      end

      def summary
        {
          "stylesheets" => entries.size,
          "gems" => entries.map(&:gem).compact.uniq.size,
          "compiled" => entries.count(&:compiled?),
          "compile_failed" => entries.count { |entry| !entry.compiled? },
          "declared_versions" => version_counts,
          "with_java" => entries.count(&:java?),
          "with_xalan" => entries.count(&:xalan?),
          "with_exsl" => entries.count(&:exsl?),
          "with_saxon" => entries.count(&:saxon?),
          "with_xsl_function" => entries.count { |entry| entry.xsl_functions.to_i.positive? },
          "runnable_on_native_engine" => entries.count(&:runnable_on_native_engine?),
          "with_blockers" => entries.count { |entry| !Array(entry.blockers).empty? },
        }
      end

      def digest
        GraphCanonical.digest(
          entries.map do |entry|
            [entry.gem, entry.name, entry.sha256, entry.version,
             entry.leptris_compiled, entry.blockers]
          end,
        )
      end

      def report
        {
          "schema_version" => SCHEMA_VERSION,
          "summary" => summary,
          "digest" => digest,
          "stylesheets" => entries.map(&:report),
        }
      end

      def entry(name)
        entries.find { |entry| entry.name == name.to_s }
      end

      private

      def version_counts
        entries.group_by { |entry| entry.version.to_s.empty? ? "unknown" : entry.version.to_s }
               .transform_values(&:size)
               .sort.to_h
      end

      def discover_from_gems(gem_names)
        specs = if gem_names
                  Array(gem_names).filter_map { |name| Gem.loaded_specs[name.to_s] }
                else
                  Gem.loaded_specs.values.select { |spec| flavor_gem?(spec.name) }
                end
        rows = specs.flat_map do |spec|
          base = spec.full_gem_path.to_s
          Dir.glob(File.join(base, "**", "*.{xsl,xslt}")).sort.filter_map do |path|
            next if excluded_path?(path, base)

            [spec.name, path, path.delete_prefix("#{base}/")]
          end
        end
        audit_rows(rows)
      end

      def discover_from_roots(roots)
        rows = Array(roots).flat_map do |root|
          base = File.expand_path(root.to_s)
          Dir.glob(File.join(base, "**", "*.{xsl,xslt}")).sort.filter_map do |path|
            next if excluded_path?(path, base)

            [nil, path, path.delete_prefix("#{base}/")]
          end
        end
        audit_rows(rows)
      end

      def flavor_gem?(name)
        return false if name.start_with?("metanorma-plugin-")
        return true if name == "metanorma"

        name.start_with?("metanorma-") && !EXCLUDED_GEMS.include?(name)
      end

      def excluded_path?(path, base)
        relative = path.delete_prefix("#{base}/")
        relative.split("/").any? { |segment| EXCLUDED_PATH_SEGMENTS.include?(segment) }
      end

      # Deduplicate stylesheets by content (many flavor profile/doctype
      # files are byte-identical copies), audit the first deterministic row.
      def audit_rows(rows)
        unique = {}
        rows.sort_by { |gem, path, relative| [gem.to_s, relative.to_s] }.each do |gem, path, relative|
          sha = Digest::SHA256.file(path).hexdigest
          next if unique.key?(sha)

          unique[sha] = audit_file(gem: gem, path: path, name: relative,
                                   sha256: sha)
        end
        unique.values
      end

      def audit_file(gem:, path:, name:, sha256:)
        require "leptris"

        text = File.read(path)
        counts = extension_counts(text)
        compiled, error = compile_stylesheet(path)
        xsl_functions = text.scan(XSL_FUNCTION).size
        blockers = blockers_for(compiled: compiled, error: error,
                                counts: counts, xsl_functions: xsl_functions)
        FlavorStylesheetAudit.new(
          name: name,
          gem: gem,
          path: path,
          sha256: sha256,
          bytes: File.size(path),
          version: Xslt.declared_version(text),
          java_calls: counts["java"][:calls],
          xalan_calls: counts["xalan"][:calls],
          exsl_calls: counts["exsl"][:calls],
          saxon_calls: counts["saxon"][:calls],
          java_functions: counts["java"][:functions],
          xalan_functions: counts["xalan"][:functions],
          exsl_functions: counts["exsl"][:functions],
          saxon_functions: counts["saxon"][:functions],
          xsl_functions: xsl_functions,
          leptris_compiled: compiled,
          leptris_error: error,
          blockers: blockers,
        )
      end

      def extension_counts(text)
        EXTENSIONS.each_with_object({}) do |(name, pattern), result|
          matches = text.scan(pattern).map(&:to_s)
          result[name] = {
            calls: matches.size,
            functions: matches.uniq.sort,
          }
        end
      end

      def compile_stylesheet(path)
        ::Leptris::XML::XSLT.parse_file(path)
        [true, nil]
      rescue StandardError => e
        message = e.message.to_s.lines.first.to_s.strip
        [false, "#{e.class}: #{message}"]
      end

      def blockers_for(compiled:, error:, counts:, xsl_functions:)
        blockers = []
        blockers << "leptris-compile: #{error}" unless compiled
        blockers << "java-extension-functions: #{counts['java'][:calls]}" if counts["java"][:calls].positive?
        if counts["xalan"][:calls].positive?
          blockers << "xalan-extensions: #{counts['xalan'][:functions].join(', ')}"
        end
        if counts["exsl"][:calls].positive?
          blockers << "exsl-extensions: #{counts['exsl'][:functions].join(', ')}"
        end
        if counts["saxon"][:calls].positive?
          blockers << "saxon-extensions: #{counts['saxon'][:functions].join(', ')}"
        end
        if xsl_functions.positive?
          blockers << "xsl:function (#{xsl_functions}) — leptris/leptris#2703"
        end
        blockers
      end
    end
  end
end
