# frozen_string_literal: true

require "lutaml/model"
require "psych"

module NextGraph
  # One target of the fleet flavor conversion roster (mxg #34/#51): a
  # flavor gem or taste data package, its conversion status and package
  # location.
  class FlavorRosterEntry < Lutaml::Model::Serializable
    KINDS = %w[flavor taste].freeze
    STATUSES = %w[reference in_progress planned].freeze

    attribute :ref, :string
    attribute :id, :string
    attribute :kind, :string
    attribute :gem, :string
    attribute :base_flavor, :string
    attribute :status, :string
    attribute :package, :string
    attribute :manifest, :string
    attribute :capabilities, :string, collection: true, default: -> { [] }
    attribute :notes, :string

    key_value do
      map "ref", to: :ref
      map "id", to: :id
      map "kind", to: :kind
      map "gem", to: :gem
      map "base_flavor", to: :base_flavor
      map "status", to: :status
      map "package", to: :package
      map "manifest", to: :manifest
      map "capabilities", to: :capabilities
      map "notes", to: :notes
    end

    def flavor?
      kind == "flavor"
    end

    def taste?
      kind == "taste"
    end
  end

  # The fleet flavor conversion roster: every flavor and taste target in
  # the agreed conversion order, with its current package status. The
  # roster is data (`flavor-roster.yml`), not code; validation checks the
  # conversion order covers every target exactly once, every taste names a
  # declared base flavor, and every started target (reference /
  # in_progress) declares its package manifest.
  class FlavorRoster < Lutaml::Model::Serializable
    SCHEMA_VERSION = "1"
    ROSTER_FILE = "flavor-roster.yml"
    # base flavors shipped in the metanorma core gem, not as flavor gems
    CORE_FLAVORS = %w[generic standoc].freeze

    attribute :schema_version, :string, default: SCHEMA_VERSION
    attribute :updated, :string
    attribute :conversion_order, :string, collection: true, default: -> { [] }
    attribute :entries, FlavorRosterEntry, collection: true, default: -> { [] }

    key_value do
      map "schema_version", to: :schema_version
      map "updated", to: :updated
      map "conversion_order", to: :conversion_order
      map "entries", to: :entries
    end

    attr_accessor :source_path

    def self.load(path = File.join(NextGraph::ROOT, ROSTER_FILE))
      expanded = File.expand_path(path.to_s)
      roster = from_yaml(File.read(expanded))
      roster.source_path = expanded
      roster
    rescue SystemCallError => e
      raise FlavorPackageError.new(
        "flavor roster cannot be read: #{path}: #{e.message}",
        origin: GraphOrigin.new(path: File.expand_path(path.to_s))
      )
    rescue Psych::SyntaxError => e
      raise FlavorPackageError.new(
        "invalid flavor roster YAML: #{e.problem} (line #{e.line})",
        origin: GraphOrigin.new(path: File.expand_path(path.to_s), line: e.line)
      )
    rescue Lutaml::Model::Error => e
      raise FlavorPackageError.new(
        "invalid flavor roster: #{e.message}",
        origin: GraphOrigin.new(path: File.expand_path(path.to_s))
      )
    end

    def entry(ref)
      Array(entries).find { |item| item.ref.to_s == ref.to_s }
    end

    def flavors
      Array(entries).select(&:flavor?)
    end

    def tastes
      Array(entries).select(&:taste?)
    end

    # the entries in the agreed conversion order
    def ordered
      Array(conversion_order).map { |ref| entry(ref) }
    end

    def status(ref)
      entry(ref)&.status
    end

    def validation_diagnostics
      diagnostics = []
      origin = GraphOrigin.new(path: source_path || ROSTER_FILE)
      error = lambda do |code, message|
        diagnostics << GraphDiagnostic.error(message, code: code, origin: origin)
      end

      unless schema_version.is_a?(String) && schema_version == SCHEMA_VERSION
        error.call("mxg:flavor/unsupported-schema-version",
                   "unsupported schema_version #{schema_version.inspect} " \
                   "(this runner supports #{SCHEMA_VERSION.inspect})")
      end
      if updated.to_s.strip.empty?
        error.call("mxg:flavor/missing-field", "roster is missing \"updated\"")
      end
      if Array(entries).empty?
        error.call("mxg:flavor/missing-field", "roster declares no entries")
      end

      seen_refs = []
      Array(entries).each_with_index do |entry, index|
        unless entry.is_a?(FlavorRosterEntry) && !entry.ref.to_s.strip.empty?
          error.call("mxg:flavor/missing-field",
                     "roster entry #{index} is missing \"ref\"")
          next
        end
        if seen_refs.include?(entry.ref)
          error.call("mxg:flavor/duplicate-entry",
                     "roster entry #{entry.ref.inspect} is declared twice")
        end
        seen_refs << entry.ref
        check_entry(error, entry)
      end

      order = Array(conversion_order)
      if order.empty?
        error.call("mxg:flavor/missing-field",
                   "roster is missing \"conversion_order\"")
      end
      if order.uniq.size != order.size
        error.call("mxg:flavor/duplicate-entry",
                   "conversion_order repeats a target")
      end
      (seen_refs - order).each do |ref|
        error.call("mxg:flavor/missing-entry",
                   "target #{ref.inspect} is missing from conversion_order")
      end
      (order - seen_refs).each do |ref|
        error.call("mxg:flavor/unknown-entry",
                   "conversion_order names unknown target #{ref.inspect}")
      end

      flavor_ids = flavors.map(&:id) + CORE_FLAVORS
      tastes.each do |entry|
        next if entry.base_flavor.to_s.strip.empty?
        next if flavor_ids.include?(entry.base_flavor)

        error.call("mxg:flavor/unknown-base-flavor",
                   "taste #{entry.id.inspect} names unknown base flavor " \
                   "#{entry.base_flavor.inspect}")
      end
      diagnostics
    end

    def valid?
      validation_diagnostics.none?(&:error?)
    end

    private

    def check_entry(error, entry)
      unless FlavorRosterEntry::KINDS.include?(entry.kind)
        error.call("mxg:flavor/invalid-kind",
                   "#{entry.ref}: kind must be one of " \
                   "#{FlavorRosterEntry::KINDS.join(', ')} (got #{entry.kind.inspect})")
      end
      unless FlavorRosterEntry::STATUSES.include?(entry.status)
        error.call("mxg:flavor/invalid-status",
                   "#{entry.ref}: status must be one of " \
                   "#{FlavorRosterEntry::STATUSES.join(', ')} " \
                   "(got #{entry.status.inspect})")
      end
      if entry.gem.to_s.strip.empty?
        error.call("mxg:flavor/missing-field", "#{entry.ref}: missing \"gem\"")
      end
      if entry.package.to_s.strip.empty?
        error.call("mxg:flavor/missing-field", "#{entry.ref}: missing \"package\"")
      end
      if entry.taste? && entry.base_flavor.to_s.strip.empty?
        error.call("mxg:flavor/missing-field",
                   "#{entry.ref}: taste is missing \"base_flavor\"")
      end
      return if entry.status == "planned"

      if entry.manifest.to_s.strip.empty?
        error.call("mxg:flavor/missing-field",
                   "#{entry.ref}: started package is missing \"manifest\"")
      end
    end
  end
end
