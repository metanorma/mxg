# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Projection
    # Locale variants on shared identity, script/direction dimensions and
    # trilingual parity (#40): one node identity addressed in several locales
    # with identical anchors and a parity check; script/direction variant
    # dimensions (vertical layout, bidi, semantic punctuation) with render
    # capabilities declared per profile; variant routing with symbolic
    # selectors (latest / latest-prerelease) and per-variant route/hreflang
    # policy for site output.
    module LocaleVariants
      CHANNEL = "locale"
      SCHEMA_VERSION = "1"
      DIRECTIONS = %w[ltr rtl ttb btt].freeze
      RTL_SCRIPTS = %w[Adlm Arab Hebr Mand Mendo Nkoo Rohg Syrc Thaa Yezi].freeze
      ROUTE_PLACEHOLDERS = %w[identity locale language script direction
                              edition selector slug].freeze
      HREFLANG_FIELDS = %w[locale language].freeze
      DEFAULT_ROUTE_TEMPLATE = "{identity}/{locale}.html"
      DEFAULT_SYMBOLIC_ROUTE_TEMPLATE = "{identity}/{locale}/{selector}.html"
      DEFAULT_LATEST_SEGMENT = "latest"
      DEFAULT_PRERELEASE_SEGMENT = "latest-prerelease"

      module_function

      def slug_segment(text)
        value = text.to_s.downcase.gsub(/[^a-z0-9]+/, "-")
        value.gsub(/\A-+|-+\z/, "")
      end

      def slug(text)
        value = slug_segment(text)
        value.empty? ? "document" : value
      end

      def rtl_script?(script)
        RTL_SCRIPTS.any? { |item| item.casecmp?(script.to_s) }
      end

      def normalize_direction(value)
        text = value.to_s.strip.downcase
        return "ltr" if text.empty?
        return "ttb" if text == "vertical"

        text
      end

      def placeholder_names(template)
        template.to_s.scan(/\{([^}]+)\}/).flatten.uniq
      end

      # One locale variant of a shared node identity. Script, direction and
      # vertical layout are the script/direction variant dimensions; the
      # anchor is shared across locales of the same identity.
      class LocaleVariant < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :identity, :string
        attribute :node_id, :string
        attribute :address, :string
        attribute :title, :string
        attribute :locale, :string
        attribute :language, :string
        attribute :script, :string
        attribute :direction, :string, default: "ltr"
        attribute :vertical_layout, :boolean, default: false
        attribute :edition, :string
        attribute :prerelease, :boolean, default: false
        attribute :anchor, :string
        attribute :profile, :string

        key_value do
          map "identity", to: :identity
          map "node_id", to: :node_id
          map "address", to: :address
          map "title", to: :title
          map "locale", to: :locale
          map "language", to: :language
          map "script", to: :script
          map "direction", to: :direction
          map "vertical_layout", to: :vertical_layout
          map "edition", to: :edition
          map "prerelease", to: :prerelease
          map "anchor", to: :anchor
          map "profile", to: :profile
        end

        def effective_direction
          LocaleVariants.normalize_direction(direction)
        end

        def bidi_required?
          effective_direction == "rtl" ||
            LocaleVariants.rtl_script?(script)
        end

        def vertical_required?
          vertical_layout == true ||
            %w[ttb btt].include?(effective_direction)
        end

        def semantic_punctuation_required?
          bidi_required? || vertical_required?
        end

        def html_dir
          bidi_required? ? "rtl" : "ltr"
        end

        def writing_mode
          return "horizontal-tb" unless vertical_required?

          effective_direction == "btt" ? "vertical-lr" : "vertical-rl"
        end

        def validation_errors
          errors = []
          errors << "locale variant requires an identity" if identity.to_s.strip.empty?
          errors << "locale variant requires a locale" if locale.to_s.strip.empty?
          errors << "locale variant requires an anchor" if anchor.to_s.strip.empty?
          unless DIRECTIONS.include?(effective_direction)
            errors << "locale variant direction must be one of " \
              "#{DIRECTIONS.join(', ')}, got #{direction.inspect}"
          end
          errors
        end
      end

      # A language alternate of a variant route.
      class HreflangAlternate < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :hreflang, :string
        attribute :path, :string
        attribute :locale, :string

        key_value do
          map "hreflang", to: :hreflang
          map "path", to: :path
          map "locale", to: :locale
        end
      end

      # A routed locale variant: the derived path, hreflang value and
      # alternates of one variant in the site output.
      class VariantRoute < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :identity, :string
        attribute :locale, :string
        attribute :language, :string
        attribute :script, :string
        attribute :direction, :string
        attribute :edition, :string
        attribute :prerelease, :boolean, default: false
        attribute :path, :string
        attribute :hreflang, :string
        attribute :canonical, :boolean, default: true
        attribute :profile, :string
        attribute :alternates, HreflangAlternate, collection: true,
                                                   default: -> { [] }

        key_value do
          map "identity", to: :identity
          map "locale", to: :locale
          map "language", to: :language
          map "script", to: :script
          map "direction", to: :direction
          map "edition", to: :edition
          map "prerelease", to: :prerelease
          map "path", to: :path
          map "hreflang", to: :hreflang
          map "canonical", to: :canonical
          map "profile", to: :profile
          map "alternates", to: :alternates
        end
      end

      # A symbolic selector route (latest / latest-prerelease) resolved to a
      # concrete variant route.
      class SymbolicRoute < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :identity, :string
        attribute :selector, :string
        attribute :segment, :string
        attribute :locale, :string
        attribute :edition, :string
        attribute :prerelease, :boolean, default: false
        attribute :path, :string
        attribute :target_path, :string

        key_value do
          map "identity", to: :identity
          map "selector", to: :selector
          map "segment", to: :segment
          map "locale", to: :locale
          map "edition", to: :edition
          map "prerelease", to: :prerelease
          map "path", to: :path
          map "target_path", to: :target_path
        end
      end

      # The per-variant route and hreflang policy of the site output.
      class RoutingPolicy < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :route_template, :string, default: DEFAULT_ROUTE_TEMPLATE
        attribute :symbolic_route_template, :string,
                                            default: DEFAULT_SYMBOLIC_ROUTE_TEMPLATE
        attribute :hreflang_field, :string, default: "locale"
        attribute :include_script, :boolean, default: false
        attribute :x_default, :string
        attribute :latest_segment, :string, default: DEFAULT_LATEST_SEGMENT
        attribute :prerelease_segment, :string,
                                        default: DEFAULT_PRERELEASE_SEGMENT
        attribute :default_locale, :string

        key_value do
          map "route_template", to: :route_template
          map "symbolic_route_template", to: :symbolic_route_template
          map "hreflang_field", to: :hreflang_field
          map "include_script", to: :include_script
          map "x_default", to: :x_default
          map "latest_segment", to: :latest_segment
          map "prerelease_segment", to: :prerelease_segment
          map "default_locale", to: :default_locale
        end

        def validation_errors
          errors = []
          validate_template("route_template", route_template, errors)
          validate_template("symbolic_route_template",
                            symbolic_route_template, errors)
          unless LocaleVariants.placeholder_names(symbolic_route_template)
                                 .include?("selector")
            errors << "symbolic_route_template must use the {selector} placeholder"
          end
          unless HREFLANG_FIELDS.include?(hreflang_field.to_s)
            errors << "hreflang_field must be one of " \
              "#{HREFLANG_FIELDS.join(', ')}, got #{hreflang_field.inspect}"
          end
          if latest_segment.to_s.strip.empty? ||
              prerelease_segment.to_s.strip.empty?
            errors << "latest_segment and prerelease_segment must not be empty"
          elsif latest_segment.to_s == prerelease_segment.to_s
            errors << "latest_segment and prerelease_segment must differ"
          end
          errors
        end

        private

        def validate_template(name, template, errors)
          if template.to_s.strip.empty?
            errors << "#{name} must not be empty"
            return
          end
          unknown = LocaleVariants.placeholder_names(template) - ROUTE_PLACEHOLDERS
          return if unknown.empty?

          errors << "#{name} has unknown placeholder(s) #{unknown.join(', ')}"
        end
      end

      # The render capability declared for one presentation profile: vertical
      # layout, bidi, semantic punctuation, supported directions and scripts.
      class RenderCapability < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :profile, :string
        attribute :vertical_layout, :boolean, default: false
        attribute :bidi, :boolean, default: false
        attribute :semantic_punctuation, :boolean, default: false
        attribute :directions, :string, collection: true, default: -> { ["ltr"] }
        attribute :scripts, :string, collection: true, default: -> { [] }

        key_value do
          map "profile", to: :profile
          map "vertical_layout", to: :vertical_layout
          map "bidi", to: :bidi
          map "semantic_punctuation", to: :semantic_punctuation
          map "directions", to: :directions
          map "scripts", to: :scripts
        end

        def validation_errors
          errors = []
          errors << "render capability requires a profile" if profile.to_s.strip.empty?
          if Array(directions).empty?
            errors << "render capability #{profile.inspect} requires at least one direction"
          end
          Array(directions).each do |direction|
            next if DIRECTIONS.include?(direction.to_s)

            errors << "render capability #{profile.inspect} has unsupported " \
              "direction #{direction.inspect}"
          end
          errors
        end
      end

      # The declared render capabilities of all profiles.
      class RenderCapabilities < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :profiles, RenderCapability, collection: true,
                                               default: -> { [] }

        key_value do
          map "profiles", to: :profiles
        end

        def lookup(name)
          Array(profiles).find { |capability| capability.profile.to_s == name.to_s }
        end

        def validation_errors
          errors = []
          seen = {}
          Array(profiles).each do |capability|
            capability.validation_errors.each do |message|
              errors << message
            end
            profile = capability.profile.to_s
            next if profile.strip.empty?

            if seen.key?(profile)
              errors << "render capability profile #{profile.inspect} is declared more than once"
            else
              seen[profile] = capability
            end
          end
          errors
        end
      end

      # One capability check of a variant against its profile capability.
      class CapabilityCheck < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :identity, :string
        attribute :locale, :string
        attribute :profile, :string
        attribute :direction, :string
        attribute :script, :string
        attribute :bidi_required, :boolean, default: false
        attribute :vertical_required, :boolean, default: false
        attribute :semantic_punctuation_required, :boolean, default: false
        attribute :supported, :boolean, default: false
        attribute :missing_capabilities, :string, collection: true,
                                                  default: -> { [] }
        attribute :html_dir, :string
        attribute :writing_mode, :string

        key_value do
          map "identity", to: :identity
          map "locale", to: :locale
          map "profile", to: :profile
          map "direction", to: :direction
          map "script", to: :script
          map "bidi_required", to: :bidi_required
          map "vertical_required", to: :vertical_required
          map "semantic_punctuation_required", to: :semantic_punctuation_required
          map "supported", to: :supported
          map "missing_capabilities", to: :missing_capabilities
          map "html_dir", to: :html_dir
          map "writing_mode", to: :writing_mode
        end

        def supported?
          supported == true
        end
      end

      # The capability report: each variant's check plus typed diagnostics.
      class CapabilityReport
        attr_reader :checks, :diagnostics

        def initialize(checks:, diagnostics:)
          @checks = Array(checks)
          @diagnostics = Array(diagnostics)
        end

        def valid?
          @diagnostics.none?(&:error?)
        end

        def check(identity, locale)
          @checks.find do |item|
            item.identity.to_s == identity.to_s &&
              item.locale.to_s == locale.to_s
          end
        end

        def to_report
          {
            "schema_version" => SCHEMA_VERSION,
            "checks" => @checks.map(&:to_hash),
            "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          }
        end
      end

      # The compliance mapping result for variant routing.
      class VariantRoutingResult
        attr_reader :routes, :selectors, :policy, :diagnostics

        def initialize(routes:, selectors:, policy:, diagnostics:)
          @routes = Array(routes)
          @selectors = Array(selectors)
          @policy = policy
          @diagnostics = Array(diagnostics)
        end

        def valid?
          @diagnostics.none?(&:error?)
        end

        def route_for(identity, locale, edition: nil)
          @routes.find do |route|
            route.identity.to_s == identity.to_s &&
              route.locale.to_s == locale.to_s &&
              (edition.nil? || route.edition.to_s == edition.to_s)
          end
        end

        def symbolic_route(identity, selector, locale: nil)
          @selectors.find do |route|
            route.identity.to_s == identity.to_s &&
              route.selector.to_s == selector.to_s &&
              (locale.nil? || route.locale.to_s == locale.to_s)
          end
        end

        def to_report
          {
            "schema_version" => SCHEMA_VERSION,
            "policy" => policy&.to_hash,
            "routes" => @routes.map(&:to_hash),
            "selectors" => @selectors.map(&:to_hash),
            "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          }
        end
      end

      # Checks render capabilities of variants against the profiles they
      # declare.
      class CapabilityChecker
        def self.call(variants: nil, nodes: nil, capabilities:)
          new(variants: variants, nodes: nodes,
              capabilities: capabilities).call
        end

        def initialize(variants: nil, nodes: nil, capabilities:)
          @variants = variants || LocaleVariants.extract(nodes || [])
          @capabilities = normalize_capabilities(capabilities)
          @lookup = {}
        end

        def call
          diagnostics = []
          validate_capabilities(diagnostics)
          checks = Array(@variants)
                   .sort_by { |variant| [variant.identity.to_s, variant.locale.to_s, variant.script.to_s] }
                   .map { |variant| check_variant(variant, diagnostics) }
          CapabilityReport.new(checks: checks, diagnostics: diagnostics)
        end

        private

        def normalize_capabilities(capabilities)
          case capabilities
          when RenderCapabilities then capabilities
          when RenderCapability
            RenderCapabilities.new(profiles: [capabilities])
          when Array
            RenderCapabilities.new(profiles: capabilities)
          else
            raise ArgumentError,
                  "capabilities must be RenderCapabilities, RenderCapability " \
                  "or an array of RenderCapability, got #{capabilities.class}"
          end
        end

        def validate_capabilities(diagnostics)
          @capabilities.validation_errors.each do |message|
            diagnostics << error(
              message, code: "mxg:locale/invalid-capability",
              params: { "scope" => "capabilities" },
            )
          end
          Array(@capabilities.profiles).each do |capability|
            next if capability.profile.to_s.strip.empty?

            @lookup[capability.profile.to_s] = capability
          end
        end

        def check_variant(variant, diagnostics)
          variant.validation_errors.each do |message|
            diagnostics << error(
              message, code: "mxg:locale/invalid-variant",
              params: { "identity" => variant.identity.to_s,
                        "locale" => variant.locale.to_s },
            )
          end
          direction = variant.effective_direction
          profile = variant.profile.to_s
          capability = @lookup[profile]
          if profile.empty? || capability.nil?
            diagnostics << error(
              "locale variant #{variant.identity.inspect}/#{variant.locale.inspect} " \
              "declares no known render profile #{profile.inspect}",
              code: "mxg:locale/missing-render-profile",
              params: { "identity" => variant.identity.to_s,
                        "locale" => variant.locale.to_s,
                        "profile" => profile },
            )
            return CapabilityCheck.new(
              identity: variant.identity.to_s,
              locale: variant.locale.to_s,
              profile: profile,
              direction: direction,
              script: variant.script.to_s,
              bidi_required: variant.bidi_required?,
              vertical_required: variant.vertical_required?,
              semantic_punctuation_required: variant.semantic_punctuation_required?,
              supported: false,
              missing_capabilities: ["profile"],
              html_dir: variant.html_dir,
              writing_mode: variant.writing_mode,
            )
          end

          missing = []
          capability_directions = Array(capability.directions).map(&:to_s)
          unless capability_directions.include?(direction)
            missing << "direction:#{direction}"
            diagnostics << error(
              "render profile #{profile.inspect} does not support direction " \
              "#{direction.inspect} (variant #{variant.identity.inspect}/" \
              "#{variant.locale.inspect})",
              code: "mxg:locale/capability-direction",
              params: { "identity" => variant.identity.to_s,
                        "locale" => variant.locale.to_s,
                        "profile" => profile,
                        "direction" => direction },
            )
          end
          if variant.bidi_required? && capability.bidi != true
            missing << "bidi"
            diagnostics << error(
              "render profile #{profile.inspect} does not declare bidi support " \
              "(variant #{variant.identity.inspect}/#{variant.locale.inspect})",
              code: "mxg:locale/capability-bidi",
              params: { "identity" => variant.identity.to_s,
                        "locale" => variant.locale.to_s,
                        "profile" => profile },
            )
          end
          if variant.vertical_required? && capability.vertical_layout != true
            missing << "vertical_layout"
            diagnostics << error(
              "render profile #{profile.inspect} does not declare vertical " \
              "layout support (variant #{variant.identity.inspect}/" \
              "#{variant.locale.inspect})",
              code: "mxg:locale/capability-vertical",
              params: { "identity" => variant.identity.to_s,
                        "locale" => variant.locale.to_s,
                        "profile" => profile },
            )
          end
          if variant.semantic_punctuation_required? &&
              capability.semantic_punctuation != true
            missing << "semantic_punctuation"
            diagnostics << error(
              "render profile #{profile.inspect} does not declare semantic " \
              "punctuation support (variant #{variant.identity.inspect}/" \
              "#{variant.locale.inspect})",
              code: "mxg:locale/capability-punctuation",
              params: { "identity" => variant.identity.to_s,
                        "locale" => variant.locale.to_s,
                        "profile" => profile },
            )
          end
          if !variant.script.to_s.empty? &&
              !Array(capability.scripts).empty? &&
              !Array(capability.scripts).any? do |script|
                script.to_s.casecmp?(variant.script.to_s)
              end
            missing << "script:#{variant.script}"
            diagnostics << error(
              "render profile #{profile.inspect} does not declare script " \
              "#{variant.script.inspect} support (variant " \
              "#{variant.identity.inspect}/#{variant.locale.inspect})",
              code: "mxg:locale/capability-script",
              params: { "identity" => variant.identity.to_s,
                        "locale" => variant.locale.to_s,
                        "profile" => profile,
                        "script" => variant.script.to_s },
            )
          end

          CapabilityCheck.new(
            identity: variant.identity.to_s,
            locale: variant.locale.to_s,
            profile: profile,
            direction: direction,
            script: variant.script.to_s,
            bidi_required: variant.bidi_required?,
            vertical_required: variant.vertical_required?,
            semantic_punctuation_required: variant.semantic_punctuation_required?,
            supported: missing.empty?,
            missing_capabilities: missing,
            html_dir: variant.html_dir,
            writing_mode: variant.writing_mode,
          )
        end

        def error(message, code:, params: nil)
          GraphDiagnostic.error(
            message, code: code, params: params,
            channel: LocaleVariants::CHANNEL,
          )
        end
      end

      # Variant routing with symbolic selectors (latest / latest-prerelease)
      # and per-variant route/hreflang policy.
      class VariantRouter
        def self.call(variants: nil, nodes: nil, policy: nil)
          new(variants: variants, nodes: nodes, policy: policy).call
        end

        def initialize(variants: nil, nodes: nil, policy: nil)
          @variants = variants || LocaleVariants.extract(nodes || [])
          @policy = policy || RoutingPolicy.new
          if @policy.is_a?(Hash)
            @policy = RoutingPolicy.from_hash(stringify(@policy))
          end
        end

        def call
          diagnostics = []
          validate(diagnostics)
          if diagnostics.any?(&:error?)
            return VariantRoutingResult.new(
              routes: [], selectors: [], policy: @policy,
              diagnostics: diagnostics,
            )
          end

          routes = build_routes
          assign_alternates(routes)
          selectors = build_selectors(routes)
          validate_route_collisions(routes, selectors, diagnostics)
          VariantRoutingResult.new(
            routes: routes, selectors: selectors, policy: @policy,
            diagnostics: diagnostics,
          )
        end

        private

        def stringify(value)
          case value
          when Hash
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = stringify(item)
            end
          when Array
            value.map { |item| stringify(item) }
          else
            value
          end
        end

        def validate(diagnostics)
          @policy.validation_errors.each do |message|
            diagnostics << error(
              message, code: "mxg:locale/invalid-routing-policy",
              params: { "scope" => "routing_policy" },
            )
          end
          Array(@variants).each do |variant|
            variant.validation_errors.each do |message|
              diagnostics << error(
                message, code: "mxg:locale/invalid-variant",
                params: { "identity" => variant.identity.to_s,
                          "locale" => variant.locale.to_s },
              )
            end
          end
        end

        def sorted_variants
          Array(@variants).sort_by do |variant|
            [variant.identity.to_s, variant.locale.to_s,
             variant.script.to_s, variant.effective_direction,
             variant.edition.to_s, variant.prerelease ? "1" : "0",
             variant.node_id.to_s]
          end
        end

        def build_routes
          sorted_variants.map do |variant|
            path = render_template(
              @policy.route_template,
              placeholders_for(variant),
            )
            VariantRoute.new(
              identity: variant.identity.to_s,
              locale: variant.locale.to_s,
              language: (variant.language.to_s.empty? ? variant.locale : variant.language).to_s,
              script: variant.script.to_s,
              direction: variant.effective_direction,
              edition: variant.edition.to_s,
              prerelease: variant.prerelease == true,
              path: path,
              hreflang: hreflang_for(variant),
              canonical: canonical_for(variant),
              profile: variant.profile.to_s,
            )
          end
        end

        def placeholders_for(variant, selector: nil)
          {
            "identity" => LocaleVariants.slug(variant.identity),
            "locale" => LocaleVariants.slug_segment(variant.locale),
            "language" => LocaleVariants.slug_segment(
              variant.language.to_s.empty? ? variant.locale : variant.language
            ),
            "script" => LocaleVariants.slug_segment(variant.script),
            "direction" => variant.effective_direction,
            "edition" => LocaleVariants.slug_segment(variant.edition),
            "selector" => LocaleVariants.slug_segment(selector.to_s),
            "slug" => LocaleVariants.slug_segment(
              variant.title.to_s.empty? ? variant.identity : variant.title
            ),
          }
        end

        def render_template(template, placeholders)
          rendered = template.to_s.gsub(/\{([^}]+)\}/) do
            placeholders[Regexp.last_match(1).to_s].to_s
          end
          rendered.gsub(%r{/+}, "/").sub(%r{\A/}, "")
        end

        def hreflang_for(variant)
          field = @policy.hreflang_field.to_s
          base = if field == "language"
                   variant.language.to_s.empty? ? variant.locale.to_s : variant.language.to_s
                 else
                   variant.locale.to_s
                 end
          return base unless @policy.include_script == true

          script = variant.script.to_s
          return base if script.empty?
          return base if base.downcase.end_with?("-#{script.downcase}")

          "#{base}-#{script[0].upcase}#{script[1..].to_s.downcase}"
        end

        def canonical_for(variant)
          default = @policy.default_locale.to_s
          return true if default.empty?

          variant.locale.to_s == default
        end

        def assign_alternates(routes)
          groups = routes.group_by do |route|
            [route.identity.to_s, route.edition.to_s,
             route.prerelease == true ? "1" : "0"]
          end
          groups.each_value do |group|
            alternates = group.map do |route|
              HreflangAlternate.new(
                hreflang: route.hreflang, path: route.path,
                locale: route.locale,
              )
            end.uniq(&:hreflang).sort_by do |alternate|
              [alternate.hreflang.to_s, alternate.path.to_s]
            end
            if !@policy.x_default.to_s.empty? &&
                group.any? && alternates.size >= 2
              target = group.find do |route|
                route.locale.to_s == @policy.x_default.to_s
              end
              if target
                alternates << HreflangAlternate.new(
                  hreflang: "x-default", path: target.path,
                  locale: target.locale,
                )
              end
            end
            next if alternates.size < 2

            alternates = alternates.sort_by do |alternate|
              [alternate.hreflang.to_s, alternate.path.to_s]
            end
            group.each { |route| route.alternates = alternates }
          end
        end

        def build_selectors(routes)
          selectors = []
          groups = routes.group_by do |route|
            [route.identity.to_s, route.locale.to_s,
             route.script.to_s, route.direction.to_s]
          end
          groups.each_value do |group|
            next if group.all? { |route| route.edition.to_s.strip.empty? }

            stable = group.reject { |route| route.prerelease == true }
            stable_pool = stable.empty? ? group : stable
            latest = latest_route(stable_pool)
            if latest
              selectors << symbolic_route(latest, "latest",
                                          @policy.latest_segment)
            end
            prereleases = group.select { |route| route.prerelease == true }
            next if prereleases.empty?

            latest_pre = latest_route(prereleases)
            selectors << symbolic_route(latest_pre, "latest-prerelease",
                                        @policy.prerelease_segment)
          end
          selectors.compact.sort_by do |route|
            [route.identity.to_s, route.locale.to_s, route.selector.to_s]
          end
        end

        def latest_route(group)
          group.max_by do |route|
            [edition_key(route.edition), route.locale.to_s]
          end
        end

        def edition_key(value)
          text = value.to_s.strip
          return [-1, []] if text.empty?

          [0, Gem::Version.new(text)]
        rescue ArgumentError
          [1, text]
        end

        def symbolic_route(target, selector, segment)
          symbols = placeholders_for(
            LocaleVariant.new(
              identity: target.identity, locale: target.locale,
              language: target.language, script: target.script,
              direction: target.direction, edition: target.edition,
              prerelease: target.prerelease, title: target.identity,
            ),
            selector: segment,
          )
          symbols["selector"] = LocaleVariants.slug_segment(segment)
          path = render_template(@policy.symbolic_route_template, symbols)
          SymbolicRoute.new(
            identity: target.identity.to_s,
            selector: selector,
            segment: segment.to_s,
            locale: target.locale.to_s,
            edition: target.edition.to_s,
            prerelease: target.prerelease == true,
            path: path,
            target_path: target.path,
          )
        end

        def validate_route_collisions(routes, selectors, diagnostics)
          entries = []
          routes.each { |route| entries << [route.path, "variant #{route.locale}"] }
          selectors.each do |route|
            entries << [route.path, "selector #{route.selector} #{route.locale}"]
          end
          duplicates = entries.group_by(&:first).select { |_, list| list.size > 1 }
          duplicates.keys.sort.each do |path|
            owners = duplicates[path].map(&:last)
            diagnostics << error(
              "variant route path #{path.inspect} is assigned more than once " \
              "(#{owners.join(', ')})",
              code: "mxg:locale/route-collision",
              params: { "path" => path, "owners" => owners },
              remediation: "adjust the routing policy templates to include the variant dimensions",
            )
          end
        end

        def error(message, code:, params: nil, remediation: nil)
          GraphDiagnostic.error(
            message, code: code, params: params, remediation: remediation,
            channel: LocaleVariants::CHANNEL,
          )
        end
      end

      # The trilingual parity policy.
      class ParityPolicy < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :required_locales, :string, collection: true,
                                              default: -> { [] }
        attribute :require_identical_anchors, :boolean, default: true

        key_value do
          map "required_locales", to: :required_locales
          map "require_identical_anchors", to: :require_identical_anchors
        end
      end

      # One shared-identity group of locale variants.
      class ParityGroup < Lutaml::Model::Serializable
        include NextGraph::Config::Originated

        attribute :identity, :string
        attribute :anchor, :string
        attribute :locales, :string, collection: true, default: -> { [] }
        attribute :missing_locales, :string, collection: true,
                                             default: -> { [] }
        attribute :complete, :boolean, default: false
        attribute :node_ids, :string, collection: true, default: -> { [] }

        key_value do
          map "identity", to: :identity
          map "anchor", to: :anchor
          map "locales", to: :locales
          map "missing_locales", to: :missing_locales
          map "complete", to: :complete
          map "node_ids", to: :node_ids
        end
      end

      # The locale parity report.
      class ParityReport
        attr_reader :groups, :diagnostics

        def initialize(groups:, diagnostics:)
          @groups = Array(groups)
          @diagnostics = Array(diagnostics)
        end

        def valid?
          @diagnostics.none?(&:error?)
        end

        def complete?
          @groups.all? { |group| group.complete == true }
        end

        def green?
          valid? && complete?
        end

        def group(identity)
          @groups.find { |item| item.identity.to_s == identity.to_s }
        end

        def to_report
          {
            "schema_version" => SCHEMA_VERSION,
            "groups" => @groups.map(&:to_hash),
            "green" => green?,
            "diagnostics" => GraphDiagnosticReport.diagnostic_reports(@diagnostics),
          }
        end
      end

      # The locale parity evaluator: checks shared identity anchors, trilingual
      # locale coverage and duplicate/anchor collisions.
      class LocaleParityEvaluator
        def self.call(variants: nil, nodes: nil, policy: nil)
          new(variants: variants, nodes: nodes, policy: policy).call
        end

        def initialize(variants: nil, nodes: nil, policy: nil)
          @variants = variants || LocaleVariants.extract(nodes || [])
          @policy = policy || ParityPolicy.new
          if @policy.is_a?(Hash)
            @policy = ParityPolicy.from_hash(stringify(@policy))
          end
        end

        def call
          diagnostics = []
          check_variants(diagnostics)
          check_anchor_collisions(diagnostics)
          groups = build_groups(diagnostics)
          ParityReport.new(groups: groups, diagnostics: diagnostics)
        end

        private

        def stringify(value)
          case value
          when Hash
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = stringify(item)
            end
          when Array
            value.map { |item| stringify(item) }
          else
            value
          end
        end

        def check_variants(diagnostics)
          Array(@variants).each do |variant|
            variant.validation_errors.each do |message|
              diagnostics << error(
                message, code: "mxg:locale/invalid-variant",
                params: { "identity" => variant.identity.to_s,
                          "locale" => variant.locale.to_s,
                          "node_id" => variant.node_id.to_s },
              )
            end
          end
        end

        def check_anchor_collisions(diagnostics)
          owners = {}
          Array(@variants).each do |variant|
            anchor = variant.anchor.to_s
            next if anchor.strip.empty?

            identity = variant.identity.to_s
            owners[anchor] ||= {}
            owners[anchor][identity] = true
          end
          owners.keys.sort.each do |anchor|
            identities = owners[anchor].keys.sort
            next if identities.size < 2

            diagnostics << error(
              "anchor #{anchor.inspect} is shared by different identities " \
              "#{identities.join(', ')}",
              code: "mxg:locale/anchor-collision",
              params: { "anchor" => anchor, "identities" => identities },
            )
          end
        end

        def build_groups(diagnostics)
          required = Array(@policy.required_locales).map(&:to_s)
                          .reject(&:empty?).sort
          groups = Array(@variants).group_by { |variant| variant.identity.to_s }
          groups.keys.sort.map do |identity|
            variants = groups[identity].sort_by do |variant|
              [variant.locale.to_s, variant.script.to_s,
               variant.effective_direction]
            end
            check_duplicate_variants(identity, variants, diagnostics)
            anchors = variants.map { |variant| variant.anchor.to_s }.uniq
            if @policy.require_identical_anchors != false &&
                anchors.size > 1
              diagnostics << error(
                "locale variants of #{identity.inspect} have different anchors " \
                "#{anchors.inspect}",
                code: "mxg:locale/anchor-mismatch",
                params: { "identity" => identity, "anchors" => anchors },
                remediation: "use the same anchor on every locale variant of a shared identity",
              )
            end
            locales = variants.map { |variant| variant.locale.to_s }
                              .reject(&:empty?).uniq.sort
            missing = required - locales
            unless missing.empty?
              diagnostics << error(
                "locale variants of #{identity.inspect} are missing required " \
                "locale(s) #{missing.join(', ')}",
                code: "mxg:locale/parity-missing-locale",
                params: { "identity" => identity,
                          "missing" => missing,
                          "required" => required },
                remediation: "add the missing locale variants on the shared identity",
              )
            end
            ParityGroup.new(
              identity: identity,
              anchor: anchors.first,
              locales: locales,
              missing_locales: missing,
              complete: missing.empty?,
              node_ids: variants.map { |variant| variant.node_id.to_s }
                                 .reject(&:empty?).uniq.sort,
            )
          end
        end

        def check_duplicate_variants(identity, variants, diagnostics)
          seen = {}
          variants.each do |variant|
            key = [variant.locale.to_s, variant.script.to_s,
                   variant.effective_direction]
            if seen.key?(key)
              diagnostics << error(
                "locale variant #{key.first.inspect} is declared more than once " \
                "for identity #{identity.inspect}",
                code: "mxg:locale/duplicate-variant",
                params: { "identity" => identity,
                          "locale" => key.first,
                          "script" => key[1],
                          "direction" => key[2] },
              )
            else
              seen[key] = variant
            end
          end
        end

        def error(message, code:, params: nil, remediation: nil)
          GraphDiagnostic.error(
            message, code: code, params: params, remediation: remediation,
            channel: LocaleVariants::CHANNEL,
          )
        end
      end

      # Extracts LocaleVariant declarations from node contracts (NodeContract
      # / Projection::Node): the shared canonical identity, variant fields
      # (locale, language, script, direction, edition) and anchor.
      class Extractor
        def self.from_nodes(nodes)
          contracts = Array(nodes).map { |node| contract_for(node) }
          contracts.sort_by do |contract|
            [contract.address.to_s, contract.id.to_s]
          end.map { |contract| variant_from_contract(contract) }
            .select { |variant| !variant.locale.to_s.strip.empty? }
        end

        def self.from_entries(entries)
          Array(entries)
            .sort_by do |entry|
              [entry.address.to_s, entry.id.to_s]
            end
            .map { |entry| variant_from_entry(entry) }
            .select { |variant| !variant.locale.to_s.strip.empty? }
        end

        def self.contract_for(node)
          case node
          when NextGraph::NodeContract then node
          when NextGraph::Projection::Node then node.contract
          else
            raise ArgumentError,
                  "locale variant nodes must be NodeContract or " \
                  "Projection::Node instances, got #{node.class}"
          end
        end

        def self.normalize(value)
          case value
          when GraphRecord
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = normalize(item)
            end
          when Hash
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = normalize(item)
            end
          when Array
            value.map { |item| normalize(item) }
          else
            value
          end
        end

        def self.variant_from_contract(contract)
          variant_from_parts(
            node_id: contract.id.to_s,
            address: contract.address.to_s,
            title: contract.title.to_s,
            variants: normalize(contract.variants || {}),
            attributes: normalize(contract.attributes || {}),
          )
        end

        def self.variant_from_entry(entry)
          variant_from_parts(
            node_id: entry.id.to_s,
            address: entry.address.to_s,
            title: entry.title.to_s,
            variants: normalize(entry.variant || {}),
            attributes: normalize(entry.attributes || {}),
          )
        end

        def self.variant_from_parts(node_id:, address:, title:, variants:,
                                    attributes:)
          attrs = attributes
          variants = variants
          locale = variants["locale"].to_s
          locale = attrs["locale"].to_s if locale.empty?
          identity = attrs["identity"].to_s
          identity = attrs["canonical"].to_s if identity.empty?
          identity = address if identity.strip.empty?
          identity = node_id if identity.to_s.strip.empty?
          anchor = attrs["anchor"].to_s
          if anchor.strip.empty? && !address.empty? && address != identity
            anchor = address
          end
          # collection graph nodes without an authored anchor use their node
          # id as the anchor (the document-collection graph's anchor_for
          # semantics)
          anchor = node_id if anchor.strip.empty? && !node_id.to_s.strip.empty?
          raw_direction = variants["direction"].to_s
          raw_direction = attrs["direction"].to_s if raw_direction.empty?
          vertical = attrs["vertical_layout"] == true ||
            variants["vertical_layout"] == true ||
            raw_direction.strip.downcase == "vertical"
          direction = LocaleVariants.normalize_direction(raw_direction)
          language = variants["language"].to_s
          language = attrs["language"].to_s if language.empty?
          language = locale if language.empty?
          script = variants["script"].to_s
          script = attrs["script"].to_s if script.empty?
          edition = variants["edition"].to_s
          edition = attrs["edition"].to_s if edition.empty?
          prerelease = attrs["prerelease"] == true ||
            variants["stage"].to_s == "prerelease"
          profile = attrs["render_profile"].to_s
          profile = attrs["profile"].to_s if profile.empty?
          profile = attrs["presentation_profile"].to_s if profile.empty?
          title = attrs["title"].to_s if title.to_s.empty?
          LocaleVariant.new(
            identity: identity,
            node_id: node_id,
            address: address.empty? ? node_id : address,
            title: title,
            locale: locale,
            language: language,
            script: script,
            direction: direction,
            vertical_layout: vertical,
            edition: edition,
            prerelease: prerelease,
            anchor: anchor,
            profile: profile,
          )
        end
      end

      def self.extract(nodes)
        Extractor.from_nodes(nodes)
      end

      # The derive-stage transform for locale variants: annotates entries
      # with their derived variant route/hreflang/render direction and
      # contributes the OutputModel-level locale_variants derived view
      # (trilingual parity, render capabilities and variant routing).
      class Transform
        include DerivedViewTransform

        NAME = "locale-variant-routing"
        POLICY_KEYS = %w[route_template symbolic_route_template
                         hreflang_field include_script x_default
                         latest_segment prerelease_segment
                         default_locale].freeze
        PARAMETERS = (%w[required_locales require_identical_anchors policy
                         capabilities check_parity check_capabilities
                         route_variants] + POLICY_KEYS).freeze

        def initialize(parameters: {})
          params = stringify(parameters)
          @policy = build_policy(params)
          @parity_policy = ParityPolicy.new(
            required_locales: parse_required_locales(params["required_locales"]),
            require_identical_anchors: parse_bool(
              params["require_identical_anchors"], default: true,
            ),
          )
          @capabilities = build_capabilities(params["capabilities"])
          @check_parity = parse_bool(params["check_parity"], default: true)
          @check_capabilities = parse_bool(
            params["check_capabilities"],
            default: !@capabilities.nil?,
          )
          @route_variants = parse_bool(params["route_variants"], default: true)
        end

        def apply(entries, _context)
          entries = Array(entries)
          @last_entries = entries
          return entries unless @route_variants

          routes = VariantRouter.call(
            variants: Extractor.from_entries(entries), policy: @policy,
          ).routes
          route_map = routes.each_with_object({}) do |route, map|
            map[route_key(route.identity, route.locale, route.script,
                          route.direction, route.edition,
                          route.prerelease)] = route
          end
          entries.each do |entry|
            variant = Extractor.variant_from_entry(entry)
            route = route_map[route_key(
              variant.identity, variant.locale, variant.script,
              variant.effective_direction, variant.edition,
              variant.prerelease,
            )]
            next unless route

            entry.set_derived("variant_route", route.to_hash)
            entry.set_derived("hreflang", route.hreflang)
            entry.set_derived("alternates", route.alternates.map(&:to_hash))
            entry.set_derived("html_dir", variant.html_dir)
            entry.set_derived("writing_mode", variant.writing_mode)
          end
          entries
        end

        # The OutputModel-level locale variant view: parity, capabilities and
        # routing, computed from the selection entries (or graph nodes when
        # there are no entries).
        def derived_view(entries, context)
          entries = Array(entries)
          entries = Array(@last_entries) if entries.empty? && @last_entries
          variants = if entries.empty?
                       Array(context&.nodes).empty? ? [] : Extractor.from_nodes(context.nodes)
                     else
                       Extractor.from_entries(entries)
                     end
          diagnostics = []

          parity_report = nil
          if @check_parity
            parity = LocaleParityEvaluator.call(
              variants: variants, policy: @parity_policy,
            )
            diagnostics.concat(parity.diagnostics)
            parity_report = {
              "groups" => parity.groups.map(&:to_hash),
              "green" => parity.green?,
            }
          end

          capability_report = nil
          if @check_capabilities && @capabilities
            capability = CapabilityChecker.call(
              variants: variants, capabilities: @capabilities,
            )
            diagnostics.concat(capability.diagnostics)
            capability_report = {
              "checks" => capability.checks.map(&:to_hash),
              "valid" => capability.valid?,
            }
          end

          routing_report = nil
          if @route_variants
            routing = VariantRouter.call(variants: variants, policy: @policy)
            diagnostics.concat(routing.diagnostics)
            routing_report = {
              "policy" => @policy.to_hash,
              "routes" => routing.routes.map(&:to_hash),
              "selectors" => routing.selectors.map(&:to_hash),
              "valid" => routing.valid?,
            }
          end

          DerivedViewResult.new(
            kind: "locale_variants",
            report: {
              "parity" => parity_report,
              "capabilities" => capability_report,
              "routing" => routing_report,
            }.compact,
            diagnostics: diagnostics,
          )
        end

        private

        def stringify(value)
          case value
          when GraphRecord
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = stringify(item)
            end
          when Hash
            value.each_with_object({}) do |(key, item), map|
              map[key.to_s] = stringify(item)
            end
          when Array
            value.map { |item| stringify(item) }
          else
            value
          end
        end

        def build_policy(params)
          policy_hash = {}
          policy_value = params["policy"]
          if policy_value.is_a?(Hash)
            policy_hash.merge!(stringify(policy_value))
          end
          POLICY_KEYS.each do |key|
            next unless params.key?(key) && !params[key].nil?

            policy_hash[key] = params[key]
          end
          RoutingPolicy.from_hash(stringify(policy_hash))
        end

        def parse_required_locales(value)
          list = case value
                 when Array then value
                 when String then value.split(/[,\s]+/)
                 else []
                 end
          list.map(&:to_s).map(&:strip).reject(&:empty?)
        end

        def parse_bool(value, default:)
          return default if value.nil?
          return value if value == true || value == false

          text = value.to_s.strip.downcase
          return true if %w[true yes 1].include?(text)
          return false if %w[false no 0].include?(text)

          default
        end

        def build_capabilities(value)
          return nil if value.nil?
          return value if value.is_a?(RenderCapabilities) ||
            value.is_a?(RenderCapability)

          case value
          when Array
            RenderCapabilities.from_hash("profiles" => stringify(value))
          when Hash
            hash = stringify(value)
            if hash.key?("profiles")
              RenderCapabilities.from_hash(hash)
            elsif hash.key?("profile")
              RenderCapabilities.from_hash("profiles" => [hash])
            else
              RenderCapabilities.from_hash(hash)
            end
          when String
            raise ArgumentError,
                  "capabilities must be a list or map of render profiles"
          end
        end

        def route_key(identity, locale, script, direction, edition,
                      prerelease)
          [identity.to_s, locale.to_s, script.to_s, direction.to_s,
           edition.to_s, prerelease == true ? "1" : "0"]
        end
      end
    end
  end
end
