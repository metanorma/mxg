# frozen_string_literal: true

require "lutaml/model"
require "psych"

module NextGraph
  # The match conditions of a label-style selection rule: an S-4 Part
  # document is selected by its document number and by whether its
  # document identifier carries a part component.
  class FlavorLabelSelectionMatch < Lutaml::Model::Serializable
    attribute :docnumber, :string
    attribute :identifier_part, :boolean

    key_value do
      map "docnumber", to: :docnumber
      map "identifier_part", to: :identifier_part
    end

    def matches?(docnumber: nil, identifier_part: nil)
      return false unless self.docnumber.nil? ||
        self.docnumber.to_s == docnumber.to_s
      return false unless self.identifier_part.nil? ||
        self.identifier_part == (identifier_part == true)

      true
    end
  end

  # One label-style selection rule: the style to select when the match
  # conditions hold.
  class FlavorLabelSelectionRule < Lutaml::Model::Serializable
    attribute :style, :string
    attribute :match, FlavorLabelSelectionMatch

    key_value do
      map "style", to: :style
      map "match", to: :match
    end
  end

  # The label-style selection rule of a flavor package (mxg #21): the
  # data declaration of which label-style profile a document numbers
  # through (`ladl/selection.yaml`). Rules are tried in order; the first
  # match wins, otherwise the default style applies. The rule does not
  # carry the .lml profiles themselves — the manifest's label
  # declarations do.
  class FlavorLabelSelection < Lutaml::Model::Serializable
    SCHEMA_VERSION = "1"

    attribute :schema_version, :string, default: SCHEMA_VERSION
    attribute :default, :string
    attribute :rules, FlavorLabelSelectionRule, collection: true,
                                                default: -> { [] }

    key_value do
      map "schema_version", to: :schema_version
      map "default", to: :default
      map "rules", to: :rules
    end

    attr_accessor :source_path

    def self.load(path)
      expanded = File.expand_path(path.to_s)
      selection = from_yaml(File.read(expanded))
      selection.source_path = expanded
      selection
    rescue SystemCallError => e
      raise FlavorPackageError.new(
        "label selection cannot be read: #{path}: #{e.message}",
        origin: GraphOrigin.new(path: File.expand_path(path.to_s))
      )
    rescue Psych::SyntaxError => e
      raise FlavorPackageError.new(
        "invalid label selection YAML: #{e.problem} (line #{e.line})",
        origin: GraphOrigin.new(path: File.expand_path(path.to_s), line: e.line)
      )
    rescue Lutaml::Model::Error => e
      raise FlavorPackageError.new(
        "invalid label selection: #{e.message}",
        origin: GraphOrigin.new(path: File.expand_path(path.to_s))
      )
    end

    # the label-style name selected for the document facts (the default
    # when no rule matches)
    def style_for(docnumber: nil, identifier_part: nil)
      rule = Array(rules).find do |item|
        item.match && item.match.matches?(
          docnumber: docnumber,
          identifier_part: identifier_part
        )
      end
      selected = rule&.style.to_s.strip
      selected.empty? ? default.to_s.strip : selected
    end

    def validation_diagnostics
      diagnostics = []
      origin = GraphOrigin.new(path: source_path || "selection.yaml")
      error = lambda do |code, message|
        diagnostics << GraphDiagnostic.error(message, code: code, origin: origin)
      end
      unless schema_version.is_a?(String) && schema_version == SCHEMA_VERSION
        error.call("mxg:flavor/unsupported-schema-version",
                   "unsupported schema_version #{schema_version.inspect} " \
                   "(this runner supports #{SCHEMA_VERSION.inspect})")
      end
      if default.to_s.strip.empty?
        error.call("mxg:flavor/missing-field",
                   "label selection is missing \"default\"")
      end
      Array(rules).each_with_index do |rule, index|
        unless rule.is_a?(FlavorLabelSelectionRule) &&
               rule.style.to_s.strip != ""
          error.call("mxg:flavor/missing-field",
                     "selection rule #{index} is missing \"style\"")
        end
        unless rule.is_a?(FlavorLabelSelectionRule) && rule.match
          error.call("mxg:flavor/missing-field",
                     "selection rule #{index} is missing \"match\"")
        end
      end
      diagnostics
    end

    def valid?
      validation_diagnostics.none?(&:error?)
    end
  end
end
