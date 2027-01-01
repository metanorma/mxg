# frozen_string_literal: true

require "digest"
require "pathname"

module NextGraph
  # metanorma.collection-pdf — the collection's PDF deliverable rendered
  # through the Metanorma document-collection pipeline: the pipeline's view
  # and layout decide the routes and the leaf documents each route carries.
  #
  # - A per-entry layout (`one-entry-per-route` / `one-entry-per-file`,
  #   e.g. the flat collection's `{slug}.pdf` deliverable) renders each
  #   document as its own PDF: the document's compiled presentation XML
  #   converted through the profile's XSL — identical to the document's
  #   own PDF output.
  # - The whole-publication envelope (`single-publication` / `grouped`, an
  #   opt-in layout) composes a route's leaves through the Metanorma
  #   document model (collection bibliographic record, one clause per
  #   part/leaf carrying the leaf's sections, unique ids, a table of
  #   contents) and renders it through the flavor's XSL-FO stylesheet.
  #
  # The `output` arg names the pdf output the configuration declares; its
  # profile's stylesheet is the XSL.
  class MetanormaCollectionPdf < GraphProcessAction
    include CollectionAction

    method_name "collection-pdf"

    PER_ENTRY_STRATEGIES = %w[one-entry-per-route one-entry-per-file].freeze

    def call
      require_metanorma!

      configuration = configuration(inputs.fetch("configuration").path)
      load_profile_flavors!(configuration)
      name = process.args.fetch("output")
      unless workspace.compile_enabled?
        root = File.expand_path(output_destination(configuration, name), step_dir)
        paths = Dir.glob(File.join(root, "**", "*.pdf"))
                   .select { |path| File.file?(path) }.sort
        if paths.empty?
          raise GraphActionError,
                "metanorma.collection-pdf: --no-compile has no existing PDF " \
                "under #{root}"
        end
        return pdf_model(paths, root, nil)
      end
      stylesheet = stylesheet_for(configuration, name)
      xmls = presentation_xmls
      raise GraphActionError, "metanorma.collection-pdf: no presentation XML among the html sets" if xmls.empty?
      restore_staged_figures!

      bibdata = inputs.key?("bibdata") ? relaton_record(inputs["bibdata"]) : nil
      flavors = presentation_flavors
      base_dirs = presentation_base_dirs
      per_entry = per_entry_layout?(configuration, name)
      renderer = lambda do |route:, model:, **_|
        render_route(route: route, model: model, xmls: xmls,
                     flavors: flavors, base_dirs: base_dirs, bibdata: bibdata,
                     stylesheet: stylesheet, per_entry: per_entry)
      end
      result = pipeline(inputs.fetch("graph"), configuration,
                        serializer_options: { stylesheet: stylesheet,
                                              presentation_xmls: xmls,
                                              renderer: renderer })
                       .build(output: name, destination_root: step_dir)
      report_unresolved_links(result)
      failures = failing_diagnostics(result)
      unless failures.empty?
        raise GraphActionError, "metanorma.collection-pdf #{name.inspect} failed: " \
                                "#{failures.map(&:message).join('; ')}"
      end

      files = Array(result.emit_result(name)&.files)
      raise GraphActionError, "metanorma.collection-pdf: no PDF emitted" if files.empty?

      root = File.expand_path(output_destination(configuration, name), step_dir)
      paths = files.map { |file| File.join(root, file.path.to_s) }.select { |p| File.exist?(p) }
      raise GraphActionError, "metanorma.collection-pdf: PDF not written under #{root}" if paths.empty?

      model = result.model(name)
      emission = model ? emission_record(model, configuration, name) : nil
      pdf_model(paths, root, emission)
    end

    private

    # The produced model wrapping the PDF files: the single file itself, or
    # a directory model with one child per PDF. The single file carries its
    # path relative to the output destination root as `relative_path` so
    # files.write places it at the route's file path (the emission route and
    # the written artifact agree, #19).
    def pdf_model(paths, root, emission)
      if paths.size == 1
        relative = relative_to(paths.first, root)
        attributes = relative ? GraphRecord.new([["relative_path", relative]]) : nil
        GraphModel.new(id: result_id, kind: result_kind,
                       path: paths.first, emission: emission,
                       attributes: attributes, provenance: provenance)
      else
        children = paths.map do |path|
          relative = relative_to(path, root)
          GraphModel.new(id: "#{result_id}/#{relative}",
                         kind: result_kind, path: path,
                         attributes: GraphRecord.new([["relative_path", relative]]),
                         provenance: provenance)
        end
        GraphModel.new(id: result_id, kind: result_kind,
                       path: root, root: root, children: children,
                       emission: emission, provenance: provenance)
      end
    end

    # the file path relative to the output destination root (nil when the
    # file is not inside the root)
    def relative_to(path, root)
      Pathname.new(File.expand_path(path))
              .relative_path_from(Pathname.new(File.expand_path(root)))
              .to_s
    rescue ArgumentError
      nil
    end

    # the output's layout strategy: per-entry layouts deliver one PDF per
    # document; single-publication and grouped layouts deliver the composed
    # whole-publication envelope.
    def self.per_entry_layout?(configuration, name)
      output = configuration.output(name)
      layout = output && configuration.layout(output.layout)
      layout && PER_ENTRY_STRATEGIES.include?(layout.strategy.to_s)
    end

    def per_entry_layout?(configuration, name)
      self.class.per_entry_layout?(configuration, name)
    end

    def render_route(route:, model:, xmls:, flavors:, base_dirs:, bibdata:,
                     stylesheet:, per_entry:)
      entries = model.entries_for_route(route)
      work_dir = route_work_dir(route, model)
      if per_entry && entries.size == 1
        entry = entries.first
        xml = leaf_xml(entry, xmls)
        unless xml
          raise GraphActionError,
                "metanorma.collection-pdf: route #{route.path} entry " \
                "#{entry.id} has no compiled presentation XML"
        end
        MetanormaProcessor::DocumentPdf.new(
          xml_path: xml, stylesheet: stylesheet, work_dir: work_dir,
          asset_path: base_dir_for(entry, base_dirs),
          flavor: flavor_for_entry(entry, flavors),
        ).pdf
      else
        MetanormaProcessor::EditionEnvelope.new(
          entries: entries, xmls: xmls, flavors: flavors, bibdata: bibdata,
          stylesheet: stylesheet, work_dir: work_dir, asset_path: step_dir,
        ).pdf
      end
    end

    def base_dir_for(entry, base_dirs)
      ref = entry.payload&.ref.to_s
      base = ref.empty? ? nil : base_dirs[ref]
      base || base_dirs[entry.id.to_s]
    end

    def leaf_xml(entry, xmls)
      ref = entry.payload&.ref.to_s
      path = ref.empty? ? nil : xmls[ref]
      path ||= xmls[entry.id.to_s]
      path && File.file?(path) ? path : nil
    end

    def flavor_for_entry(entry, flavors)
      ref = entry.payload&.ref.to_s
      flavor = ref.empty? ? "" : flavors[ref].to_s
      flavor = flavors[entry.id.to_s].to_s if flavor.empty?
      flavor
    end

    # one working directory per rendered route when the output emits several
    # PDFs; a single-route output keeps the step directory
    def route_work_dir(route, model)
      return step_dir if model.routes.length == 1

      key = Digest::SHA256.hexdigest(route.file_path.to_s)[0, 12]
      File.join(step_dir, "routes", key)
    end

    # the pdf output's profile stylesheet (the XSL): the pipeline's
    # ProfileResolver resolves the profile (a taste/flavor package or a
    # local file) to its PdfProfile#path; a legacy profile with no source
    # names the stylesheet in its `stylesheet` option
    # (`gem:<gem>/<path>` or sample-relative)
    def stylesheet_for(configuration, name)
      output = configuration.outputs.find { |item| item.name.to_s == name.to_s }
      profile = output && configuration.profile(output.profile)
      resolution = profile ? profile_resolver(configuration).resolve(profile) : nil
      path = resolution&.pdf_profile&.path.to_s
      path = resolution&.path.to_s if path.empty?
      return path if !path.empty? && File.file?(path)

      options = profile&.options
      stylesheet = resolve_reference(options && options["stylesheet"])
      unless stylesheet
        reason = resolution&.diagnostics&.select(&:error?)&.map(&:message)&.join("; ")
        message = "metanorma.collection-pdf: profile #{output&.profile.inspect} resolves no stylesheet"
        message = "#{message} (#{reason})" if reason && !reason.empty?
        raise GraphActionError, message
      end

      stylesheet
    end

    def profile_resolver(configuration)
      Metanorma::Document::Collection::ProfileResolver.new(
        configuration: configuration,
        root: workspace.sample,
      )
    end
  end
end
