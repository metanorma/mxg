# frozen_string_literal: true

module NextGraph
  # metanorma.collection-site — the collection's site rendered through the
  # Metanorma document-collection pipeline: the collection graph, the
  # rendering configuration (views, layouts, outputs, profiles) and the
  # compiled HTML of the leaf documents as the site payloads. The `output`
  # arg names the site output the configuration declares (site-spa: the
  # single-page application bundle; site-static: one page per route).
  class MetanormaCollectionSite < GraphProcessAction
    include CollectionAction

    method_name "collection-site"

    # a sliced (reinflate-shard) build writes one shard of the site, not the
    # whole site: the cache key carries the [index, total] slice
    def self.cache_variant(workspace)
      workspace&.reinflate_slice
    end

    def call
      require_metanorma!

      configuration = configuration(inputs.fetch("configuration").path)
      load_profile_flavors!(configuration)
      apply_alias_redirects!(inputs["graph"], configuration)
      name = process.args.fetch("output")
      slice = workspace.reinflate_slice
      kind = configuration.outputs.find { |item| item.name.to_s == name.to_s }&.kind.to_s
      if !slice.nil? && kind != "site-static"
        raise GraphActionError,
              "metanorma.collection-site: a staged reinflate shard renders " \
              "site-static outputs only (output #{name.inspect} is #{kind})"
      end
      keys = slice_payload_keys(slice)
      payloads, roots = leaf_payloads(payload: process.args["payload"], keys: keys)
      if slice.nil? && payloads.empty?
        raise GraphActionError, "metanorma.collection-site: no leaf document among the html sets"
      end

      nav = process.args["nav"]
      builder_options = { payloads: payloads, payload_roots: roots }
      serializer_options = {}
      unless slice.nil?
        builder_options[:slice_payloads] = keys
        serializer_options[:slice] = {
          index: slice[0], total: slice[1], payload_keys: keys,
        }
      end
      result = pipeline(inputs.fetch("graph"), configuration,
                        builder_options: builder_options,
                        serializer_options: serializer_options)
                       .build(output: name, destination_root: step_dir,
                              write: nav.nil?)
      report_unresolved_links(result)
      model = result.model(name)
      warn_unresolved_links!(result, model)
      failures = failing_diagnostics(result)
      unless failures.empty?
        raise GraphActionError, "metanorma.collection-site #{name.inspect} failed: " \
                                "#{failures.map(&:message).join('; ')}"
      end

      root = File.expand_path(output_destination(configuration, name), step_dir)
      missing = fragment_entries_without_content(model, keys: keys)
      unless missing.empty?
        raise GraphActionError, "metanorma.collection-site #{name.inspect}: " \
                                "#{missing.size} clause/section page(s) have no content " \
                                "(node not located in a payload model tree): " \
                                "#{missing.map(&:id).join(', ')}"
      end
      emission = model ? emission_record(model, configuration, name) : nil
      if nav
        model or
          raise GraphActionError, "metanorma.collection-site: no site model for #{name.inspect}"
        model.navigation = MetanormaProcessor::SiteNavigation.new(
          model: model, graph: inputs.fetch("graph").content, nav: nav,
        ).build
      end
      # the pipeline emits and writes a valid model itself; a model whose
      # only errors were downgraded unresolved-link warnings (or a model
      # carrying the nav overlay) is emitted here through the output's
      # artifact kind
      if nav || result.emit_result(name).nil?
        model or
          raise GraphActionError, "metanorma.collection-site: no site model for #{name.inspect}"
        emitted = site_serializer_emit(model, configuration, name, roots)
        unless emitted.valid?
          raise GraphActionError, "metanorma.collection-site #{name.inspect} failed: " \
                                  "#{emitted.errors.map(&:message).join('; ')}"
        end

        Metanorma::Document::SiteModel::FileWriter.write(emitted.files, root)
      end

      unless File.directory?(root)
        summary = result.output(name)
        diagnostics = Array(summary&.diagnostics).map do |diagnostic|
          "#{diagnostic.code}: #{diagnostic.message}"
        end
        detail = diagnostics.empty? ? "" : " (#{diagnostics.join('; ')})"
        raise GraphActionError, "metanorma.collection-site: nothing written under #{root} " \
                                "(status #{summary&.status.inspect}, #{summary&.entry_count.inspect} entries, " \
                                "#{summary&.route_count.inspect} routes, #{summary&.file_count.inspect} files)#{detail}"
      end

      GraphModel.new(id: result_id, kind: result_kind,
                     path: root, root: root, emission: emission,
                     provenance: provenance)
    end

    private

    # The payload keys this reinflate shard owns: every total-th leaf
    # payload from the slice index, in collection leaf order (the same
    # positional split the staged reinflate selection uses).
    def slice_payload_keys(slice)
      return nil if slice.nil?

      index, total = slice
      leaf_children.each_with_index.filter_map do |child, position|
        next unless (position % total) == index

        ref = child.attributes["source_id"].to_s
        ref unless ref.empty?
      end
    end
  end
end
