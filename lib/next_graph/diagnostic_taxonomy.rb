# frozen_string_literal: true

module NextGraph
  # The diagnostic taxonomy: the rule-id / category mapping for the fail-nice
  # diagnostics (data.*, parse.*, presentation.*, validate.*, internal.*)
  # and the default stage/severity/policy each rule carries.
  module DiagnosticTaxonomy
    CATEGORIES = %w[data parse presentation validate internal].freeze

    RULES = {
      "data.missing_asset" => {
        category: "data.missing_asset", stage: "lift", severity: 1,
        policy: "error"
      },
      "data.missing_reference" => {
        category: "data.missing_reference", stage: "validation",
        severity: 1, policy: "error"
      },
      "data.missing_include" => {
        category: "data.missing_include", stage: "parse", severity: 1,
        policy: "error"
      },
      "data.missing_anchor" => {
        category: "data.missing_anchor", stage: "validation",
        severity: 1, policy: "error"
      },
      "data.broken_xref" => {
        category: "data.broken_xref", stage: "validation", severity: 1,
        policy: "error"
      },
      "data.missing_bibliography" => {
        category: "data.missing_bibliography", stage: "validation",
        severity: 1, policy: "error"
      },
      "data.svg_repaired" => {
        category: "data.invalid_svg_repaired", stage: "validation",
        severity: 2, policy: "warning"
      },
      "data.invalid_svg_repaired" => {
        category: "data.invalid_svg_repaired", stage: "validation",
        severity: 2, policy: "warning"
      },
      "data.invalid_svg" => {
        category: "data.invalid_svg", stage: "validation", severity: 1,
        policy: "error"
      },
      "data.invalid_yaml" => {
        category: "data.invalid_yaml", stage: "parse", severity: 1,
        policy: "error"
      },
      "data.invalid_json" => {
        category: "data.invalid_json", stage: "parse", severity: 1,
        policy: "error"
      },
      "data.invalid_lml" => {
        category: "data.invalid_lml", stage: "parse", severity: 1,
        policy: "error"
      },
      "data.invalid_config" => {
        category: "data.invalid_config", stage: "parse", severity: 1,
        policy: "error"
      },
      "parse.error" => {
        category: "parse.error", stage: "parse", severity: 1,
        policy: "error"
      },
      "parse.recovered" => {
        category: "parse.recovered", stage: "parse", severity: 2,
        policy: "warning"
      },
      "presentation.unresolved_xref" => {
        category: "presentation.unresolved_xref", stage: "presentation",
        severity: 2, policy: "warning"
      },
      "presentation.placeholder" => {
        category: "presentation.placeholder", stage: "presentation",
        severity: 2, policy: "warning"
      },
      "validate.general" => {
        category: "validate.general", stage: "validation", severity: 1,
        policy: "error"
      },
      "validate.rng" => {
        category: "validate.rng", stage: "validation", severity: 1,
        policy: "error"
      },
      "validate.schema" => {
        category: "validate.schema", stage: "validation", severity: 1,
        policy: "error"
      },
      "internal.error" => {
        category: "internal.error", stage: "presentation", severity: 0,
        policy: "error"
      },
      "internal.exception" => {
        category: "internal.exception", stage: "presentation",
        severity: 0, policy: "error"
      },
    }.freeze

    # Aliases between the rule ids / legacy runner codes and canonical
    # categories so policy on_category lookups match either spelling.
    CATEGORY_ALIASES = {
      "data.svg_repaired" => "data.invalid_svg_repaired",
      "data.invalid_svg_repaired" => "data.invalid_svg_repaired",
      "mxg:link/unresolved-need" => "data.missing_anchor",
      "mxg:link/unresolved-bib" => "data.missing_bibliography",
    }.freeze

    RULE_ALIASES = {
      "mxg:link/unresolved-need" => "data.missing_anchor",
      "mxg:link/unresolved-bib" => "data.missing_bibliography",
      "data.invalid_svg_repaired" => "data.svg_repaired",
    }.freeze

    module_function

    def rule(rule_id)
      id = rule_id.to_s
      canonical = RULE_ALIASES.fetch(id, id)
      entry = RULES[canonical] || RULES[id]
      if entry
        return entry.merge(rule_id: canonical)
      end

      category = category_for(id)
      {
        rule_id: id,
        category: category,
        stage: stage_for(id),
        severity: severity_for_category(category),
        policy: policy_for_severity(severity_for_category(category)),
      }
    end

    def category_for(rule_id, channel = nil)
      raw = rule_id.to_s
      return CATEGORY_ALIASES[raw] if CATEGORY_ALIASES.key?(raw)
      if (entry = RULES[raw])
        return entry[:category]
      end

      if raw.match?(/\A(data|parse|presentation|validate|internal)\./)
        parts = raw.split(".")
        return [parts[0], parts[1]].compact.join(".")
      end

      case raw
      when /\A[A-Z][A-Z0-9_]*\z/
        "validate.#{raw.downcase}"
      when %r{\Amxg:(config|schema)/}
        "parse.config"
      when %r{\Amxg:link/}
        "data.missing_reference"
      when %r{\Amxg:projection/}
        "presentation.projection"
      when %r{\Amxg:(execution|action|internal)/}
        "internal.action"
      when /exception/i
        "internal.exception"
      else
        slug = raw.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
        slug = "general" if slug.empty?
        channel.to_s == "mxg" ? "validate.#{slug}" : "validate.#{channel}_#{slug}"
      end
    end

    def stage_for(rule_id, _channel = nil)
      raw = rule_id.to_s
      category = category_for(raw)
      case category
      when /\Adata\.(missing_include|invalid_yaml|invalid_json|invalid_lml|invalid_config)/
        "parse"
      when /\Aparse\./
        "parse"
      when /\Ainternal\./
        "presentation"
      when /\Apresentation\./
        "presentation"
      when /\Adata\.missing_asset/
        "lift"
      when %r{\Amxg:config/}, %r{\Amxg:schema/}
        "composition"
      else
        "validation"
      end
    end

    def severity_for_category(category)
      case category.to_s
      when /\Ainternal\./ then 0
      when /\.svg_repaired\z/, /\.invalid_svg_repaired\z/ then 2
      when /\Avalidate\.recovered/ then 2
      else 1
      end
    end

    def policy_for_severity(severity)
      NextGraph::Diagnostic::SEVERITY_POLICY.fetch(severity, "error")
    end

    def rule_ids_for_category(category)
      target = CATEGORY_ALIASES.fetch(category.to_s, category.to_s)
      RULES.each_with_object([]) do |(id, entry), list|
        list << id if entry[:category] == target ||
                       CATEGORY_ALIASES[id] == target
      end
    end
  end
end
