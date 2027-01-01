# frozen_string_literal: true

require "json"
require "psych"
require "date"
require "digest"
require "fileutils"

module NextGraph
  # The cross-artifact parity harness (#19): checks that outputs sharing a
  # view (site SPA, site static, PDF) carry the same view entries and
  # routes, that every internal address/link resolves (anchor ↔ route ↔
  # anchor), and that the emitted sites are complete (search index,
  # redirects, sitemap/robots, structured metadata, accessibility basics).
  #
  # Violations are typed diagnostics (mxg:parity/*, mxg:site/*, mxg:a11y/*)
  # that can gate the build (`mxg build --parity`, `mxg parity CONFIG`).
  class GraphParity
    COLLECTION_KINDS = %w[site-spa site-static pdf].freeze

    # Layout strategies whose PDF emission is one route for the composed
    # publication rather than the per-entry routes of its view.
    ENVELOPE_LAYOUT_STRATEGIES = %w[single-publication grouped].freeze

    SKIP_LINK_SCHEMES = %w[http:// https:// mailto: tel: javascript: data:].freeze

    Emission = Struct.new(:output_id, :collection_output, :kind, :view,
                          :layout, :destination, :root, :routes, :entries,
                          :base_url, keyword_init: true)

    attr_reader :resolver, :workspace, :store, :artifacts

    def initialize(resolver:, workspace:, store: nil, artifacts: nil)
      @resolver = resolver
      @workspace = workspace
      @store = store
      @artifacts = artifacts
      @diagnostics = []
    end

    def diagnostics
      @diagnostics = []
      config = collection_configuration
      emissions = build_emissions(config)
      audit_view_parity(emissions)
      audit_emission_links(emissions)
      audit_pdf_coverage(emissions)
      audit_site_outputs(emissions, config)
      audit_pdf_outputs(emissions)
      @diagnostics
    end

    private

    def error(message, code:, origin: nil, params: nil, remediation: nil)
      @diagnostics << GraphDiagnostic.error(
        message, code: code, origin: origin, params: params,
        remediation: remediation, channel: "parity",
      )
    end

    def warning(message, code:, origin: nil, params: nil, remediation: nil)
      @diagnostics << GraphDiagnostic.warning(
        message, code: code, origin: origin, params: params,
        remediation: remediation, channel: "parity",
      )
    end

    # --- configuration ---------------------------------------------------

    # the first rendering configuration data source (file:yaml with
    # outputs/views) composed into the graph
    def collection_configuration
      @collection_configuration ||= begin
        found = nil
        @resolver.inputs.each do |input|
          next unless input.kind.to_s == "file:yaml"
          next unless input.file

          path = @workspace.resolve_data_path(input.file, input.base_dir,
                                              input.config_dir)
          next unless File.file?(path)

          data = load_yaml(path)
          next unless data.is_a?(Hash) && data["outputs"].is_a?(Array) &&
                      data["views"].is_a?(Array)

          found = { path: path, data: data }
          break
        end
        found
      end
    end

    def load_yaml(path)
      Psych.safe_load(File.read(path), permitted_classes: [Date, Time],
                      aliases: false)
    rescue Psych::Exception, SystemCallError
      nil
    end

    def runner_outputs_by_kind
      @runner_outputs_by_kind ||= @resolver.outputs.each_with_object({}) do |output, map|
        model_ref = output.required_targets.first
        target = model_ref && @resolver.target(model_ref)
        kind = emission_kind_for(target&.kind.to_s)
        next unless kind

        (map[kind] ||= []) << output
      end
    end

    # the collection output kind of a graph model kind (from the artifact
    # kind registry)
    def emission_kind_for(model_kind)
      artifact_kind = ArtifactKinds.lookup_by_model_kind(model_kind)
      return nil unless artifact_kind && COLLECTION_KINDS.include?(artifact_kind.name)

      artifact_kind.name
    end

    def artifacts_by_output
      @artifacts_by_output ||= Array(@artifacts).each_with_object({}) do |artifact, map|
        map[artifact.id] = artifact
      end
    end

    def sidecar_emission_path(output_id)
      File.join(@workspace.work, "collection", "emissions", "#{output_id}.json")
    end

    def build_emissions(config)
      config_outputs = config ? Array(config[:data]["outputs"]) : []
      emissions = []
      config_outputs.each do |config_output|
        kind = config_output["kind"].to_s
        next unless COLLECTION_KINDS.include?(kind)

        runner_output = match_runner_output(kind, config_output)
        next unless runner_output

        emission = emission_for(runner_output, config_output, config, kind)
        emissions << emission if emission
      end
      emissions
    end

    def match_runner_output(kind, config_output)
      candidates = runner_outputs_by_kind[kind] || []
      return nil if candidates.empty?
      return candidates.first if candidates.size == 1

      artifact = Array(@artifacts).find do |item|
        item.model.emission &&
          item.model.emission["output"].to_s == config_output["name"].to_s
      end
      return artifact.output if artifact

      candidates.find do |output|
        output.args["destination"].to_s == config_output["destination"].to_s
      end || candidates.first
    end

    def emission_for(runner_output, config_output, config, kind)
      record = emission_record_for(runner_output)
      record ||= probe_emission_record(runner_output, kind, config)
      return nil unless record

      destination = config_output["destination"].to_s
      destination = runner_output.args["destination"].to_s if destination.empty?
      root = artifact_root(runner_output, destination)
      Emission.new(
        output_id: runner_output.id.to_s,
        collection_output: config_output["name"].to_s,
        kind: kind,
        view: record["view"].to_s.empty? ? config_output["view"].to_s : record["view"].to_s,
        layout: record["layout"].to_s.empty? ? config_output["layout"].to_s : record["layout"].to_s,
        destination: destination,
        root: root,
        routes: Array(record["routes"]),
        entries: Array(record["entries"]),
        base_url: site_base_url(config),
      )
    end

    def artifact_root(runner_output, destination)
      artifact = artifacts_by_output[runner_output.id]
      return artifact.root if artifact

      @workspace.destination(destination)
    end

    def emission_record_for(runner_output)
      if @store
        runner_output.input.each do |_port, value|
          Array(value).each do |ref|
            model = @store[ref.to_s]
            next unless model && model.emission

            return GraphCanonical.value(model.emission)
          end
        end
      end

      path = sidecar_emission_path(runner_output.id)
      return nil unless File.file?(path)

      JSON.parse(File.read(path))
    rescue JSON::ParserError, SystemCallError
      nil
    end

    # read an emission summary off the emitted site artifacts when no
    # build emission was recorded (mxg parity after a build)
    def probe_emission_record(runner_output, kind, config)
      destination = runner_output.args["destination"].to_s
      root = @workspace.destination(destination)
      return nil unless File.directory?(root)

      case kind
      when "site-spa" then probe_spa_record(root)
      when "site-static" then probe_static_record(root, site_base_url(config))
      else nil
      end
    end

    def probe_spa_record(root)
      path = File.join(root, "site-bundle.json")
      return nil unless File.file?(path)

      bundle = JSON.parse(File.read(path))
      routes = Array(bundle["routes"])
      entries = spa_chunk_entries(root, routes)
      {
        "view" => bundle["view_name"].to_s,
        "layout" => bundle["layout_name"].to_s,
        "routes" => routes.map do |route|
          {
            "path" => route["path"].to_s,
            "file_path" => route["file_path"].to_s,
            "title" => route["title"].to_s,
            "kind" => route["kind"].to_s,
            "entry_ids" => Array(route["entry_ids"]),
          }
        end,
        "entries" => entries,
      }
    rescue JSON::ParserError, SystemCallError
      nil
    end

    def spa_chunk_entries(root, routes)
      entries = []
      Array(routes).each do |route|
        chunk = route["data_chunk"].to_s
        next if chunk.empty?

        path = File.join(root, chunk)
        next unless File.file?(path)

        data = JSON.parse(File.read(path))
        Array(data["entries"]).each do |entry|
          entries << {
            "id" => entry["id"].to_s,
            "route" => entry["route"].to_s,
            "node_type" => entry["node_type"].to_s,
            "title" => entry["title"].to_s,
            "anchor" => entry["anchor"].to_s,
            "address" => entry["address"].to_s,
            "links" => Array(entry["links"]).map do |link|
              {
                "type" => link["type"].to_s,
                "target" => link["target"].to_s,
                "route" => link["route"].to_s,
              }
            end,
          }
        end
      end
      entries
    rescue JSON::ParserError, SystemCallError
      []
    end

    def probe_static_record(root, base_url)
      routes = static_sitemap_routes(root, base_url)
      return nil if routes.nil?

      { "routes" => routes.map { |path| { "path" => path, "file_path" => path } }, "entries" => [] }
    end

    def site_base_url(config)
      config && config[:data]["site"].is_a?(Hash) ? config[:data]["site"]["base_url"].to_s : ""
    end

    # --- view parity -----------------------------------------------------

    # An envelope PDF (single-publication / grouped layout) has one route
    # for the composed edition, not the per-entry routes of the view: its
    # entries are audited against the site entries by audit_pdf_coverage
    # and its files by audit_pdf_outputs, so it is not route-compared with
    # the site emissions that share the view.
    def audit_view_parity(emissions)
      comparable = emissions.reject { |emission| envelope_emission?(emission) }
      comparable.group_by(&:view).each do |view, group|
        next if view.to_s.empty? || group.size < 2

        baseline = group.first
        group[1..].each do |other|
          compare_routes(view, baseline, other)
          compare_entries(view, baseline, other)
        end
      end
    end

    def envelope_emission?(emission)
      return false unless emission.kind == "pdf"

      ENVELOPE_LAYOUT_STRATEGIES.include?(layout_strategy(emission))
    end

    def layout_strategy(emission)
      config = collection_configuration
      layouts = Array(config && config[:data]["layouts"])
      layout = layouts.find { |item| item["name"].to_s == emission.layout.to_s }
      layout ? layout["strategy"].to_s : ""
    end

    def compare_routes(view, left, right)
      left_routes = route_map(left)
      right_routes = route_map(right)
      missing_left = right_routes.keys - left_routes.keys
      missing_right = left_routes.keys - right_routes.keys
      return if missing_left.empty? && missing_right.empty?

      missing_left.each do |path|
        route = right_routes[path]
        other = left_routes.values.find do |candidate|
          !candidate["title"].to_s.empty? &&
            candidate["title"] == route["title"] &&
            candidate["kind"] == route["kind"]
        end
        if other
          error(
            "renamed route for view #{view.inspect}: #{left.output_id} has " \
            "#{other_path(other)} (#{other['title']}), #{right.output_id} has " \
            "#{path} (#{route['title']})",
            code: "mxg:parity/renamed-route",
            params: {
              "view" => view, "left" => left.output_id,
              "right" => right.output_id,
              "left_route" => other_path(other), "right_route" => path,
              "title" => route["title"].to_s,
            },
          )
        else
          error(
            "route #{path} (#{route['title']}) is present in #{right.output_id} " \
            "but missing from #{left.output_id} for view #{view.inspect}",
            code: "mxg:parity/missing-route",
            params: {
              "view" => view, "left" => left.output_id,
              "right" => right.output_id, "route" => path,
              "title" => route["title"].to_s,
            },
          )
        end
      end
      missing_right.each do |path|
        route = left_routes[path]
        other = right_routes.values.find do |candidate|
          !candidate["title"].to_s.empty? &&
            candidate["title"] == route["title"] &&
            candidate["kind"] == route["kind"]
        end
        next if other

        error(
          "route #{path} (#{route['title']}) is present in #{left.output_id} " \
          "but missing from #{right.output_id} for view #{view.inspect}",
          code: "mxg:parity/missing-route",
          params: {
            "view" => view, "left" => left.output_id,
            "right" => right.output_id, "route" => path,
            "title" => route["title"].to_s,
          },
        )
      end
    end

    def compare_entries(view, left, right)
      return if left.entries.empty? || right.entries.empty?

      left_entries = entry_map(left)
      right_entries = entry_map(right)
      (right_entries.keys - left_entries.keys).each do |id|
        entry = right_entries[id]
        error(
          "view entry #{id.inspect} is present in #{right.output_id} " \
          "(#{normalize_route(entry['route'])}) but missing from " \
          "#{left.output_id} for view #{view.inspect}",
          code: "mxg:parity/missing-entry",
          params: {
            "view" => view, "entry" => id, "left" => left.output_id,
            "right" => right.output_id,
            "route" => entry["route"].to_s,
          },
        )
      end
      (left_entries.keys - right_entries.keys).each do |id|
        entry = left_entries[id]
        error(
          "view entry #{id.inspect} is present in #{left.output_id} " \
          "(#{normalize_route(entry['route'])}) but missing from " \
          "#{right.output_id} for view #{view.inspect}",
          code: "mxg:parity/missing-entry",
          params: {
            "view" => view, "entry" => id, "left" => left.output_id,
            "right" => right.output_id,
            "route" => entry["route"].to_s,
          },
        )
      end
      (left_entries.keys & right_entries.keys).each do |id|
        left_route = normalize_route(left_entries[id]["route"])
        right_route = normalize_route(right_entries[id]["route"])
        next if left_route == right_route

        error(
          "view entry #{id.inspect} has a different route: " \
          "#{left.output_id} has #{left_route.inspect}, " \
          "#{right.output_id} has #{right_route.inspect}",
          code: "mxg:parity/renamed-entry",
          params: {
            "view" => view, "entry" => id, "left" => left.output_id,
            "right" => right.output_id,
            "left_route" => left_route, "right_route" => right_route,
          },
        )
      end
    end

    def route_map(emission)
      emission.routes.each_with_object({}) do |route, map|
        path = normalized_route_of(route)
        next if path.empty?

        map[path] = route
      end
    end

    def entry_map(emission)
      emission.entries.each_with_object({}) do |entry, map|
        id = entry["id"].to_s
        map[id] = entry unless id.empty?
      end
    end

    def normalized_route_of(route)
      file_path = route["file_path"].to_s
      return normalize_route(file_path) unless file_path.empty?

      normalize_route(route["path"])
    end

    def other_path(route)
      normalized_route_of(route)
    end

    # --- links / addresses -----------------------------------------------

    def audit_emission_links(emissions)
      all_entries = {}
      all_routes = {}
      emissions.each do |emission|
        emission.entries.each { |entry| all_entries[entry["id"].to_s] = emission }
        route_map(emission).each_key { |path| all_routes[path] = emission }
      end
      emissions.each do |emission|
        routes = route_map(emission)
        emission.entries.each do |entry|
          route = normalize_route(entry["route"])
          if !entry["route"].to_s.empty? && !routes.key?(route)
            error(
              "view entry #{entry['id'].inspect} in #{emission.output_id} " \
              "targets unknown route #{entry['route'].inspect}",
              code: "mxg:parity/unresolved-route",
              params: {
                "output" => emission.output_id, "entry" => entry["id"].to_s,
                "route" => entry["route"].to_s,
              },
            )
          end
          Array(entry["links"]).each do |link|
            link_route = link["route"].to_s
            if !link_route.empty?
              target_route = normalize_route(link_route)
              next if routes.key?(target_route) || all_routes.key?(target_route)

              error(
                "link from #{entry['id'].inspect} (#{emission.output_id}) to " \
                "#{link['target'].inspect} targets unknown route #{link_route.inspect}",
                code: "mxg:parity/unresolved-link",
                params: {
                  "output" => emission.output_id, "from" => entry["id"].to_s,
                  "target" => link["target"].to_s, "route" => link_route,
                },
              )
            end
          end
        end
      end
    end

    # every leaf entry of a PDF emission must be present in the site view's
    # entries (same node identity across emissions)
    def audit_pdf_coverage(emissions)
      site_emissions = emissions.select { |emission| %w[site-spa site-static].include?(emission.kind) }
      pdf_emissions = emissions.select { |emission| emission.kind == "pdf" }
      return if site_emissions.empty? || pdf_emissions.empty?

      site_entries = site_emissions.flat_map(&:entries).each_with_object({}) do |entry, map|
        map[entry["id"].to_s] = entry
        map[entry["anchor"].to_s] = entry unless entry["anchor"].to_s.empty?
      end
      pdf_emissions.each do |pdf|
        pdf.entries.each do |entry|
          id = entry["id"].to_s
          anchor = entry["anchor"].to_s
          next if site_entries.key?(id)
          next if !anchor.empty? && site_entries.key?(anchor)

          error(
            "PDF view entry #{id.inspect} (#{entry['title']}) is missing " \
            "from the site entries",
            code: "mxg:parity/missing-entry",
            params: {
              "view" => pdf.view, "entry" => id, "left" => pdf.output_id,
              "right" => site_emissions.first.output_id,
              "title" => entry["title"].to_s,
            },
          )
        end
      end
    end

    # --- site output audit -----------------------------------------------

    def audit_site_outputs(emissions, config)
      emissions.each do |emission|
        next unless %w[site-spa site-static].include?(emission.kind)
        next unless File.directory?(emission.root)

        if emission.kind == "site-spa"
          audit_spa_output(emission, config)
        else
          audit_static_output(emission, config)
        end
      end
    end

    def audit_spa_output(emission, config)
      root = emission.root
      bundle_path = File.join(root, "site-bundle.json")
      unless File.file?(bundle_path)
        error("SPA output #{emission.output_id}: missing site-bundle.json under #{root}",
              code: "mxg:site/missing-file",
              params: { "output" => emission.output_id, "file" => "site-bundle.json" })
        return
      end

      bundle = JSON.parse(File.read(bundle_path))
      files = %w[index.html 404.html sitemap.xml robots.txt _redirects]
      files.each do |name|
        next if File.file?(File.join(root, name))

        error("SPA output #{emission.output_id}: missing #{name}",
              code: "mxg:site/missing-file",
              params: { "output" => emission.output_id, "file" => name })
      end

      routes = Array(bundle["routes"])
      route_paths = routes.map { |route| spa_route_path(route) }
      duplicates = route_paths.tally.select { |_, count| count > 1 }.keys
      duplicates.each do |path|
        error("SPA output #{emission.output_id}: duplicate route #{path.inspect}",
              code: "mxg:parity/duplicate-route",
              params: { "output" => emission.output_id, "route" => path })
      end
      spa_chunks = {}
      routes.each do |route|
        chunk = route["data_chunk"].to_s
        next if chunk.empty?
        chunk_path = File.join(root, chunk)
        unless File.file?(chunk_path)
          error("SPA output #{emission.output_id}: route #{route['path']} " \
                "references missing data chunk #{chunk}",
                code: "mxg:site/missing-file",
                params: {
                  "output" => emission.output_id,
                  "route" => route["path"].to_s, "file" => chunk,
                })
          next
        end
        begin
          data = JSON.parse(File.read(chunk_path))
        rescue JSON::ParserError => e
          error("SPA output #{emission.output_id}: invalid data chunk #{chunk}: #{e.message}",
                code: "mxg:site/invalid-output",
                params: { "output" => emission.output_id, "file" => chunk })
          next
        end
        spa_chunks[spa_route_path(route)] = {
          route: route, chunk: chunk, entries: Array(data["entries"]),
        }
      end
      audit_spa_view_entries(emission.output_id, bundle, routes, route_paths,
                             spa_chunks)
      audit_spa_chunks(emission.output_id, root, route_paths, spa_chunks)
      audit_bundle_assets(emission.output_id, root, bundle)

      audit_search_index(emission.output_id, Array(bundle.dig("search", "documents")),
                         route_paths)
      audit_sitemap(emission.output_id, root, route_paths, emission.base_url)
      audit_redirects(emission.output_id, Array(bundle["redirects"]), route_paths)
      audit_start_route(emission.output_id, bundle, route_paths)
      audit_variant_index(emission.output_id, bundle, route_paths, config)
      shell = File.join(root, "index.html")
      if File.file?(shell)
        audit_spa_shell(emission.output_id, shell,
                        base_url: emission.base_url)
      end
    rescue JSON::ParserError => e
      error("SPA output #{emission.output_id}: invalid site-bundle.json: #{e.message}",
            code: "mxg:site/invalid-output",
            params: { "output" => emission.output_id })
    end

    def audit_static_output(emission, config)
      root = emission.root
      base_url = emission.base_url.to_s
      files = %w[sitemap.xml robots.txt 404.html index.html assets/search-index.json]
      files.each do |name|
        next if File.file?(File.join(root, name))

        error("static output #{emission.output_id}: missing #{name}",
              code: "mxg:site/missing-file",
              params: { "output" => emission.output_id, "file" => name })
      end

      route_paths = static_sitemap_routes(root, base_url)
      if route_paths.nil?
        error("static output #{emission.output_id}: missing or invalid sitemap.xml",
              code: "mxg:site/missing-file",
              params: { "output" => emission.output_id, "file" => "sitemap.xml" })
        return
      end
      route_paths.each do |path|
        next if File.file?(File.join(root, path))

        error("static output #{emission.output_id}: route #{path} has no page file",
              code: "mxg:parity/missing-route-file",
              params: { "output" => emission.output_id, "route" => path })
      end

      search_path = File.join(root, "assets", "search-index.json")
      if File.file?(search_path)
        begin
          search = JSON.parse(File.read(search_path))
          docs = Array(search["documents"])
          audit_search_index(emission.output_id, docs, route_paths)
        rescue JSON::ParserError => e
          error("static output #{emission.output_id}: invalid search-index.json: #{e.message}",
                code: "mxg:site/invalid-output",
                params: { "output" => emission.output_id })
        end
      end

      audit_static_pages(emission.output_id, root, route_paths, base_url)
    end

    def static_sitemap_routes(root, base_url)
      path = File.join(root, "sitemap.xml")
      return nil unless File.file?(path)

      xml = File.read(path)
      locs = xml.scan(%r{<loc>([^<]+)</loc>}).flatten
      return nil if locs.empty?

      locs.map { |loc| route_from_url(loc, base_url) }
    end

    def route_from_url(url, base_url)
      value = url.to_s.strip
      base = base_url.to_s.sub(%r{/+\z}, "")
      if !base.empty? && value.start_with?(base)
        value = value.delete_prefix(base)
      else
        value = value.sub(%r{\Ahttps?://[^/]+}, "")
      end
      normalize_route(value)
    end

    def audit_search_index(output_id, documents, route_paths)
      indexed = documents.map { |doc| normalize_route(doc["route"]) }
      missing = route_paths.reject { |path| path == "index.html" || path == "404.html" || indexed.include?(path) }
      return if missing.empty?

      error(
        "search index of #{output_id} covers #{indexed.size} routes but " \
        "misses #{missing.size}: #{missing.first(5).join(', ')}",
        code: "mxg:site/search-index-incomplete",
        params: { "output" => output_id, "missing" => missing },
      )
    end

    def audit_sitemap(output_id, root, route_paths, base_url)
      path = File.join(root, "sitemap.xml")
      return unless File.file?(path)

      xml = File.read(path)
      locs = xml.scan(%r{<loc>([^<]+)</loc>}).flatten
      return if locs.empty?

      sitemap_routes = locs.map { |loc| route_from_url(loc, base_url) }
      missing = route_paths - sitemap_routes
      extra = sitemap_routes - route_paths
      return if missing.empty? && extra.empty?

      error(
        "sitemap of #{output_id} disagrees with the bundle routes: " \
        "missing #{missing.first(5).inspect}, extra #{extra.first(5).inspect}",
        code: "mxg:site/sitemap-mismatch",
        params: {
          "output" => output_id, "missing" => missing, "extra" => extra,
        },
      )
    end

    def audit_redirects(output_id, redirects, route_paths)
      redirects.each do |redirect|
        from = normalize_route(redirect["from"])
        to = normalize_route(redirect["to"])
        next if route_paths.include?(to) || redirects.any? { |item| normalize_route(item["from"]) == to }

        error(
          "redirect #{from.inspect} -> #{to.inspect} in #{output_id} " \
          "targets an unknown route",
          code: "mxg:site/unresolved-redirect",
          params: { "output" => output_id, "from" => from, "to" => to },
        )
      end
    end

    def audit_start_route(output_id, bundle, route_paths)
      metadata = bundle["metadata"]
      start_route = metadata.is_a?(Hash) ? metadata["start_route"].to_s : ""
      return if start_route.empty?
      return if route_paths.include?(normalize_route(start_route))

      error("SPA output #{output_id}: start_route #{start_route.inspect} is not a known route",
            code: "mxg:site/unresolved-start-route",
            params: { "output" => output_id, "start_route" => start_route })
    end

    # variant routing: every variant value route resolves, and when several
    # editions exist the symbolic latest/prerelease routes exist (routing
    # policy latest_segment / prerelease_segment)
    def audit_variant_index(output_id, bundle, route_paths, config)
      unless bundle.key?("variants")
        error("SPA output #{output_id}: site-bundle.json carries no variant index",
              code: "mxg:site/missing-variants",
              params: { "output" => output_id })
        return
      end

      variants = Array(bundle["variants"])
      variants.each do |variant|
        Array(variant["values"]).each do |value|
          route = value["route"].to_s
          next if route.empty? || route_paths.include?(normalize_route(route))

          error("SPA output #{output_id}: variant #{variant['name']}=#{value['value']} " \
                "targets unknown route #{route.inspect}",
                code: "mxg:site/unresolved-variant-route",
                params: {
                  "output" => output_id, "variant" => variant["name"].to_s,
                  "value" => value["value"].to_s, "route" => route,
                })
        end
      end

      editions = variants.find { |variant| variant["name"].to_s == "edition" }
      values = editions ? Array(editions["values"]) : []
      return if values.size < 2

      policy = routing_policy(config)
      latest = policy["latest_segment"].to_s
      latest = "latest" if latest.empty?
      prerelease = policy["prerelease_segment"].to_s
      prerelease = "latest-prerelease" if prerelease.empty?
      unless segment_route?(route_paths, latest) ||
             Array(bundle["redirects"]).any? { |item| normalize_route(item["from"]).split("/").include?(latest) }
        error("SPA output #{output_id}: #{values.size} editions but no symbolic " \
              "#{latest.inspect} route",
              code: "mxg:site/variant-routing",
              params: {
                "output" => output_id, "segment" => latest,
                "editions" => values.map { |value| value["value"].to_s },
              },
              remediation: "emit the latest route alias from the routing policy")
      end
      return unless values.any? { |value| value["prerelease"] == true }
      return if segment_route?(route_paths, prerelease)

      error("SPA output #{output_id}: prerelease edition but no symbolic " \
            "#{prerelease.inspect} route",
            code: "mxg:site/variant-routing",
            params: { "output" => output_id, "segment" => prerelease })
    end

    def segment_route?(route_paths, segment)
      route_paths.any? { |path| path.split("/").include?(segment) }
    end

    def routing_policy(config)
      return {} unless config && config[:data]["site"].is_a?(Hash)

      policy = config[:data]["site"]["routing_policy"]
      policy.is_a?(Hash) ? policy : {}
    end


    # the SPA shell is the client-side runtime page: doctype, language,
    # title, skip link, metadata and image alt basics (the rendered route
    # content is the model's own HTML, checked on the static serialization)
    def audit_spa_shell(output_id, path, base_url: nil)
      html = File.read(path)
      checks = [
        [/\A\s*<!DOCTYPE html>/i, "mxg:a11y/doctype", "missing HTML doctype"],
        [/<html\b[^>]*\blang="[^"]+"/i, "mxg:a11y/missing-language",
         "html element has no lang attribute"],
        [/<title>[^<]+<\/title>/i, "mxg:a11y/missing-title", "missing title"],
        [/href="#main-content"/, "mxg:a11y/missing-skip-link",
         "missing skip link to #main-content"],
      ]
      checks.each do |regex, code, message|
        next if html.match?(regex)

        error("index.html in #{output_id}: #{message}", code: code,
              params: { "output" => output_id, "page" => "index.html" })
      end
      missing_alt = html.scan(/<img\b[^>]*>/i).reject { |tag| tag.match?(/\balt=/i) }
      unless missing_alt.empty?
        warning("index.html in #{output_id}: #{missing_alt.size} image(s) without alt text",
                code: "mxg:a11y/image-alt",
                params: { "output" => output_id, "page" => "index.html",
                          "count" => missing_alt.size })
      end
      audit_page_metadata(output_id, "index.html", html,
                          route_path: "index.html", base_url: base_url.to_s)
    end

    # --- static page links and accessibility -----------------------------

    def audit_static_pages(output_id, root, route_paths, base_url)
      pages = route_paths.each_with_object({}) do |path, map|
        file = File.join(root, path)
        next unless File.file?(file) && path.end_with?(".html")

        map[path] = File.read(file)
      end
      ids_by_page = pages.transform_values { |html| html.scan(/\sid="([^"]+)"/).flatten.uniq }
      pages.each do |path, html|
        audit_page_a11y(output_id, path, html, ids_by_page)
        audit_page_links(output_id, root, path, html, ids_by_page)
        audit_page_metadata(output_id, path, html,
                            route_path: path, base_url: base_url)
      end
    end

    def audit_page_a11y(output_id, path, html, _ids_by_page)
      checks = [
        [/\A\s*<!DOCTYPE html>/i, "mxg:a11y/doctype", "missing HTML doctype"],
        [/<html\b[^>]*\blang="[^"]+"/i, "mxg:a11y/missing-language",
         "html element has no lang attribute"],
        [/<main\b/i, "mxg:a11y/missing-main-landmark", "no main landmark"],
        [/id="main-content"/, "mxg:a11y/missing-main-landmark",
         "no main-content landmark id"],
      ]
      checks.each do |regex, code, message|
        next if html.match?(regex)

        error("#{path} in #{output_id}: #{message}", code: code,
              params: { "output" => output_id, "page" => path })
      end
      if html.scan(/\sid="([^"]+)"/).flatten.tally.any? { |_, count| count > 1 }
        duplicates = html.scan(/\sid="([^"]+)"/).flatten.tally.select { |_, count| count > 1 }.keys
        error("#{path} in #{output_id}: duplicate ids #{duplicates.first(5).join(', ')}",
              code: "mxg:a11y/duplicate-id",
              params: { "output" => output_id, "page" => path, "ids" => duplicates })
      end
      missing_alt = html.scan(/<img\b[^>]*>/i).reject { |tag| tag.match?(/\balt=/i) }
      unless missing_alt.empty?
        warning(
          "#{path} in #{output_id}: #{missing_alt.size} image(s) without alt text " \
          "(first: #{missing_alt.first[0, 80]})",
          code: "mxg:a11y/image-alt",
          params: {
            "output" => output_id, "page" => path,
            "count" => missing_alt.size,
          },
          remediation: "add alt text to the image elements in the source documents",
        )
      end
      unlabelled = html.scan(/<button\b([^>]*)>(.*?)<\/button>/im).any? do |attrs, body|
        !attrs.include?("aria-label") && body.gsub(/<[^>]+>/, "").strip.empty?
      end
      if unlabelled
        error("#{path} in #{output_id}: button without accessible label",
              code: "mxg:a11y/unlabelled-control",
              params: { "output" => output_id, "page" => path })
      end
      return if html.match?(/<h1\b/i)

      error("#{path} in #{output_id}: no h1 heading",
            code: "mxg:a11y/missing-heading",
            params: { "output" => output_id, "page" => path })
    end

    def audit_page_links(output_id, root, path, html, ids_by_page)
      html.scan(/\shref="([^"]*)"/).flatten.each do |raw|
        href = raw.to_s.strip
        next if href.empty? || href.start_with?("#")
        next if SKIP_LINK_SCHEMES.any? { |scheme| href.start_with?(scheme) }
        next if href.include?("{{") || href.include?("{%")

        target_part, fragment = href.split("#", 2)
        target_part = target_part.split("?", 2).first.to_s
        next if target_part.empty?

        target = resolve_link_target(path, target_part)
        if target.nil?
          error("#{path} in #{output_id}: link #{href.inspect} escapes the site",
                code: "mxg:parity/unresolved-link",
                params: { "output" => output_id, "from" => path, "href" => href })
          next
        end
        unless File.file?(File.join(root, target))
          error("#{path} in #{output_id}: link #{href.inspect} targets missing " \
                "file #{target.inspect}",
                code: "mxg:parity/unresolved-link",
                params: {
                  "output" => output_id, "from" => path, "href" => href,
                  "target" => target,
                })
          next
        end
        next if fragment.nil? || fragment.empty?
        next unless target.end_with?(".html")

        ids = ids_by_page[target] || File.read(File.join(root, target)).scan(/\sid="([^"]+)"/).flatten
        ids_by_page[target] = ids
        next if ids.include?(fragment)

        error("#{path} in #{output_id}: link #{href.inspect} targets missing " \
              "anchor #{fragment.inspect} in #{target}",
              code: "mxg:parity/unresolved-anchor",
              params: {
                "output" => output_id, "from" => path, "href" => href,
                "target" => target, "fragment" => fragment,
              })
      end
      audit_asset_srcs(output_id, root, path, html)
    end

    # --- SPA view entries, chunk links and images -------------------------

    def spa_route_path(route)
      path = route["path"].to_s
      path = route["file_path"].to_s if path.empty?
      normalize_route(path)
    end

    # the SPA view index, bundle routes and chunk payloads agree: every view
    # entry names a bundle route, every route's entry id(s) and chunk entries
    # name view entries, and every view entry is carried by its chunk
    def audit_spa_view_entries(output_id, bundle, routes, route_paths, chunks)
      entries = bundle["view_entries"]
      unless entries.is_a?(Array)
        error("SPA output #{output_id}: site-bundle.json carries no view_entries index",
              code: "mxg:site/missing-view-entries",
              params: { "output" => output_id })
        return
      end

      by_id = {}
      entries.each do |entry|
        next unless entry.is_a?(Hash)

        id = entry["id"].to_s
        route = normalize_route(entry["route"])
        if id.empty?
          error("SPA output #{output_id}: view entry has no id",
                code: "mxg:site/unresolved-view-entry",
                params: { "output" => output_id, "route" => entry["route"].to_s })
          next
        end
        if by_id.key?(id)
          error("SPA output #{output_id}: duplicate view entry #{id.inspect}",
                code: "mxg:site/duplicate-view-entry",
                params: { "output" => output_id, "entry" => id })
        else
          by_id[id] = entry
        end
        next if route.empty? || route_paths.include?(route)

        error("SPA output #{output_id}: view entry #{id.inspect} targets unknown route " \
              "#{entry['route'].inspect}",
              code: "mxg:site/unresolved-view-entry",
              params: { "output" => output_id, "entry" => id,
                        "route" => entry["route"].to_s })
      end

      routes.each do |route|
        ids = Array(route["entry_ids"]).map(&:to_s)
        ids << route["entry_id"].to_s unless route["entry_id"].to_s.empty?
        ids = ids.map(&:to_s).reject(&:empty?).uniq
        if ids.empty?
          error("SPA output #{output_id}: route #{route['path']} names no view entry",
                code: "mxg:site/unresolved-view-entry",
                params: { "output" => output_id,
                          "route" => route["path"].to_s })
          next
        end
        ids.each do |entry_id|
          next if by_id.key?(entry_id)

          error("SPA output #{output_id}: route #{route['path']} names unknown view " \
                "entry #{entry_id.inspect}",
                code: "mxg:site/unresolved-view-entry",
                params: { "output" => output_id,
                          "route" => route["path"].to_s,
                          "entry" => entry_id })
        end
      end

      chunks.each do |route_path, chunk|
        chunk[:entries].each do |entry|
          next unless entry.is_a?(Hash)

          id = entry["id"].to_s
          next if id.empty? || by_id.key?(id)

          error("SPA output #{output_id}: chunk for #{route_path} carries unknown view " \
                "entry #{id.inspect}",
                code: "mxg:site/unresolved-view-entry",
                params: { "output" => output_id, "route" => route_path,
                          "entry" => id })
        end
      end
      by_id.each do |entry_id, entry|
        route = normalize_route(entry["route"])
        next if route.empty?
        chunk = chunks[route]
        next if chunk.nil?
        next if chunk[:entries].any? do |item|
          item.is_a?(Hash) && item["id"].to_s == entry_id
        end

        error("SPA output #{output_id}: view entry #{entry_id.inspect} is not carried " \
              "by its route chunk #{route.inspect}",
              code: "mxg:site/unresolved-view-entry",
              params: { "output" => output_id, "entry" => entry_id,
                        "route" => route })
      end
    end

    # the content HTML of every SPA chunk: internal links and fragments
    # resolve (within the page's own chunk or across routes), assets exist
    # and images carry alt text
    def audit_spa_chunks(output_id, root, route_paths, chunks)
      ids_by_route = chunks.each_with_object({}) do |(route_path, chunk), map|
        map[route_path] = spa_chunk_ids(chunk)
      end
      chunks.each do |route_path, chunk|
        chunk[:entries].each do |entry|
          content = entry.is_a?(Hash) ? entry["content"] : nil
          html = content.is_a?(Hash) ? content["html"].to_s : ""
          next if html.empty?

          label = "chunk #{chunk[:chunk]}"
          audit_asset_srcs(output_id, root, label, html,
                           page_path: route_path)
          audit_spa_chunk_links(output_id, root, route_path, html, route_paths,
                                ids_by_route)
          audit_spa_chunk_images(output_id, route_path, html)
        end
      end
    end

    def spa_chunk_ids(chunk)
      chunk[:entries].flat_map do |entry|
        next [] unless entry.is_a?(Hash)

        ids = [entry["id"].to_s, entry["anchor"].to_s]
        content = entry["content"]
        html = content.is_a?(Hash) ? content["html"].to_s : ""
        ids.concat(html.scan(/\sid="([^"]+)"/).flatten)
        ids
      end.reject(&:empty?).uniq
    end

    def audit_spa_chunk_links(output_id, root, route_path, html, route_paths,
                              ids_by_route)
      own_ids = ids_by_route[route_path] || []
      html.scan(/<a\b[^>]*\bhref="([^"]*)"/i).flatten.each do |raw|
        href = raw.to_s.strip
        next if href.empty? || href.include?("{{") || href.include?("{%")
        next if SKIP_LINK_SCHEMES.any? { |scheme| href.start_with?(scheme) }
        next if href.start_with?("//")

        if href.start_with?("#")
          fragment = href.delete_prefix("#")
          next if fragment.empty? || own_ids.include?(fragment)

          error("chunk #{route_path} in #{output_id}: link #{href.inspect} targets " \
                "missing anchor #{fragment.inspect}",
                code: "mxg:parity/unresolved-anchor",
                params: { "output" => output_id, "from" => route_path,
                          "href" => href, "target" => route_path,
                          "fragment" => fragment })
          next
        end

        target_part, fragment = href.split("#", 2)
        target_part = target_part.split("?", 2).first.to_s
        next if target_part.empty?

        target = normalize_route(resolve_link_target(route_path, target_part))
        unless route_paths.include?(target)
          next if File.file?(File.join(root, target))

          error("chunk #{route_path} in #{output_id}: link #{href.inspect} targets " \
                "unknown route #{target.inspect}",
                code: "mxg:parity/unresolved-link",
                params: { "output" => output_id, "from" => route_path,
                          "href" => href, "target" => target })
          next
        end
        next if fragment.nil? || fragment.empty?
        next if Array(ids_by_route[target]).include?(fragment)

        error("chunk #{route_path} in #{output_id}: link #{href.inspect} targets " \
              "missing anchor #{fragment.inspect} in #{target}",
              code: "mxg:parity/unresolved-anchor",
              params: {
                "output" => output_id, "from" => route_path, "href" => href,
                "target" => target, "fragment" => fragment,
              })
      end
    end

    def audit_spa_chunk_images(output_id, route_path, html)
      missing_alt = html.scan(/<img\b[^>]*>/i).reject { |tag| tag.match?(/\balt=/i) }
      return if missing_alt.empty?

      warning(
        "chunk #{route_path} in #{output_id}: #{missing_alt.size} image(s) without " \
        "alt text (first: #{missing_alt.first[0, 80]})",
        code: "mxg:a11y/image-alt",
        params: { "output" => output_id, "page" => route_path,
                  "count" => missing_alt.size },
        remediation: "add alt text to the image elements in the source documents",
      )
    end

    # --- structured metadata (JSON-LD / Open Graph) -----------------------

    def audit_page_metadata(output_id, label, html, route_path:, base_url:)
      audit_structured_data(output_id, label, html,
                            route_path: route_path, base_url: base_url)
      audit_open_graph(output_id, label, html,
                       route_path: route_path, base_url: base_url)
    end

    def structured_data_blocks(html)
      html.scan(
        %r{<script\b[^>]*\btype=["']application/ld\+json["'][^>]*>(.*?)</script>}im,
      ).flatten
    end

    def audit_structured_data(output_id, label, html, route_path:, base_url:)
      blocks = structured_data_blocks(html)
      if blocks.empty?
        error("#{label} in #{output_id}: no JSON-LD structured data",
              code: "mxg:site/missing-structured-data",
              params: { "output" => output_id, "page" => label })
        return
      end

      documents = blocks.filter_map do |block|
        JSON.parse(block.to_s.strip)
      rescue JSON::ParserError => e
        error("#{label} in #{output_id}: invalid JSON-LD (#{e.message})",
              code: "mxg:site/invalid-structured-data",
              params: { "output" => output_id, "page" => label })
        nil
      end
      documents.each do |document|
        audit_structured_data_document(
          output_id, label, document, route_path: route_path,
                                     base_url: base_url,
        )
      end
    end

    def audit_structured_data_document(output_id, label, document,
                                       route_path:, base_url:)
      nodes = structured_data_nodes(document)
      context = document.is_a?(Hash) ? document["@context"] : nil
      if nodes.empty?
        error("#{label} in #{output_id}: JSON-LD carries no typed object",
              code: "mxg:site/invalid-structured-data",
              params: { "output" => output_id, "page" => label })
        return
      end
      nodes.each do |node|
        types = Array(node["@type"]).map(&:to_s).reject(&:empty?)
        if context.to_s.empty? && node["@context"].to_s.empty?
          error("#{label} in #{output_id}: JSON-LD object has no @context",
                code: "mxg:site/invalid-structured-data",
                params: { "output" => output_id, "page" => label })
        end
        if types.empty?
          error("#{label} in #{output_id}: JSON-LD object has no @type",
                code: "mxg:site/invalid-structured-data",
                params: { "output" => output_id, "page" => label })
          next
        end
        audit_structured_data_url(
          output_id, label, node, types,
          route_path: route_path, base_url: base_url,
        )
      end
    end

    def structured_data_nodes(document)
      case document
      when Array
        document.flat_map { |item| structured_data_nodes(item) }
      when Hash
        graph = document["@graph"]
        return [document] unless graph.is_a?(Array)

        nodes = graph.flat_map { |item| structured_data_nodes(item) }
        nodes.empty? ? [document] : nodes
      else
        []
      end
    end

    def audit_structured_data_url(output_id, label, node, types,
                                  route_path:, base_url:)
      url = node["url"].to_s
      return if url.empty?

      if types.include?("WebPage")
        expected = normalize_route(route_path)
        actual = route_from_url(url, base_url)
        return if actual == expected

        error("#{label} in #{output_id}: JSON-LD WebPage url #{url.inspect} does " \
              "not match the page route #{expected.inspect}",
              code: "mxg:site/invalid-structured-data",
              params: { "output" => output_id, "page" => label, "url" => url,
                        "route" => expected })
      elsif types.include?("WebSite") && !base_url.to_s.empty?
        base = base_url.to_s.sub(%r{/+\z}, "")
        return if url.sub(%r{/+\z}, "") == base

        error("#{label} in #{output_id}: JSON-LD WebSite url #{url.inspect} does " \
              "not match the site base_url #{base_url.inspect}",
              code: "mxg:site/invalid-structured-data",
              params: { "output" => output_id, "page" => label, "url" => url,
                        "base_url" => base_url.to_s })
      end
    end

    def open_graph_meta(html)
      html.scan(/<meta\b[^>]*>/i).each_with_object({}) do |tag, map|
        property = tag[/\bproperty=["'](og:[^"']+)["']/i, 1]
        content = tag[/\bcontent=["']([^"']*)["']/i, 1]
        next if property.nil? || content.nil?

        map[property] = content
      end
    end

    def audit_open_graph(output_id, label, html, route_path:, base_url:)
      meta = open_graph_meta(html)
      if meta.empty?
        error("#{label} in #{output_id}: no Open Graph metadata",
              code: "mxg:site/missing-open-graph",
              params: { "output" => output_id, "page" => label })
        return
      end

      %w[og:type og:title].each do |field|
        next unless meta[field].to_s.strip.empty?

        error("#{label} in #{output_id}: missing #{field} Open Graph metadata",
              code: "mxg:site/missing-open-graph",
              params: { "output" => output_id, "page" => label,
                        "field" => field })
      end
      url = meta["og:url"].to_s
      if url.empty?
        unless base_url.to_s.empty?
          error("#{label} in #{output_id}: missing og:url Open Graph metadata",
                code: "mxg:site/missing-open-graph",
                params: { "output" => output_id, "page" => label,
                          "field" => "og:url" })
        end
      else
        audit_open_graph_url(output_id, label, url,
                             route_path: route_path, base_url: base_url)
      end
      image = meta["og:image"].to_s
      if !image.strip.empty? && meta["og:image:alt"].to_s.strip.empty?
        error("#{label} in #{output_id}: og:image has no og:image:alt text",
              code: "mxg:site/missing-open-graph",
              params: { "output" => output_id, "page" => label,
                        "field" => "og:image:alt" })
      end
    end

    def audit_open_graph_url(output_id, label, url, route_path:, base_url:)
      base = base_url.to_s.sub(%r{/+\z}, "")
      return if !base.empty? && url.sub(%r{/+\z}, "") == base

      expected = normalize_route(route_path)
      return if expected == "index.html"
      return if route_from_url(url, base_url) == expected

      error("#{label} in #{output_id}: og:url #{url.inspect} does not match the " \
            "page route #{expected.inspect}",
            code: "mxg:site/invalid-open-graph",
            params: { "output" => output_id, "page" => label, "url" => url,
                      "route" => expected })
    end

    def audit_bundle_assets(output_id, root, bundle)
      Array(bundle["assets"]).each do |asset|
        path = asset.is_a?(Hash) ? asset["path"].to_s : asset.to_s
        next if path.empty? || File.file?(File.join(root, path))

        error("SPA output #{output_id}: asset manifest lists missing file #{path.inspect}",
              code: "mxg:parity/unresolved-asset",
              params: { "output" => output_id, "asset" => path })
      end
    end

    def audit_asset_srcs(output_id, root, label, html, page_path: nil)
      html.scan(/\ssrc="([^"]*)"/).flatten.each do |raw|
        src = raw.to_s.strip
        next if src.empty?
        next if src.start_with?("data:", "http://", "https://", "//")

        target_part = src.split("#", 2).first.to_s.split("?", 2).first.to_s
        next if target_part.empty?

        target = resolve_link_target(page_path || label, target_part)
        next if target && File.file?(File.join(root, target))

        error("#{label} in #{output_id}: asset #{src.inspect} targets missing " \
              "file #{target.inspect}",
              code: "mxg:parity/unresolved-asset",
              params: {
                "output" => output_id, "page" => label, "src" => src,
                "target" => target,
              })
      end
    end

    def resolve_link_target(page_path, target)
      if target.start_with?("/")
        normalize_route(target)
      else
        joined = File.expand_path(target, File.dirname("/#{page_path}"))
        joined.delete_prefix("/")
      end
    end

    def normalize_route(path)
      value = path.to_s.strip
      return "" if value.empty?

      value = value.sub(%r{\Ahttps?://[^/]+}, "")
      value = value.split("#", 2).first.to_s
      value = value.split("?", 2).first.to_s
      value = value.sub(%r{\A/+}, "")
      value = value.sub(%r{/+\z}, "")
      value.empty? ? "index.html" : value
    end

    # --- PDF audit -------------------------------------------------------

    def audit_pdf_outputs(emissions)
      emissions.select { |emission| emission.kind == "pdf" }.each do |emission|
        root, relative_files = pdf_artifact(emission)
        files = relative_files.map { |rel| File.join(root.to_s, rel) }
        if files.empty?
          error("PDF output #{emission.output_id}: no emitted PDF files found",
                code: "mxg:parity/missing-output",
                params: { "output" => emission.output_id })
          next
        end
        broken = false
        files.each do |file|
          unless File.file?(file)
            broken = true
            error("PDF output #{emission.output_id}: missing #{file}",
                  code: "mxg:parity/missing-output",
                  params: { "output" => emission.output_id, "file" => file })
            next
          end
          header = File.binread(file, 5)
          next if header.to_s.start_with?("%PDF-")

          broken = true
          error("PDF output #{emission.output_id}: #{file} is not a PDF",
                code: "mxg:parity/invalid-pdf",
                params: { "output" => emission.output_id, "file" => file })
        end
        audit_pdf_routes(emission, relative_files) unless broken
      end
    end

    # every emission route is a declared output address: the written PDF
    # files of the artifact (relative to the destination root, or the
    # registry's recorded files) must contain it. A route without a file is
    # an orphan route — links to it would 404 (#19).
    def audit_pdf_routes(emission, relative_files)
      written = relative_files.map { |rel| normalize_route(rel) }
                              .reject(&:empty?).uniq
      declared = emission.routes.map { |route| normalized_route_of(route) }
                      .reject(&:empty?).uniq
      (declared - written).each do |route_path|
        error(
          "PDF output #{emission.output_id}: emission route " \
          "#{route_path.inspect} is not among the written PDF files " \
          "(#{written.inspect})",
          code: "mxg:parity/unwritten-route",
          params: {
            "output" => emission.output_id, "route" => route_path,
            "files" => written,
          },
          remediation: "align the output destination/layout route with the " \
                       "written artifact path or drop the route declaration",
        )
      end
    end

    # the PDF artifact's destination root and written relative file paths:
    # from the build's artifacts, else the stale-output registry
    def pdf_artifact(emission)
      artifact = artifacts_by_output[emission.output_id]
      return [artifact.root, artifact.files] if artifact

      entry = registry_entries[emission.output_id] ||
              registry_entries[emission.output_id.to_s]
      return [nil, []] unless entry.is_a?(Hash)

      destination = entry["destination"].to_s
      [@workspace.destination(destination),
       Array(entry["files"]).map(&:to_s)]
    end

    def registry_entries
      @registry_entries ||= begin
        path = @workspace.registry_path
        File.file?(path) ? JSON.parse(File.read(path)) : {}
      rescue JSON::ParserError, SystemCallError
        {}
      end
    end
  end
end
