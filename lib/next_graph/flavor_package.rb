# frozen_string_literal: true

require "lutaml/model"
require "psych"

module NextGraph
  # One label-style profile declared by a flavor package: the style name and
  # the .lml profile path (relative to the package root), optionally
  # extending another label profile of the same package (a composition
  # overlay, e.g. S-4 over the IHO label style).
  class FlavorLabelProfile < Lutaml::Model::Serializable
    attribute :name, :string
    attribute :path, :string
    attribute :extends, :string

    key_value do
      map "name", to: :name
      map "path", to: :path
      map "extends", to: :extends
    end
  end

  # The declaration paths of a flavor package (mxg #32): where each payload
  # of the v1 layout lives, relative to the package root —
  #
  #   inputs/         per-format syntax bindings
  #   model/          composition + component declarations
  #   validation/     model rules
  #   ladl/           label-style profiles (.lml)
  #   presentation/   presentation profile
  #   i18n.yaml       i18n strings
  #   boilerplate/    normative boilerplate
  #   outputs/        site, theme, docx, sts, pdf, epub profiles + assets
  #
  # The site/theme/docx/sts/pdf/epub fields name the output declaration of
  # each kind (a profile file or directory), labels the label-style
  # profiles and assets the publisher assets directory. Every declared path
  # is validated to exist relative to the package root.
  class FlavorDeclarations < Lutaml::Model::Serializable
    attribute :inputs, :string
    attribute :model, :string
    attribute :validation, :string
    attribute :ladl, :string
    attribute :presentation, :string
    attribute :i18n, :string
    attribute :boilerplate, :string
    attribute :label_selection, :string
    attribute :site, :string
    attribute :theme, :string
    attribute :docx, :string
    attribute :sts, :string
    attribute :pdf, :string
    attribute :epub, :string
    attribute :assets, :string
    attribute :labels, FlavorLabelProfile, collection: true, default: -> { [] }

    key_value do
      map "inputs", to: :inputs
      map "model", to: :model
      map "validation", to: :validation
      map "ladl", to: :ladl
      map "presentation", to: :presentation
      map "i18n", to: :i18n
      map "boilerplate", to: :boilerplate
      map "label_selection", to: :label_selection
      map "site", to: :site
      map "theme", to: :theme
      map "docx", to: :docx
      map "sts", to: :sts
      map "pdf", to: :pdf
      map "epub", to: :epub
      map "assets", to: :assets
      map "labels", to: :labels
    end

    # every scalar declaration path (including nil/blank entries so the
    # validator can report them); the field names are the precedence keys
    def path_pairs
      [
        ["inputs", inputs],
        ["model", model],
        ["validation", validation],
        ["ladl", ladl],
        ["presentation", presentation],
        ["i18n", i18n],
        ["boilerplate", boilerplate],
        ["label_selection", label_selection],
        ["site", site],
        ["theme", theme],
        ["docx", docx],
        ["sts", sts],
        ["pdf", pdf],
        ["epub", epub],
        ["assets", assets],
      ]
    end

    # the declared non-empty scalar paths
    def declared_paths
      path_pairs.select do |_, value|
        value.is_a?(String) && !value.strip.empty?
      end
    end

    # the declared label profiles as [name, path] pairs
    def label_entries
      Array(labels).select { |label| label.is_a?(FlavorLabelProfile) }
                   .reject do |label|
                     label.name.to_s.strip.empty? || label.path.to_s.strip.empty?
                   end
                   .map { |label| [label.name.to_s, label.path.to_s] }
    end
  end

  # Where a flavor package came from: its upstream source (gem or
  # repository), the version and the package path inside that source.
  class FlavorProvenance < Lutaml::Model::Serializable
    attribute :source, :string
    attribute :gem, :string
    attribute :version, :string
    attribute :repository, :string
    attribute :revision, :string
    attribute :path, :string

    key_value do
      map "source", to: :source
      map "gem", to: :gem
      map "version", to: :version
      map "repository", to: :repository
      map "revision", to: :revision
      map "path", to: :path
    end

    def entries
      [["source", source], ["gem", gem], ["version", version],
       ["repository", repository], ["revision", revision], ["path", path]]
    end
  end

  # The publisher branding of a flavor package (mxg #58): the publisher
  # name, abbreviation and logo asset path (relative to the package root)
  # that generated output follows instead of an external publisher store.
  class FlavorBranding < Lutaml::Model::Serializable
    attribute :name, :string
    attribute :abbreviation, :string
    attribute :logo, :string

    key_value do
      map "name", to: :name
      map "abbreviation", to: :abbreviation
      map "logo", to: :logo
    end

    def entries
      [["name", name], ["abbreviation", abbreviation], ["logo", logo]]
    end
  end

  # The v1 flavor/taste package manifest (`flavor.yaml`, mxg #32): the
  # package entry point declaring its identity (id, version, name, authors,
  # license), lifecycle, capabilities, declaration paths (FlavorDeclarations),
  # publisher branding (FlavorBranding, #58) and provenance. A package
  # directory is loaded through this model with lutaml-model's key_value
  # mappings; validation reports positioned GraphDiagnostic errors
  # (mxg:flavor/*) and `validate!` raises FlavorPackageError. The package
  # root and manifest path are runtime context set by load, never
  # serialized.
  class FlavorPackage < Lutaml::Model::Serializable
    SCHEMA_VERSION = "1"
    MANIFEST_FILE = "flavor.yaml"
    ID = /\A[a-z0-9][a-z0-9._-]*\z/
    LIFECYCLES = %w[draft experimental active deprecated archived].freeze

    attribute :schema_version, :string, default: SCHEMA_VERSION
    attribute :id, :string
    attribute :version, :string
    attribute :name, :string
    attribute :authors, :string, collection: true, default: -> { [] }
    attribute :license, :string
    attribute :lifecycle, :string
    attribute :capabilities, :string, collection: true, default: -> { [] }
    attribute :branding, FlavorBranding
    attribute :declarations, FlavorDeclarations
    attribute :provenance, FlavorProvenance

    key_value do
      map "schema_version", to: :schema_version
      map "id", to: :id
      map "version", to: :version
      map "name", to: :name
      map "authors", to: :authors
      map "license", to: :license
      map "lifecycle", to: :lifecycle
      map "capabilities", to: :capabilities
      map "branding", to: :branding
      map "declarations", to: :declarations
      map "provenance", to: :provenance
    end

    # runtime context (not mapped): the package directory and the
    # flavor.yaml path it was loaded from
    attr_accessor :root, :manifest_path

    # Load a package from its manifest file or package directory, validate
    # it (including that every declared path exists relative to the package
    # root) and attach the package root.
    def self.load(path, validate: true)
      manifest_path = manifest_file_path(path)
      text = File.read(manifest_path)
      begin
        Psych.parse(text)
      rescue Psych::SyntaxError => e
        raise FlavorPackageError.new(
          "invalid flavor manifest YAML: #{e.problem} (line #{e.line}, column #{e.column})",
          origin: GraphOrigin.new(path: manifest_path, line: e.line)
        )
      end
      package = from_yaml(text)
      package.manifest_path = manifest_path
      package.root = File.dirname(manifest_path)
      package.validate!(root: package.root) if validate
      package
    rescue SystemCallError => e
      raise FlavorPackageError.new(
        "flavor manifest cannot be read: #{path}: #{e.message}",
        origin: GraphOrigin.new(path: File.expand_path(path.to_s))
      )
    rescue Psych::SyntaxError => e
      raise FlavorPackageError.new(
        "invalid flavor manifest YAML: #{e.problem} (line #{e.line}, column #{e.column})",
        origin: GraphOrigin.new(path: manifest_path || path.to_s, line: e.line)
      )
    rescue Lutaml::Model::Error => e
      raise FlavorPackageError.new(
        "invalid flavor manifest: #{e.message}",
        origin: GraphOrigin.new(path: manifest_path || path.to_s)
      )
    end

    # the flavor.yaml path for a package directory or manifest path
    def self.manifest_file_path(path)
      expanded = File.expand_path(path.to_s)
      File.directory?(expanded) ? File.join(expanded, MANIFEST_FILE) : expanded
    end

    # the manifest origin for diagnostics
    def manifest_origin(root = @root)
      path = manifest_path
      path = File.join(File.expand_path(root), MANIFEST_FILE) if path.nil? && root
      GraphOrigin.new(path: path || MANIFEST_FILE)
    end

    # resolve a declaration path relative to the package root
    def resolve_path(relative)
      return nil if root.nil? || relative.to_s.strip.empty?

      File.expand_path(relative.to_s, root)
    end

    # the package's declaration paths as a GraphRecord layer for
    # FlavorPrecedence (labels nested by style name)
    def declaration_values
      entries = declarations ? declarations.declared_paths.dup : []
      labels = declarations ? declarations.label_entries : []
      entries << ["labels", GraphRecord.new(labels)] unless labels.empty?
      branding_entries = branding ? branding.entries : []
      unless branding_entries.empty?
        entries << ["branding", GraphRecord.new(branding_entries)]
      end
      GraphRecord.new(entries)
    end

    # validation diagnostics (GraphDiagnostic errors, mxg:flavor/*); when a
    # package root is known every declared path is checked to exist
    def validation_diagnostics(root: @root)
      diagnostics = []
      origin = manifest_origin(root)
      error = lambda do |code, message|
        diagnostics << GraphDiagnostic.error(message, code: code, origin: origin)
      end

      unless schema_version.is_a?(String) && schema_version == SCHEMA_VERSION
        error.call("mxg:flavor/unsupported-schema-version",
                   "unsupported schema_version #{schema_version.inspect} " \
                   "(this runner supports #{SCHEMA_VERSION.inspect})")
      end

      check_required_string(error, "id", id, format: ID)
      check_required_string(error, "version", version)
      check_required_string(error, "name", name)
      check_required_string(error, "license", license)
      check_lifecycle(error)
      check_authors(error)
      check_capabilities(error)
      check_branding(error, root)
      check_declarations(error, root)
      check_provenance(error)
      diagnostics
    end

    def valid?(root: @root)
      validation_diagnostics(root: root).none?(&:error?)
    end

    def validate!(root: @root)
      diagnostics = validation_diagnostics(root: root)
      errors = diagnostics.select(&:error?)
      return self if errors.empty?

      failure = FlavorPackageError.new(
        errors.map(&:message).join("; "),
        origin: errors.first.origin
      )
      failure.diagnostics = diagnostics
      raise failure
    end

    private

    def check_required_string(error, field, value, format: nil)
      if value.nil?
        error.call("mxg:flavor/missing-field",
                   "missing required manifest field #{field.inspect}")
        return
      end
      unless value.is_a?(String)
        error.call("mxg:flavor/invalid-type",
                   "manifest field #{field.inspect} must be a string (got #{value.class})")
        return
      end
      if value.strip.empty?
        error.call("mxg:flavor/missing-field",
                   "manifest field #{field.inspect} must not be empty")
        return
      end
      return unless format && value !~ format

      error.call("mxg:flavor/invalid-id",
                 "manifest field #{field.inspect} #{value.inspect} is not a valid package identifier")
    end

    def check_lifecycle(error)
      return if lifecycle.is_a?(String) && LIFECYCLES.include?(lifecycle)

      error.call("mxg:flavor/invalid-lifecycle",
                 "lifecycle must be one of #{LIFECYCLES.join(', ')} " \
                 "(got #{lifecycle.inspect})")
    end

    def check_authors(error)
      values = authors
      unless values.is_a?(Array) && !values.empty?
        error.call("mxg:flavor/missing-field",
                   values.nil? || (values.is_a?(Array) && values.empty?) ?
                     "missing required manifest field \"authors\"" :
                     "manifest field \"authors\" must be a non-empty list")
        return
      end
      values.each_with_index do |author, index|
        next if author.is_a?(String) && !author.strip.empty?

        error.call("mxg:flavor/invalid-type",
                   "authors[#{index}] must be a non-empty string")
      end
    end

    def check_capabilities(error)
      values = capabilities
      unless values.is_a?(Array) && !values.empty?
        error.call("mxg:flavor/missing-field",
                   values.nil? || (values.is_a?(Array) && values.empty?) ?
                     "missing required manifest field \"capabilities\"" :
                     "manifest field \"capabilities\" must be a non-empty list")
        return
      end
      seen = []
      values.each_with_index do |capability, index|
        unless capability.is_a?(String) && !capability.strip.empty?
          error.call("mxg:flavor/invalid-type",
                     "capabilities[#{index}] must be a non-empty string")
          next
        end
        unless capability =~ ID
          error.call("mxg:flavor/invalid-capability",
                     "capability #{capability.inspect} is not a valid capability name")
        end
        if seen.include?(capability)
          error.call("mxg:flavor/duplicate-capability",
                     "capability #{capability.inspect} is declared twice")
        end
        seen << capability
      end
    end

    def check_declarations(error, root)
      unless declarations.is_a?(FlavorDeclarations)
        error.call("mxg:flavor/missing-field",
                   "missing required manifest field \"declarations\"")
        return
      end

      labels = declarations.labels
      entries = declarations.path_pairs
      if entries.all? { |_, value| value.nil? } && Array(labels).empty?
        error.call("mxg:flavor/missing-field",
                   "manifest declares no declaration paths")
        return
      end

      entries.each do |field, value|
        next if value.nil?

        check_path(error, field, value, root)
      end
      check_labels(error, labels, root)
    end

    def check_labels(error, labels, root)
      return if labels.nil?

      unless labels.is_a?(Array)
        error.call("mxg:flavor/invalid-type",
                   "declarations.labels must be a list of label profiles")
        return
      end

      names = []
      labels.each_with_index do |label, index|
        unless label.is_a?(FlavorLabelProfile)
          error.call("mxg:flavor/invalid-type",
                     "declarations.labels[#{index}] must be a label profile")
          next
        end
        if label.name.is_a?(String) && !label.name.strip.empty?
          if names.include?(label.name)
            error.call("mxg:flavor/duplicate-label",
                       "label profile #{label.name.inspect} is declared twice")
          end
          names << label.name
        else
          error.call("mxg:flavor/missing-field",
                     "declarations.labels[#{index}] is missing \"name\"")
        end
        check_path(error, "labels.#{label.name}", label.path, root)
      end

      labels.each do |label|
        next unless label.is_a?(FlavorLabelProfile)
        next if label.extends.nil?

        extends = label.extends
        unless extends.is_a?(String) && !extends.strip.empty?
          error.call("mxg:flavor/invalid-type",
                     "label profile #{label.name.inspect}: extends must be a label name")
          next
        end
        if extends == label.name
          error.call("mxg:flavor/invalid-label-extends",
                     "label profile #{label.name.inspect} cannot extend itself")
        elsif !names.include?(extends)
          error.call("mxg:flavor/invalid-label-extends",
                     "label profile #{label.name.inspect} extends unknown label #{extends.inspect}")
        end
      end
    end

    def check_path(error, field, value, root)
      unless value.is_a?(String)
        error.call("mxg:flavor/invalid-type",
                   "declaration path #{field.inspect} must be a string")
        return
      end
      if value.strip.empty?
        error.call("mxg:flavor/invalid-path",
                   "declaration path #{field.inspect} must not be empty")
        return
      end
      if absolute_path?(value)
        error.call("mxg:flavor/invalid-path",
                   "declaration path #{field.inspect} must be relative to the package root " \
                   "(#{value.inspect})")
        return
      end
      return unless root

      expanded = File.expand_path(value, root)
      return if File.exist?(expanded)

      error.call("mxg:flavor/missing-path",
                 "declaration path #{field.inspect} does not exist: #{value} " \
                 "(resolved to #{expanded})")
    end

    def absolute_path?(path)
      path.start_with?("/") || path.start_with?("~") ||
        path =~ /\A[A-Za-z]:[\\\/]/
    end

    def check_branding(error, root)
      return if branding.nil?

      unless branding.is_a?(FlavorBranding)
        error.call("mxg:flavor/invalid-type", "branding must be a mapping")
        return
      end
      branding.entries.each do |field, value|
        next if field == "logo"

        if !value.is_a?(String) || value.strip.empty?
          error.call("mxg:flavor/missing-field",
                     "branding.#{field} must be a non-empty string")
        end
      end
      check_path(error, "branding.logo", branding.logo, root)
    end

    def check_provenance(error)
      return if provenance.nil?

      unless provenance.is_a?(FlavorProvenance)
        error.call("mxg:flavor/invalid-type", "provenance must be a mapping")
        return
      end
      provenance.entries.each do |field, value|
        next if value.nil?
        next if value.is_a?(String) && !value.strip.empty?

        error.call("mxg:flavor/invalid-type",
                   "provenance.#{field} must be a non-empty string")
      end
    end
  end

  # The manifest name alias (issue #32 names the model FlavorPackage /
  # FlavorManifest interchangeably).
  FlavorManifest = FlavorPackage
end
