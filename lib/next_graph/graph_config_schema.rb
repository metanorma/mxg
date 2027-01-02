# frozen_string_literal: true

require "psych"

module NextGraph
  # The config schema check — reads one config file's YAML AST and reports
  # unknown keys, missing required keys, wrong value kinds and unsupported
  # schema versions as positioned GraphDiagnostic instances (mxg:config/*).
  # The allowed keys mirror the Config classes (lib/next_graph/config/) and
  # the generated JSON schemas.
  #
  # Additively, the generated JSON Schema (NextGraph::LmlSchemaGenerator) and
  # its schema_version compatibility policy (LmlSchemaVersionPolicy) validate
  # the same document: version mismatches emit mxg:schema/* diagnostics with
  # the YAML origin, and structural violations the legacy checker does not
  # cover (patterns, minimum lengths/items, generated model rules) emit
  # mxg:schema/* without duplicating a diagnostic already reported at the same
  # position.
  class GraphConfigSchema
    ROOT_KEYS = %w[
      schema_version id include source_root data_sources components
      expansions models processes outputs strict execution_profile diagnostics views
      layouts profiles site variants parameters transforms projections
    ].freeze

    SECTION_KEYS = {
      "data_sources" => %w[id file root kind attach_to attributes aliases],
      "components" => %w[id inputs outputs models processes],
      "expansions" => %w[id component members bind],
      "models" => %w[id kind attributes aliases children],
      "processes" => %w[id processor method input args output],
      "outputs" => %w[id processor method input args],
      "views" => %w[name description query],
      "layouts" => %w[name strategy group_by path_template],
      "profiles" => %w[name kind version source options],
      "parameters" => %w[name type default values description],
      "transforms" => %w[name parameters],
      "projections" => %w[name description schema_version parameters select
                          compose derive label present emit fidelity],
    }.freeze

    DIAGNOSTICS_KEYS = %w[
      name on_level on_category warnings_as_errors max_errors console structured suppression
    ].freeze

    SITE_KEYS = %w[
      base_url base_path start_route routing_policy redirects nav_override
      search feeds metadata edit_url
    ].freeze

    VARIANT_KEYS = %w[
      edition locale script language stage amendment amendment_state direction
    ].freeze

    REQUIRED_KEYS = {
      "data_sources" => %w[id],
      "components" => %w[id],
      "expansions" => %w[id component],
      "models" => %w[id kind],
      "processes" => %w[id processor method output],
      "outputs" => %w[id processor method],
      "views" => %w[name],
      "layouts" => %w[name],
      "profiles" => %w[name],
      "parameters" => %w[name],
      "transforms" => %w[name],
      "projections" => %w[name],
    }.freeze

    PORT_KEYS = %w[kind optional description].freeze

    def initialize(path, text)
      @path = path
      @text = text
      @diagnostics = nil
    end

    def diagnostics
      @diagnostics ||= begin
        @diagnostics = []
        root = parse_root
        check_root(root) if root
        append_generated_diagnostics
        @diagnostics
      end
    end

    private

    # The generated schema + version policy hook: additive to the legacy
    # checks above, with positioned diagnostics from the same YAML text.
    def append_generated_diagnostics
      loaded = load_document
      return unless loaded.is_a?(Hash)

      config_kind = LmlSchemaValidator.config_kind_for(loaded)
      existing_positions = @diagnostics.map(&:position)
      LmlSchemaValidator.version_diagnostics(
        loaded, path: @path, text: @text, config_kind: config_kind
      ).each { |diagnostic| @diagnostics << diagnostic }
      LmlSchemaValidator.structural_diagnostics(
        loaded, path: @path, text: @text, config_kind: config_kind
      ).each do |diagnostic|
        next if existing_positions.include?(diagnostic.position)

        @diagnostics << diagnostic
      end
    end

    def load_document
      Psych.safe_load(@text, aliases: false)
    rescue Psych::Exception
      nil
    end

    def parse_root
      Psych.parse(@text)&.root
    rescue Psych::SyntaxError
      nil
    end

    def check_root(root)
      unless mapping?(root)
        add_error("config root must be a mapping", line: line_of(root),
                  code: "mxg:config/invalid-type")
        return
      end
      pairs = pairs_of(root)
      check_keys(pairs, ROOT_KEYS, "config")
      check_schema_version(pairs)
      check_scalar(pairs, "source_root", "config")
      check_include(pairs)
      check_strict(pairs)
      check_execution_profile(pairs)
      check_diagnostics_block(pairs)
      check_site_block(pairs)
      check_variants_block(pairs)
      SECTION_KEYS.each_key { |section| check_section(section, pairs[section]) }
    end

    def check_schema_version(pairs)
      entry = pairs["schema_version"]
      unless entry
        add_error("missing required key \"schema_version\" in config",
                  line: 1, code: "mxg:config/missing-schema-version",
                  path: @path, section: "config")
        return
      end

      value = scalar_value(entry[:value])
      return if value == SCHEMA_VERSION

      add_error(
        "unsupported schema_version #{value.inspect} (this runner supports #{SCHEMA_VERSION.inspect})",
        line: entry[:line], code: "mxg:config/unsupported-schema-version",
        section: "config",
        params: { "schema_version" => value, "supported" => SCHEMA_VERSION },
        remediation: "set schema_version to #{SCHEMA_VERSION.inspect} or migrate the config",
      )
    end

    def check_include(pairs)
      entry = pairs["include"] or return
      node = entry[:value]
      unless sequence?(node)
        add_error("\"include\" must be a list of config paths",
                  line: node ? line_of(node) : entry[:line],
                  code: "mxg:config/invalid-type", section: "config")
        return
      end

      node.children.each do |child|
        next if scalar_value(child).is_a?(String)

        add_error("\"include\" entries must be config paths (strings)",
                  line: line_of(child), code: "mxg:config/invalid-type",
                  section: "config")
      end
    end

    def check_strict(pairs)
      entry = pairs["strict"] or return
      value = scalar_value(entry[:value])
      return if value == true || value == false

      add_error("\"strict\" must be a boolean, got #{value.inspect}",
                line: entry[:line], code: "mxg:config/invalid-type",
                section: "config")
    end

    def check_scalar(pairs, key, section)
      entry = pairs[key] or return
      value = scalar_value(entry[:value])
      return if value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false

      add_error("#{key.inspect} must be a scalar value",
                line: entry[:line], code: "mxg:config/invalid-type",
                section: section)
    end

    def check_section(section, entry)
      return unless entry

      node = entry[:value]
      unless sequence?(node)
        add_error("#{section.inspect} must be a list", line: entry[:line],
                  code: "mxg:config/invalid-type", section: section)
        return
      end

      node.children.each_with_index do |child, index|
        check_entry(section, child, index)
      end
    end

    def check_entry(section, node, index)
      unless mapping?(node)
        add_error("#{section} entry #{index + 1} must be a mapping",
                  line: line_of(node), code: "mxg:config/invalid-type",
                  section: section)
        return
      end

      pairs = pairs_of(node)
      id = scalar_value(pairs["id"] && pairs["id"][:value])
      origin = { line: line_of(node), section: section, id: id }
      check_keys(pairs, SECTION_KEYS[section], "#{section} entry", origin)
      check_required(pairs, REQUIRED_KEYS[section], section, origin)
      send("check_#{section}_entry", pairs, origin)
    end

    def check_views_entry(pairs, origin)
      check_scalar(pairs, "name", "views", origin)
      check_scalar(pairs, "description", "views", origin)
      check_mapping(pairs, "query", "views", origin)
    end

    def check_layouts_entry(pairs, origin)
      %w[name strategy group_by path_template].each do |key|
        check_scalar(pairs, key, "layouts", origin)
      end
    end

    def check_profiles_entry(pairs, origin)
      %w[name kind version source].each do |key|
        check_scalar(pairs, key, "profiles", origin)
      end
      check_mapping(pairs, "options", "profiles", origin)
    end

    def check_parameters_entry(pairs, origin)
      %w[name type default description].each do |key|
        check_scalar(pairs, key, "parameters", origin)
      end
      check_string_list(pairs, "values", "parameters", origin)
    end

    def check_transforms_entry(pairs, origin)
      check_scalar(pairs, "name", "transforms", origin)
      check_mapping(pairs, "parameters", "transforms", origin)
    end

    def check_projections_entry(pairs, origin)
      %w[name description schema_version].each do |key|
        check_scalar(pairs, key, "projections", origin)
      end
      %w[select compose label fidelity].each do |key|
        check_mapping(pairs, key, "projections", origin)
      end
      %w[parameters derive present emit].each do |key|
        check_sequence(pairs, key, "projections", origin)
      end
    end


    def check_execution_profile(pairs)
      entry = pairs["execution_profile"] or return
      value = scalar_value(entry[:value])
      return if value.is_a?(String) && !value.empty?

      add_error("\"execution_profile\" must be a profile name (release, strict, preview, editor, quiet)",
                line: entry[:line], code: "mxg:config/invalid-type",
                section: "config")
    end

    def check_diagnostics_block(pairs)
      entry = pairs["diagnostics"] or return
      unless mapping?(entry[:value])
        add_error("\"diagnostics\" must be a mapping", line: entry[:line],
                  code: "mxg:config/invalid-type", section: "diagnostics")
        return
      end
      diagnostics_pairs = pairs_of(entry[:value])
      origin = { section: "diagnostics", line: entry[:line] }
      check_keys(diagnostics_pairs, DIAGNOSTICS_KEYS, "diagnostics", origin)
      %w[console structured suppression].each do |key|
        check_scalar(diagnostics_pairs, key, "diagnostics", origin)
      end
      %w[on_level on_category].each do |key|
        item = diagnostics_pairs[key] or next
        check_mapping(diagnostics_pairs, key, "diagnostics", origin)
      end
      warnings = diagnostics_pairs["warnings_as_errors"] or nil
      if warnings
        value = scalar_value(warnings[:value])
        unless value == true || value == false
          add_error("\"diagnostics.warnings_as_errors\" must be a boolean, got #{value.inspect}",
                    **origin_kwargs(origin, line: warnings[:line]),
                    code: "mxg:config/invalid-type")
        end
      end
      max_errors = diagnostics_pairs["max_errors"] or nil
      if max_errors
        value = scalar_value(max_errors[:value])
        numeric = value.is_a?(Integer) ||
                  (value.is_a?(String) && value.match?(/\A\d+\z/))
        parsed = numeric ? value.to_i : nil
        unless parsed && parsed.positive?
          add_error("\"diagnostics.max_errors\" must be a positive integer, got #{value.inspect}",
                    **origin_kwargs(origin, line: max_errors[:line]),
                    code: "mxg:config/invalid-type")
        end
      end
    end

    def check_site_block(pairs)
      entry = pairs["site"] or return
      unless mapping?(entry[:value])
        add_error("\"site\" must be a mapping", line: entry[:line],
                  code: "mxg:config/invalid-type", section: "site")
        return
      end

      site_pairs = pairs_of(entry[:value])
      origin = { section: "site" }
      check_keys(site_pairs, SITE_KEYS, "site", origin)
      %w[base_url base_path start_route nav_override edit_url].each do |key|
        check_scalar(site_pairs, key, "site", origin)
      end
      %w[routing_policy search feeds metadata].each do |key|
        check_mapping(site_pairs, key, "site", origin)
      end
      redirects = site_pairs["redirects"] or return
      unless sequence?(redirects[:value])
        add_error("\"redirects\" must be a list",
                  **origin_kwargs(origin, line: redirects[:line]),
                  code: "mxg:config/invalid-type")
        return
      end
      redirects[:value].children.each_with_index do |child, index|
        unless mapping?(child)
          add_error("site.redirects entry #{index + 1} must be a mapping",
                    **origin_kwargs(origin, line: line_of(child)),
                    code: "mxg:config/invalid-type")
          next
        end
        redirect_pairs = pairs_of(child)
        check_keys(redirect_pairs, %w[from to status], "site.redirects entry",
                   origin.merge(line: line_of(child)))
        %w[from to].each do |key|
          next if redirect_pairs.key?(key)

          add_error("missing required key #{key.inspect} in site.redirects entry",
                    **origin_kwargs(origin, line: line_of(child)),
                    code: "mxg:config/missing-key",
                    params: { "key" => key, "section" => "site.redirects" })
        end
      end
    end

    def check_variants_block(pairs)
      entry = pairs["variants"] or return
      unless mapping?(entry[:value])
        add_error("\"variants\" must be a mapping", line: entry[:line],
                  code: "mxg:config/invalid-type", section: "variants")
        return
      end

      variant_pairs = pairs_of(entry[:value])
      origin = { section: "variants" }
      check_keys(variant_pairs, VARIANT_KEYS, "variants", origin)
      VARIANT_KEYS.each { |key| check_scalar(variant_pairs, key, "variants", origin) }
    end

    def check_sequence(pairs, key, section, origin)
      entry = pairs[key] or return
      return if sequence?(entry[:value])

      add_error("#{key.inspect} must be a list",
                **origin_kwargs(origin, line: entry[:line]),
                code: "mxg:config/invalid-type")
    end

    def check_string_list(pairs, key, section, origin)
      entry = pairs[key] or return
      node = entry[:value]
      return if sequence?(node) && node.children.all? { |child| scalar_value(child).is_a?(String) }

      add_error("#{key.inspect} must be a list of strings",
                **origin_kwargs(origin, line: entry[:line]),
                code: "mxg:config/invalid-type")
    end

    def check_data_sources_entry(pairs, origin)
      file = pairs["file"]
      root = pairs["root"]
      if file && root
        add_error("data source declares both \"file\" and \"root\" — exactly one location is required",
                  code: "mxg:config/invalid-location",
                  **origin_kwargs(origin), remediation: "keep either file: or root:")
      elsif file.nil? && root.nil?
        add_error("data source declares no location (\"file\" or \"root\")",
                  code: "mxg:config/missing-location",
                  **origin_kwargs(origin), remediation: "add file: or root:")
      end
      %w[file root kind attach_to].each { |key| check_scalar(pairs, key, "data_sources", origin) }
      check_aliases(pairs, origin)
    end

    def check_models_entry(pairs, origin)
      check_scalar(pairs, "kind", "models", origin)
      check_aliases(pairs, origin)
      children = pairs["children"] or return
      node = children[:value]
      unless sequence?(node)
        add_error("\"children\" must be a list",
                  **origin_kwargs(origin, line: children[:line]),
                  code: "mxg:config/invalid-type")
        return
      end
      node.children.each_with_index do |child, index|
        check_entry("models", child, index)
      end
    end

    def check_processes_entry(pairs, origin)
      %w[processor method output].each { |key| check_scalar(pairs, key, "processes", origin) }
      check_mapping(pairs, "input", "processes", origin)
      check_mapping(pairs, "args", "processes", origin)
    end

    def check_outputs_entry(pairs, origin)
      %w[processor method].each { |key| check_scalar(pairs, key, "outputs", origin) }
      check_mapping(pairs, "input", "outputs", origin)
      check_mapping(pairs, "args", "outputs", origin)
    end

    def check_components_entry(pairs, origin)
      inputs = pairs["inputs"]
      if inputs && mapping?(inputs[:value])
        pairs_of(inputs[:value]).each do |_port, declaration|
          next unless mapping?(declaration[:value])

          check_keys(pairs_of(declaration[:value]), PORT_KEYS,
                     "component input port", origin.merge(line: declaration[:line]))
        end
      end
      %w[models processes].each do |section|
        entry = pairs[section] or next
        unless sequence?(entry[:value])
          add_error("#{section.inspect} must be a list",
                    **origin_kwargs(origin, line: entry[:line]),
                    code: "mxg:config/invalid-type")
          next
        end
        entry[:value].children.each_with_index do |child, index|
          check_entry(section, child, index)
        end
      end
    end

    def check_expansions_entry(pairs, origin)
      check_scalar(pairs, "component", "expansions", origin)
      members = pairs["members"]
      if members
        node = members[:value]
        if sequence?(node)
          node.children.each do |child|
            next if scalar_value(child).is_a?(String)

            add_error("\"members\" entries must be descriptor ids (strings)",
                      **origin_kwargs(origin, line: line_of(child)),
                      code: "mxg:config/invalid-type")
          end
        elsif !scalar_value(node).is_a?(String)
          add_error("\"members\" must be a list of descriptor ids",
                    **origin_kwargs(origin, line: members[:line]),
                    code: "mxg:config/invalid-type")
        end
      end
      check_mapping(pairs, "bind", "expansions", origin)
    end

    def check_aliases(pairs, origin)
      entry = pairs["aliases"] or return
      node = entry[:value]
      return if node.is_a?(Psych::Nodes::Sequence) && node.children.all? { |c| scalar_value(c).is_a?(String) }

      add_error("\"aliases\" must be a list of strings",
                **origin_kwargs(origin, line: entry[:line]),
                code: "mxg:config/invalid-type")
    end

    def check_mapping(pairs, key, section, origin)
      entry = pairs[key] or return
      return if mapping?(entry[:value])

      add_error("#{key.inspect} must be a mapping",
                **origin_kwargs(origin, line: entry[:line]),
                code: "mxg:config/invalid-type")
    end

    def check_scalar(pairs, key, section, origin = {})
      entry = pairs[key] or return
      value = scalar_value(entry[:value])
      return if value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false

      add_error("#{key.inspect} must be a scalar value",
                **origin_kwargs(origin, line: entry[:line]),
                code: "mxg:config/invalid-type")
    end

    def check_keys(pairs, allowed, label, origin = {})
      pairs.each do |key, entry|
        next if allowed.include?(key)

        add_error(
          "unknown key #{key.inspect} in #{label} (allowed: #{allowed.join(', ')})",
          line: entry[:line], code: "mxg:config/unknown-key",
          section: origin[:section] || "config",
          id: origin[:id], path: @path,
          params: { "key" => key, "section" => origin[:section] || "config" },
          remediation: "remove the key or check its spelling",
        )
      end
    end

    def check_required(pairs, required, section, origin)
      required.each do |key|
        next if pairs.key?(key)

        add_error(
          "missing required key #{key.inspect} in #{section} entry",
          line: origin[:line], code: "mxg:config/missing-key",
          section: section, id: origin[:id], path: @path,
          params: { "key" => key, "section" => section },
          remediation: "add #{key}: to the entry",
        )
      end
    end

    # the keyword arguments add_error takes from an entry origin hash
    def origin_kwargs(origin, line: nil)
      {
        line: line || origin[:line] || 1,
        section: origin[:section],
        id: origin[:id],
      }
    end

    def add_error(message, line:, code:, path: @path, section: nil, id: nil,
                  remediation: nil, params: nil)
      @diagnostics << GraphDiagnostic.error(
        message,
        origin: GraphOrigin.new(path: path, line: line, section: section, id: id),
        code: code, remediation: remediation, params: params,
      )
    end

    def mapping?(node)
      node.is_a?(Psych::Nodes::Mapping)
    end

    def sequence?(node)
      node.is_a?(Psych::Nodes::Sequence)
    end

    def scalar?(node)
      node.is_a?(Psych::Nodes::Scalar)
    end

    def scalar_value(node)
      return nil unless scalar?(node)

      text = node.value
      case node.tag
      when "tag:yaml.org,2002:bool"
        text == "true"
      when "tag:yaml.org,2002:int"
        text.to_i
      when "tag:yaml.org,2002:float"
        text.to_f
      else
        # Psych usually resolves plain scalars itself only on load; infer
        # booleans for the strict policy key
        if node.plain && %w[true false].include?(text)
          text == "true"
        else
          text
        end
      end
    end

    def pairs_of(node)
      result = {}
      node.children.each_slice(2) do |key, value|
        next unless scalar?(key)

        result[key.value.to_s] = { value: value, line: key.start_line + 1 }
      end
      result
    end

    def line_of(node)
      return 1 if node.nil?

      node.start_line + 1
    end
  end
end
