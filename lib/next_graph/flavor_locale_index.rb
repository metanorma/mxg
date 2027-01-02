# frozen_string_literal: true

require "lutaml/model"
require "psych"

module NextGraph
  # One locale table entry of a flavor package locale index: the locale
  # name and the data file path (relative to the package root).
  class FlavorLocaleEntry < Lutaml::Model::Serializable
    attribute :locale, :string
    attribute :path, :string

    key_value do
      map "locale", to: :locale
      map "path", to: :path
    end
  end

  # The locale table index of a flavor package (mxg #21): `i18n.yaml` for
  # the i18n strings and `boilerplate/index.yaml` for the normative
  # boilerplate. Every locale names a data file relative to the package
  # root; a missing locale falls back to the default locale.
  class FlavorLocaleIndex < Lutaml::Model::Serializable
    SCHEMA_VERSION = "1"

    attribute :schema_version, :string, default: SCHEMA_VERSION
    attribute :default_locale, :string
    attribute :locales, FlavorLocaleEntry, collection: true, default: -> { [] }

    key_value do
      map "schema_version", to: :schema_version
      map "default_locale", to: :default_locale
      map "locales", to: :locales
    end

    attr_accessor :source_path, :root

    def self.load(path, root: nil)
      expanded = File.expand_path(path.to_s)
      index = from_yaml(File.read(expanded))
      index.source_path = expanded
      index.root = root ? File.expand_path(root.to_s) : File.dirname(expanded)
      index
    rescue SystemCallError => e
      raise FlavorPackageError.new(
        "flavor locale index cannot be read: #{path}: #{e.message}",
        origin: GraphOrigin.new(path: File.expand_path(path.to_s))
      )
    rescue Psych::SyntaxError => e
      raise FlavorPackageError.new(
        "invalid flavor locale index YAML: #{e.problem} (line #{e.line})",
        origin: GraphOrigin.new(path: File.expand_path(path.to_s), line: e.line)
      )
    rescue Lutaml::Model::Error => e
      raise FlavorPackageError.new(
        "invalid flavor locale index: #{e.message}",
        origin: GraphOrigin.new(path: File.expand_path(path.to_s))
      )
    end

    def entries
      Array(locales)
    end

    # the entry for a locale, falling back to the default locale
    def locale_entry(locale)
      wanted = locale.to_s.strip
      found = entries.find { |entry| entry.locale.to_s == wanted }
      return found if found

      entries.find { |entry| entry.locale.to_s == default_locale.to_s }
    end

    # the resolved data file for a locale (relative to the package root)
    def path_for(locale, root: @root)
      entry = locale_entry(locale)
      return nil if entry.nil? || entry.path.to_s.strip.empty?

      base = root || @root
      return nil if base.nil?

      File.expand_path(entry.path.to_s, base)
    end

    def validation_diagnostics(root: @root)
      diagnostics = []
      origin = GraphOrigin.new(path: source_path || "i18n.yaml")
      error = lambda do |code, message|
        diagnostics << GraphDiagnostic.error(message, code: code, origin: origin)
      end
      unless schema_version.is_a?(String) && schema_version == SCHEMA_VERSION
        error.call("mxg:flavor/unsupported-schema-version",
                   "unsupported schema_version #{schema_version.inspect} " \
                   "(this runner supports #{SCHEMA_VERSION.inspect})")
      end
      if default_locale.to_s.strip.empty?
        error.call("mxg:flavor/missing-field",
                   "locale index is missing \"default_locale\"")
      end
      if entries.empty?
        error.call("mxg:flavor/missing-field",
                   "locale index declares no locales")
      end
      seen = []
      entries.each_with_index do |entry, index|
        unless entry.is_a?(FlavorLocaleEntry) && entry.locale.to_s.strip != ""
          error.call("mxg:flavor/missing-field",
                     "locales[#{index}] is missing \"locale\"")
          next
        end
        if seen.include?(entry.locale)
          error.call("mxg:flavor/duplicate-locale",
                     "locale #{entry.locale.inspect} is declared twice")
        end
        seen << entry.locale
        if entry.path.is_a?(String) && !entry.path.strip.empty?
          next if root.nil?
          next if File.exist?(File.expand_path(entry.path, root))

          error.call("mxg:flavor/missing-path",
                     "locale #{entry.locale.inspect} file does not exist: #{entry.path}")
        else
          error.call("mxg:flavor/missing-field",
                     "locale #{entry.locale.inspect} is missing \"path\"")
        end
      end
      diagnostics
    end

    def valid?(root: @root)
      validation_diagnostics(root: root).none?(&:error?)
    end
  end
end
