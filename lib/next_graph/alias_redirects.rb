# frozen_string_literal: true

module NextGraph
  # Redirects derived from collection-graph node identity aliases (#23):
  # every alias of a routed node becomes a sibling route in the canonical
  # route's directory (or the alias path itself when it is root-absolute)
  # that redirects (301) to the canonical route. Sources that collide with
  # any site route, a configured redirect or another node's alias are
  # skipped; aliases of nodes the site outputs do not route derive nothing.
  #
  # The derived redirects are merged into the rendering configuration's site
  # block before the site pipeline builds the SiteModel, so the SiteModel,
  # the SPA bundle redirect map and the route alias lists all carry them.
  class AliasRedirects
    REDIRECT_STATUS = 301
    REDIRECT_REASON = "alias"

    attr_reader :graph, :configuration

    def initialize(graph:, configuration:)
      @graph = graph
      @configuration = configuration
    end

    # the derived redirects (not yet applied to the configuration)
    def redirects
      @redirects ||= build_redirects
    end

    # merge the derived redirects into the configuration's site block
    # (creating the site block when the configuration has none)
    def apply!
      derived = redirects
      return self if derived.empty?

      settings = configuration.site ||
        Metanorma::Document::Collection::SiteSettings.new
      existing = Array(settings.redirects)
      known = existing.map { |item| normalize(item.from.to_s) }
      merged = existing.dup
      derived.each do |item|
        next if known.include?(normalize(item.from.to_s))

        merged << item
        known << normalize(item.from.to_s)
      end
      settings.redirects = merged
      configuration.site = settings if configuration.site.nil?
      self
    end

    private

    def build_redirects
      routes = site_routes
      return [] if routes.empty?

      route_paths = routes.values.map { |path| normalize(path) }
      configured = Array(configuration.site&.redirects).map do |item|
        normalize(item.from.to_s)
      end
      claimed = {}
      routes.each_with_object([]) do |(entry_id, path), result|
        node = node_by_id(entry_id)
        next unless node

        canonical = normalize(path)
        Array(node.aliases).map { |value| value.to_s.strip }
                           .reject(&:empty?).each do |alias_value|
          from = alias_path(canonical, alias_value)
          next if from.empty? || from == canonical
          next if route_paths.include?(from) || configured.include?(from)

          owner = claimed[from]
          next if owner && owner != canonical

          claimed[from] = canonical
          result << redirect_class.new(
            from: from, to: canonical, status: REDIRECT_STATUS,
            reason: REDIRECT_REASON
          )
        end
      end
    end

    def redirect_class
      Metanorma::Document::Collection::Redirect
    end

    # the routes of the site outputs (site-spa, site-static): node id =>
    # route path, computed through the SiteModel builder's route index
    def site_routes
      return {} unless defined?(Metanorma::Document::SiteModel::Builder)

      routes = {}
      Array(configuration.outputs).each do |output|
        next unless output.kind.to_s.start_with?("site-")

        view = configuration.view(output.view)
        layout = configuration.layout(output.layout)
        next if view.nil? || layout.nil?

        index = Metanorma::Document::SiteModel::Builder.route_index(
          graph: graph, view: view, layout: layout,
          site: configuration.site,
          collection: configuration.collection,
          edition: configuration.edition,
        )
        index.each { |id, path| routes[id.to_s] ||= path.to_s }
      end
      routes
    end

    def node_by_id(entry_id)
      @nodes_by_id ||= Array(graph.nodes).each_with_object({}) do |node, map|
        map[node.id.to_s] = node
      end
      @nodes_by_id[entry_id.to_s]
    end

    # the alias route path in the canonical route's directory, keeping the
    # canonical route's extension/directory style; a root-absolute alias is
    # used as declared
    def alias_path(route, alias_value)
      value = alias_value.to_s.strip
      return "" if value.empty?
      return normalize(value) if value.start_with?("/")

      slug = Metanorma::Document::Collection::Graph.slug(value)
      return "" if slug.empty?

      path = normalize(route)
      if path.end_with?("/")
        dir = path.sub(%r{[^/]+/\z}, "")
        dir = "/" if dir.empty?
        "#{dir}#{slug}/"
      elsif (extension = File.extname(path)) != ""
        "#{path.delete_suffix(File.basename(path))}#{slug}#{extension}"
      else
        "#{path.delete_suffix(File.basename(path))}#{slug}"
      end
    end

    def normalize(path)
      value = path.to_s.strip
      return "" if value.empty?
      value.start_with?("/") ? value : "/#{value}"
    end
  end
end
