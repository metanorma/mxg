# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # A declarative execution profile: the diagnostic policy map (by default
  # level and by category/rule id), warnings_as_errors, max_errors and the
  # console/structured sink configuration. Profiles are data — no code per
  # profile — and resolve with the precedence
  # CLI overrides > project config > built-in.
  class ExecutionProfile < Lutaml::Model::Serializable
    LEVELS = %w[fatal error warning info].freeze
    ACTIONS = %w[abort fallback warn report info ignore].freeze
    CONSOLE_MODES = %w[full summary quiet].freeze
    STRUCTURED_MODES = %w[precono json both none].freeze

    BUILTINS = {
      "release" => {
        "on_level" => { "fatal" => "abort", "error" => "abort",
                        "warning" => "warn", "info" => "report" },
        "on_category" => {},
        "warnings_as_errors" => false,
        "max_errors" => 20,
        "console" => "summary",
        "structured" => "both",
      },
      "strict" => {
        "on_level" => { "fatal" => "abort", "error" => "abort",
                        "warning" => "abort", "info" => "report" },
        "on_category" => {},
        "warnings_as_errors" => true,
        "max_errors" => 20,
        "console" => "summary",
        "structured" => "both",
      },
      "preview" => {
        "on_level" => { "fatal" => "abort", "error" => "fallback",
                        "warning" => "warn", "info" => "report" },
        "on_category" => {},
        "warnings_as_errors" => false,
        "max_errors" => 20,
        "console" => "summary",
        "structured" => "both",
      },
      "draft" => {
        "on_level" => { "fatal" => "abort", "error" => "fallback",
                        "warning" => "warn", "info" => "report" },
        "on_category" => {},
        "warnings_as_errors" => false,
        "max_errors" => 20,
        "console" => "summary",
        "structured" => "both",
      },
      "editor" => {
        "on_level" => { "fatal" => "abort", "error" => "report",
                        "warning" => "report", "info" => "report" },
        "on_category" => {},
        "warnings_as_errors" => false,
        "max_errors" => 200,
        "console" => "quiet",
        "structured" => "both",
      },
      "lsp" => {
        "on_level" => { "fatal" => "abort", "error" => "report",
                        "warning" => "report", "info" => "report" },
        "on_category" => {},
        "warnings_as_errors" => false,
        "max_errors" => 200,
        "console" => "quiet",
        "structured" => "both",
      },
      "quiet" => {
        "on_level" => { "fatal" => "abort", "error" => "abort",
                        "warning" => "warn", "info" => "report" },
        "on_category" => {},
        "warnings_as_errors" => false,
        "max_errors" => 20,
        "console" => "quiet",
        "structured" => "both",
      },
    }.freeze

    attribute :name, :string
    attribute :on_level, :hash
    attribute :on_category, :hash
    attribute :warnings_as_errors, :boolean
    attribute :max_errors, :integer
    attribute :console, :string
    attribute :structured, :string
    attribute :suppression, :string

    key_value do
      map "name", to: :name
      map "on_level", to: :on_level
      map "on_category", to: :on_category
      map "warnings_as_errors", to: :warnings_as_errors
      map "max_errors", to: :max_errors
      map "console", to: :console
      map "structured", to: :structured
      map "suppression", to: :suppression
    end

    class << self
      def builtin_names
        BUILTINS.keys
      end

      def builtin(name = "release")
        key = name.to_s.strip.downcase
        key = "release" if key.empty? || key == "default"
        key = "preview" if key == "draft" && !BUILTINS.key?("draft")
        data = BUILTINS[key] || BUILTINS["release"]
        new(
          name: BUILTINS.key?(key) ? key : "release",
          on_level: stringify(data["on_level"]),
          on_category: stringify(data["on_category"]),
          warnings_as_errors: data["warnings_as_errors"],
          max_errors: data["max_errors"],
          console: data["console"],
          structured: data["structured"],
        )
      end

      # Resolve a profile: built-in profile name < project diagnostics block
      # < CLI overrides. The CLI strict flag promotes the profile to strict
      # unless an explicit CLI profile was given.
      def resolve(name: nil, config: nil, cli: nil, strict: nil)
        cli_hash = normalize_overrides(cli)
        config_hash = normalize_overrides(config)
        cli_name = cli_hash.delete("name")
        config_name = config_hash.delete("name")
        explicit_name = cli_name || name&.to_s || config_name
        profile_name = explicit_name.to_s.strip
        profile_name = "release" if profile_name.empty?
        base = builtin(profile_name)
        merged = merge_profile(base, config_hash, source: "project")
        merged = merge_profile(merged, cli_hash, source: "cli")
        if strict == true && cli_name.nil? && config_name.to_s.empty?
          if profile_name == "release"
            strict_base = builtin("strict")
            merged = merge_profile(strict_base, config_hash, source: "project")
            merged = merge_profile(merged, cli_hash, source: "cli")
            merged = ExecutionProfile.new(**merged.to_override_hash.merge("name" => "strict").transform_keys(&:to_sym))
          else
            merged = merged.with(warnings_as_errors: true)
          end
        end
        validate_profile!(merged)
        merged
      end

      # Apply a set of overrides (symbol or string keys) to an existing
      # profile. Does not mutate the receiver.
      def override(profile, overrides)
        return profile if overrides.nil? || overrides.empty?

        base = profile.is_a?(self) ? profile : resolve(name: profile.to_s)
        result = merge_profile(base, normalize_overrides(overrides), source: "override")
        validate_profile!(result)
        result
      end

      def from_config(declaration)
        return nil if declaration.nil?
        return declaration if declaration.is_a?(self)

        if declaration.is_a?(Hash)
          return new(
            name: declaration["name"] || declaration[:name],
            on_level: stringify(declaration["on_level"] || declaration[:on_level] || {}),
            on_category: stringify(declaration["on_category"] || declaration[:on_category] || {}),
            warnings_as_errors: bool_or_nil(declaration["warnings_as_errors"] || declaration[:warnings_as_errors]),
            max_errors: declaration["max_errors"] || declaration[:max_errors],
            console: declaration["console"] || declaration[:console],
            structured: declaration["structured"] || declaration[:structured],
            suppression: declaration["suppression"] || declaration[:suppression],
          )
        end

        declaration
      end

      private

      def normalize_overrides(value)
        return {} if value.nil?
        return stringify(value) if value.is_a?(Hash)
        return value.to_override_hash if value.respond_to?(:to_override_hash)
        return {} unless value.is_a?(self)

        value.to_override_hash
      end

      def stringify(value)
        return {} if value.nil?
        return value.each_with_object({}) { |(key, item), map| map[key.to_s] = item } if value.is_a?(Hash)

        value.respond_to?(:to_h) ? stringify(value.to_h) : {}
      end

      def bool_or_nil(value)
        return nil if value.nil?

        value == true || value.to_s == "true"
      end

      def merge_profile(base, overrides, source:)
        return base if overrides.nil? || overrides.empty?

        name = overrides["name"]
        on_level = overlay_map(base.on_level, overrides["on_level"])
        on_category = overlay_map(base.on_category, overrides["on_category"])
        warnings = overrides.key?("warnings_as_errors") ? bool_or_nil(overrides["warnings_as_errors"]) : base.warnings_as_errors
        max_errors = overrides.key?("max_errors") && !overrides["max_errors"].nil? ? overrides["max_errors"].to_i : base.max_errors
        console = overrides["console"]&.to_s || base.console
        structured = overrides["structured"]&.to_s || base.structured
        suppression = overrides["suppression"]&.to_s || base.suppression
        new(
          name: name&.to_s || base.name,
          on_level: on_level,
          on_category: on_category,
          warnings_as_errors: warnings != false,
          max_errors: max_errors,
          console: console,
          structured: structured,
          suppression: suppression,
        )
      end

      def overlay_map(base, overrides)
        result = stringify(base || {})
        overrides_hash = stringify(overrides || {})
        overrides_hash.each do |key, value|
          next if value.nil?

          result[key.to_s] = value.to_s
        end
        result
      end

      def validate_profile!(profile)
        (profile.on_level || {}).each do |level, action|
          unless LEVELS.include?(level.to_s)
            raise GraphConfigError,
                  "diagnostics.on_level: unknown level #{level.inspect} " \
                  "(allowed: #{LEVELS.join(', ')})"
          end
          unless ACTIONS.include?(action.to_s)
            raise GraphConfigError,
                  "diagnostics.on_level.#{level}: unknown action " \
                  "#{action.inspect} (allowed: #{ACTIONS.join(', ')})"
          end
        end
        (profile.on_category || {}).each do |category, action|
          unless ACTIONS.include?(action.to_s)
            raise GraphConfigError,
                  "diagnostics.on_category.#{category}: unknown action " \
                  "#{action.inspect} (allowed: #{ACTIONS.join(', ')})"
          end
        end
        unless CONSOLE_MODES.include?(profile.console.to_s)
          raise GraphConfigError,
                "diagnostics.console: unknown mode #{profile.console.inspect} " \
                "(allowed: #{CONSOLE_MODES.join(', ')})"
        end
        unless STRUCTURED_MODES.include?(profile.structured.to_s)
          raise GraphConfigError,
                "diagnostics.structured: unknown sink #{profile.structured.inspect} " \
                "(allowed: #{STRUCTURED_MODES.join(', ')})"
        end
        if !profile.max_errors.nil? && profile.max_errors.to_i <= 0
          raise GraphConfigError,
                "diagnostics.max_errors must be a positive integer"
        end
        profile
      end
    end

    def to_override_hash
      {
        "name" => name,
        "on_level" => on_level,
        "on_category" => on_category,
        "warnings_as_errors" => warnings_as_errors,
        "max_errors" => max_errors,
        "console" => console,
        "structured" => structured,
        "suppression" => suppression,
      }.compact
    end

    def with(overrides)
      self.class.override(self, overrides)
    end

    def action_for(diagnostic)
      diag = diagnostic.is_a?(Diagnostic) ? diagnostic : Diagnostic.from_graph(diagnostic)
      return "ignore" if diag.suppressed?
      # fatal and internal errors always abort: there is no recovery path.
      return "abort" if diag.fatal? || diag.internal?

      if warnings_as_errors && diag.level == "warning"
        return "abort"
      end

      category_action = lookup_category_action(diag)
      return category_action if category_action

      level = effective_level(diag)
      level_action = (on_level || {})[level]
      level_action || "report"
    end

    def effective_level(diagnostic)
      level = diagnostic.level
      return "error" if diagnostic.policy == "error" && level == "warning"
      return "info" if diagnostic.policy == "info" && level != "fatal"

      level
    end

    # Category/rule matching precedence: exact rule_id, exact category,
    # wildcard patterns (most specific first), then family prefix / default.
    def lookup_category_action(diag)
      map = stringify_map(on_category)
      return nil if map.empty?

      keys = candidate_keys(diag)
      keys.each do |key|
        return map[key] if map.key?(key)
      end
      wildcard_keys = map.keys.select { |key| key.include?("*") }
                          .sort_by { |key| [-key.length, key] }
      wildcard_keys.each do |pattern|
        regex = Regexp.new("\\A" + Regexp.escape(pattern).gsub("\\*", ".*") + "\\z")
        return map[pattern] if keys.any? { |key| regex.match?(key) }
      end
      # family match on the first dotted segment (e.g. `data`): only when
      # no more-specific key exists.
      keys.each do |key|
        family = key.split(".").first
        return map[family] if map.key?(family)
      end
      nil
    end

    def candidate_keys(diag)
      keys = []
      keys << diag.rule_id.to_s unless diag.rule_id.to_s.empty?
      canonical_rule = DiagnosticTaxonomy::RULE_ALIASES[diag.rule_id.to_s]
      keys << canonical_rule if canonical_rule
      cat = diag.category.to_s
      keys << cat unless cat.empty?
      alias_cat = DiagnosticTaxonomy::CATEGORY_ALIASES[cat]
      keys << alias_cat if alias_cat && !keys.include?(alias_cat)
      if cat.include?(".")
        family, second = cat.split(".")
        keys << "#{family}.#{second}"
        keys << "#{family}.*"
        keys << family
      elsif !cat.empty?
        keys << "#{cat}.*"
      end
      keys.uniq
    end

    def stringify_map(value)
      return {} unless value.is_a?(Hash)

      value.each_with_object({}) { |(key, item), map| map[key.to_s] = item.to_s }
    end
  end
end
