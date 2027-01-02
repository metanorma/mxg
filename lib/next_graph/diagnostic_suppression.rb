# frozen_string_literal: true

require "metanorma/validate/suppression/config"

module NextGraph
  # The adapter over the existing Metanorma validation-suppression config
  # (metanorma-validation-suppression/1): rules and category_rules evaluate
  # before the execution profile, and every suppressed or reclassified
  # diagnostic leaves an audit record instead of being silently dropped.
  class DiagnosticSuppression
    attr_reader :config, :path

    def initialize(config, path: nil)
      @config = config
      @path = path
    end

    def self.empty
      new(nil)
    end

    def self.from_file(path)
      expanded = File.expand_path(path.to_s)
      config = Metanorma::Standoc::Validate::Suppression::Config
               .from_yaml(expanded)
      new(config, path: expanded)
    rescue GraphError
      raise
    rescue StandardError => e
      raise GraphConfigError,
            "invalid diagnostics suppression config #{path}: #{e.message}"
    end

    def self.from_config_value(value = nil, base_dir: nil, **kwargs)
      value = kwargs if value.nil? && !kwargs.empty?
      return nil if value.nil?
      return value if value.is_a?(self)

      if value.is_a?(Hash)
        yaml = value.respond_to?(:to_yaml) ? value.to_yaml : nil
        return new(Metanorma::Standoc::Validate::Suppression::Config
                   .from_yaml_string(yaml))
      end

      text = value.to_s
      path = base_dir ? File.expand_path(text, base_dir) : File.expand_path(text)
      return from_file(path) if File.file?(path)

      new(Metanorma::Standoc::Validate::Suppression::Config
          .from_yaml_string(text))
    end

    def empty?
      @config.nil? || @config.empty?
    end

    # Apply suppression to one diagnostic, returning [diagnostic, audit].
    # No matching rule returns the diagnostic unchanged and nil audit.
    def apply(diagnostic, category: nil)
      return [diagnostic, nil] if empty?

      action = @config.action_for(
        id: diagnostic.rule_id,
        message: diagnostic.message,
        category: category || diagnostic.category,
        severity: diagnostic.severity,
        location: diagnostic.position,
      )
      return [diagnostic, nil] unless action

      new_diagnostic, audit_action = apply_action(diagnostic, action)
      audit = {
        "rule_id" => new_diagnostic.rule_id,
        "category" => new_diagnostic.category,
        "action" => audit_action,
        "reason" => action[:reason].to_s,
        "original_policy" => diagnostic.policy,
        "original_severity" => diagnostic.severity,
        "suppression_config" => @path,
      }.compact
      [new_diagnostic, audit]
    end

    private

    def apply_action(diagnostic, action)
      case action[:action]
      when :off, :allow, :exclude
        [diagnostic.copy(policy: "suppressed"), "suppressed"]
      when :escalate
        [diagnostic.copy(policy: "error"), "escalated"]
      when :reclassify
        severity = action[:severity]
        [diagnostic.copy(severity: severity,
                         policy: Diagnostic::SEVERITY_POLICY.fetch(severity, "info")),
         "reclassified"]
      else
        [diagnostic, action[:action].to_s]
      end
    end
  end
end
