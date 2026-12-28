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

    # the pdf output's profile stylesheet (the XSL): the profile's
    # `stylesheet` option, resolved (gem:<gem>/<path> or sample-relative)
    def stylesheet_for(configuration, name)
      output = configuration.outputs.find { |item| item.name.to_s == name.to_s }
      profile = output && configuration.profile(output.profile)
      options = profile.respond_to?(:options) ? profile.options : nil
      stylesheet = resolve_reference(options.is_a?(Hash) ? options["stylesheet"] : nil)
      raise GraphActionError, "metanorma.collection-pdf: profile #{output&.profile.inspect} declares no stylesheet option" unless stylesheet

      stylesheet
    end
  end
end
