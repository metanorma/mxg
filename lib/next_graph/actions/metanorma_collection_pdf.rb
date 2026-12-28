# frozen_string_literal: true

module NextGraph
  # metanorma.collection-pdf — the collection's publication PDF (the
  # complete edition) rendered through the Metanorma document-collection
  # pipeline: the pipeline's view and layout decide which leaf documents a
  # route's envelope carries (grouped by edition root, in structural
  # order); the envelope — the leaves' presentation XML composed under the
  # collection's bibliographic record, one clause per part, one per leaf —
  # is rendered through the flavor's XSL-FO stylesheet by mn2pdf. The
  # `output` arg names the pdf output the configuration declares; its
  # profile's stylesheet is the XSL.
  class MetanormaCollectionPdf < GraphProcessAction
    include CollectionAction

    method_name "collection-pdf"

    def call
      require_metanorma!

      configuration = configuration(inputs.fetch("configuration").path)
      load_profile_flavors!(configuration)
      name = process.args.fetch("output")
      stylesheet = stylesheet_for(configuration, name)
      xmls = presentation_xmls
      raise GraphActionError, "metanorma.collection-pdf: no presentation XML among the html sets" if xmls.empty?

      bibdata = relaton_record(inputs.fetch("bibdata"))
      renderer = lambda do |route:, model:, **_|
        MetanormaProcessor::EditionEnvelope.new(
          entries: model.entries_for_route(route), xmls: xmls, bibdata: bibdata,
          stylesheet: stylesheet, work_dir: step_dir,
        ).pdf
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

      if paths.size == 1
        GraphModel.new(id: result_id, kind: process.method.output_kind,
                       path: paths.first, provenance: provenance)
      else
        children = paths.map do |path|
          GraphModel.new(id: "#{result_id}/#{File.basename(path)}",
                         kind: process.method.output_kind, path: path,
                         provenance: provenance)
        end
        GraphModel.new(id: result_id, kind: process.method.output_kind,
                       path: root, root: root, children: children,
                       provenance: provenance)
      end
    end

    private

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
      stylesheet = resolve_reference(options.is_a?(Hash) ? options["stylesheet"] : nil)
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
