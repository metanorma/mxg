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

    def call
      require_metanorma!

      configuration = configuration(inputs.fetch("configuration").path)
      load_profile_flavors!(configuration)
      name = process.args.fetch("output")
      payloads, roots = leaf_payloads(payload: process.args["payload"])
      raise GraphActionError, "metanorma.collection-site: no leaf document among the html sets" if payloads.empty?

      nav = process.args["nav"]
      result = pipeline(inputs.fetch("graph"), configuration,
                        builder_options: { payloads: payloads, payload_roots: roots })
                       .build(output: name, destination_root: step_dir,
                              write: nav.nil?)
      report_unresolved_links(result)
      failures = failing_diagnostics(result)
      unless failures.empty?
        raise GraphActionError, "metanorma.collection-site #{name.inspect} failed: " \
                                "#{failures.map(&:message).join('; ')}"
      end

      root = File.expand_path(output_destination(configuration, name), step_dir)
      model = result.model(name)
      emission = model ? emission_record(model, configuration, name) : nil
      if nav
        model or
          raise GraphActionError, "metanorma.collection-site: no site model for #{name.inspect}"
        model.navigation = MetanormaProcessor::SiteNavigation.new(
          model: model, graph: inputs.fetch("graph").content, nav: nav,
        ).build
        emitted = site_serializer_emit(model, configuration, name, roots)
        unless emitted.valid?
          raise GraphActionError, "metanorma.collection-site #{name.inspect} failed: " \
                                  "#{emitted.errors.map(&:message).join('; ')}"
        end

        Metanorma::Document::SiteModel::FileWriter.write(emitted.files, root)
      end

      unless File.directory?(root)
        summary = result.output(name)
        raise GraphActionError, "metanorma.collection-site: nothing written under #{root} " \
                                "(status #{summary&.status.inspect}, #{summary&.entry_count.inspect} entries, " \
                                "#{summary&.route_count.inspect} routes, #{summary&.file_count.inspect} files)"
      end

      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     path: root, root: root, emission: emission,
                     provenance: provenance)
    end
  end
end
