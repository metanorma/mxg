# frozen_string_literal: true

require "psych"

module NextGraph
  # The bridge from the M4 locale-variant projection language to the
  # Metanorma document-collection site pipeline (#39/#40): the rendering
  # configuration's projections that declare the `locale-variant-routing`
  # derive are evaluated against the collection graph and their OutputModel
  # `locale_variants` view and per-entry derived data become the SiteModel
  # builder options (`locale_variants:`, `entry_derived:`) that the core
  # collection pipeline forwards to Metanorma::Document::SiteModel.build.
  #
  # The bridge is opt-in: a rendering configuration without a
  # locale-variant-routing projection contributes no options and the site
  # model/serializers are unchanged.
  class CollectionLocaleVariants
    DERIVE_NAME = Projection::LocaleVariants::Transform::NAME
    ENTRY_DERIVED_KEYS = %w[
      variant_route hreflang alternates html_dir writing_mode
    ].freeze

    attr_reader :diagnostics

    def initialize(configuration_path:, graph:, kind: nil)
      @configuration_path = configuration_path.to_s
      @graph = graph
      @kind = kind.to_s
      @diagnostics = []
    end

    # the SiteModel builder options the M4 locale-variant projections
    # contribute: {} when the configuration declares none, or none evaluate
    # cleanly
    def builder_options
      definitions = locale_variant_definitions
      return {} if definitions.empty?

      views = []
      derived = {}
      definitions.each do |definition, bindings, profiles|
        result = evaluate(definition, bindings, profiles)
        @diagnostics.concat(result.diagnostics)
        next unless result.valid?

        view = result.output_model.locale_variants
        views << view if view.is_a?(Hash)
        collect_entry_derived(result, derived)
      end

      options = {}
      view = merge_views(views)
      options[:locale_variants] = view if view
      options[:entry_derived] = derived unless derived.empty?
      options
    end

    private

    def load_configuration
      return nil if @configuration_path.empty?

      text = File.read(@configuration_path)
      case File.extname(@configuration_path).downcase
      when ".json" then Config::File.from_json(text)
      when ".yml", ".yaml" then Config::File.from_yaml(text)
      end
    rescue SystemCallError, Psych::Exception, Lutaml::Model::Error
      nil
    end

    def configuration
      return @configuration if @configuration_loaded

      @configuration_loaded = true
      @configuration = load_configuration
    end

    def locale_variant_definitions
      config = configuration
      return [] if config.nil?

      candidates = Array(config.projections).select do |definition|
        Array(definition.derives).any? do |derive|
          derive.name.to_s == DERIVE_NAME
        end
      end
      return [] if candidates.empty?

      selected = select_for_kind(candidates)
      variants = variants_hash(config.variants)
      defaults = parameter_defaults(config.parameters)
      profiles = profiles_map(config.profiles)
      selected.map do |definition|
        [
          definition,
          Projection::Plan.bindings_for(definition, variants, defaults),
          profiles,
        ]
      end
    end

    # the site output kind selects the site projection when a configuration
    # also declares locale-variant routing for a non-site projection (for
    # example the complete-edition PDF); otherwise every matching projection
    # contributes
    def select_for_kind(candidates)
      return candidates if @kind.empty?

      matching = candidates.select do |definition|
        Array(definition.emits).any? do |emit|
          emit.kind.to_s == @kind
        end
      end
      matching.empty? ? candidates : matching
    end

    def variants_hash(variants)
      value = GraphCanonical.value(variants)
      return {} unless value.is_a?(Hash)

      value.each_with_object({}) do |(key, item), map|
        map[key.to_s] = item
      end
    end

    def parameter_defaults(parameters)
      Array(parameters).each_with_object({}) do |parameter, map|
        name = parameter.name.to_s
        next if name.empty?

        default = parameter.default
        map[name] = default.to_s unless default.nil? || default.to_s.empty?
      end
    end

    def profiles_map(profiles)
      Array(profiles).each_with_object({}) do |profile, map|
        name = profile.name.to_s
        next if name.empty?

        map[name] = GraphCanonical.value(profile.to_hash)
      end
    end

    def evaluate(definition, bindings, profiles)
      Projection::Evaluator.new(
        definition: definition, graph: @graph, parameters: bindings,
        profiles: profiles,
      ).evaluate
    end

    def collect_entry_derived(result, derived)
      entries = result.output_model.entries
      address_counts = Hash.new(0)
      entries.each do |entry|
        address = entry.address.to_s
        address_counts[address] += 1 unless address.empty?
      end
      entries.each do |entry|
        values = ENTRY_DERIVED_KEYS.each_with_object({}) do |key, map|
          value = entry.derived[key.to_s]
          map[key.to_s] = value unless value.nil?
        end
        next if values.empty?

        derived[entry.id.to_s] = values
        address = entry.address.to_s
        next if address.empty? || address_counts[address] > 1

        derived[address] ||= values
      end
    end

    def merge_views(views)
      views = Array(views).compact
      return nil if views.empty?
      return views.first if views.size == 1

      merged = {}
      parity = merge_parity(views)
      merged["parity"] = parity if parity
      capabilities = merge_capabilities(views)
      merged["capabilities"] = capabilities if capabilities
      routing = merge_routing(views)
      merged["routing"] = routing if routing
      merged.empty? ? nil : merged
    end

    def merge_parity(views)
      found = false
      groups = []
      green = true
      views.each do |view|
        parity = view["parity"]
        next unless parity.is_a?(Hash)

        found = true
        groups.concat(Array(parity["groups"]))
        green &&= parity["green"] == true
      end
      return nil unless found

      {
        "groups" => dedupe(groups) { |group| group["identity"].to_s },
        "green" => green,
      }
    end

    def merge_capabilities(views)
      found = false
      checks = []
      valid = true
      views.each do |view|
        capabilities = view["capabilities"]
        next unless capabilities.is_a?(Hash)

        found = true
        checks.concat(Array(capabilities["checks"]))
        valid &&= capabilities["valid"] == true
      end
      return nil unless found

      {
        "checks" => dedupe(checks) do |check|
          [check["identity"], check["locale"], check["profile"],
           check["direction"], check["script"]].map(&:to_s)
        end,
        "valid" => valid,
      }
    end

    def merge_routing(views)
      found = false
      policy = nil
      routes = []
      selectors = []
      valid = true
      views.each do |view|
        routing = view["routing"]
        next unless routing.is_a?(Hash)

        found = true
        policy ||= routing["policy"] if routing["policy"].is_a?(Hash)
        routes.concat(Array(routing["routes"]))
        selectors.concat(Array(routing["selectors"]))
        valid &&= routing["valid"] == true
      end
      return nil unless found

      {
        "policy" => policy,
        "routes" => dedupe(routes) do |route|
          [route["identity"], route["locale"], route["script"],
           route["direction"], route["edition"], route["prerelease"],
           route["path"]].map(&:to_s)
        end,
        "selectors" => dedupe(selectors) do |selector|
          [selector["identity"], selector["selector"], selector["segment"],
           selector["locale"], selector["path"]].map(&:to_s)
        end,
        "valid" => valid,
      }.compact
    end

    def dedupe(items)
      seen = {}
      items.each_with_object([]) do |item, result|
        key = yield(item)
        next if seen.key?(key)

        seen[key] = true
        result << item
      end
    end
  end
end
