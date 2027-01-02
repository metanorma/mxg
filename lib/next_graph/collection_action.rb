# frozen_string_literal: true

module NextGraph
  # The shared plumbing of the collection actions (metanorma.collection-site,
  # metanorma.collection-pdf): the rendering configuration file, the
  # document-collection pipeline over the graph the collection-graph step
  # built, and the per-leaf payloads read off the compiled HTML sets.
  module CollectionAction
    # a dangling cross-reference inside a source document: reported as a
    # warning, never a failing error of a collection output
    UNRESOLVED_LINK_CODE = "unresolved_internal_link"

    # The input ports whose leaf outputs a collection step renders from:
    # the compiled HTML sets and the schema sets.
    LEAF_OUTPUT_PORTS = %w[html schema_html schema_documents schema_sets
                           plain_schemas].freeze

    # The leaf target names a collection process consumes on the leaf
    # output ports, in canonical order.
    def self.leaf_output_targets(process)
      return [] if process.nil?

      LEAF_OUTPUT_PORTS.flat_map { |port| process.input_refs(port) }
                       .map(&:to_s).reject(&:empty?).uniq.sort
    end

    # The content fingerprint of the leaf targets' output files: target id
    # => output directory digest ("missing" when the target has written
    # nothing yet). Folded into the site target's cache key and the site
    # freshness key, so replacing a leaf's output files invalidates the
    # rendered site (#131).
    def self.leaf_output_digest(workspace, process)
      targets = leaf_output_targets(process)
      return nil if workspace.nil? || targets.empty?

      targets.each_with_object({}) do |target, digests|
        digests[target] = GraphSourceDigest.digest(workspace.target_dir(target))
      end
    end

    # The leaf targets' output files: every file under each leaf target's
    # output directory. The site freshness gate keys on these files, so a
    # replaced leaf output re-renders the site even when the source tree
    # did not change.
    def self.leaf_output_files(workspace, process)
      return [] if workspace.nil?

      leaf_output_targets(process).flat_map do |target|
        dir = workspace.target_dir(target)
        next [] unless File.directory?(dir)

        GraphCanonical.directory_files(dir).map do |relative|
          File.join(dir, relative)
        end
      end.select { |path| File.file?(path) }.sort
    end

    private

    def require_metanorma!
      require "metanorma"
      require "metanorma/document"
    end

    # load the flavor / taste gems the rendering configuration's profiles
    # name (no flavor is hardcoded by the collection actions)
    def load_profile_flavors!(configuration)
      MetanormaFlavors.load_profiles(configuration)
    end

    # merge the redirects derived from the collection graph's node identity
    # aliases into the configuration's site block (#23)
    def apply_alias_redirects!(graph_model, configuration)
      graph = graph_model&.content
      unless defined?(Metanorma::Document::Collection::Graph) &&
             graph.is_a?(Metanorma::Document::Collection::Graph)
        return configuration
      end

      AliasRedirects.new(graph: graph, configuration: configuration).apply!
      configuration
    end

    def configuration(path)
      result = Metanorma::Document::Collection::ConfigurationLoader.load_file(path)
      raise GraphActionError, "collection configuration #{path} is invalid: #{result.diagnostics.map(&:message).join('; ')}" unless result.valid?

      result.configuration
    end

    def pipeline(graph_model, configuration, **options)
      Metanorma::Document::Collection::Pipeline.load(
        configuration: configuration, graph: graph_model.content,
        root: workspace.sample, **options,
      )
    end

    def output_destination(configuration, name)
      output = configuration.outputs.find { |item| item.name.to_s == name.to_s }
      raise GraphActionError, "collection configuration declares no output #{name.inspect}" unless output

      output.destination.to_s
    end

    # emit the SiteModel through the artifact kind registered for the
    # output's kind (the serializer registry, #28), carrying the content
    # assets read from the payload roots
    def site_serializer_emit(model, configuration, name, roots, extra_assets: {})
      output = configuration.outputs.find { |item| item.name.to_s == name.to_s }
      raise GraphActionError, "collection configuration declares no output #{name.inspect}" unless output

      artifact_kind = ArtifactKinds.lookup(output.kind.to_s) or
        raise GraphActionError,
              "metanorma.collection-site: output #{name.inspect} is kind " \
              "#{output.kind.inspect}, no artifact kind registered for it"
      assets = payload_asset_files(model, roots).merge(extra_assets)
      artifact_kind.emit(model, asset_files: assets)
    end

    # Write the SiteModel to +root+ through the output's artifact kind: a
    # streaming kind (site-static) writes file by file straight to disk;
    # any other kind emits the file set in memory and writes it. +slice+ (a
    # sliced build's serializer slice, #70) goes to the streaming serializer
    # so the write covers only the slice's files. Returns the EmitResult
    # (metadata + diagnostics).
    def site_serializer_write(model, configuration, name, roots, root, slice: nil,
                              extra_assets: {})
      output = configuration.outputs.find { |item| item.name.to_s == name.to_s }
      raise GraphActionError, "collection configuration declares no output #{name.inspect}" unless output

      artifact_kind = ArtifactKinds.lookup(output.kind.to_s) or
        raise GraphActionError,
              "metanorma.collection-site: output #{name.inspect} is kind " \
              "#{output.kind.inspect}, no artifact kind registered for it"
      assets = payload_asset_files(model, roots).merge(extra_assets)
      if artifact_kind.streaming?
        options = slice.nil? ? {} : { slice: slice }
        return artifact_kind.stream_write(model, root, asset_files: assets,
                                                          **options)
      end

      emitted = artifact_kind.emit(model, asset_files: assets)
      return emitted unless emitted.valid?

      Metanorma::Document::SiteModel::FileWriter.write(emitted.files, root)
      emitted
    end

    # the emission summary of a rendered SiteModel — the routes and view
    # entries emitted by this output — carried on the produced GraphModel
    # for the parity harness and the lineage record
    def emission_record(site_model, configuration, name)
      output = configuration.outputs.find { |item| item.name.to_s == name.to_s }
      GraphRecord.new([
        ["output", name.to_s],
        ["kind", output&.kind.to_s],
        ["view", site_model.view_name.to_s],
        ["layout", site_model.layout_name.to_s],
        ["routes", Array(site_model.routes).map do |route|
          GraphRecord.new([
            ["path", route.path.to_s],
            ["file_path", route.file_path.to_s],
            ["kind", route.kind.to_s],
            ["title", route.title.to_s],
            ["entry_ids", Array(route.entry_ids).map(&:to_s)],
          ])
        end],
        ["entries", Array(site_model.view_entries).map do |entry|
          GraphRecord.new([
            ["id", entry.id.to_s],
            ["route", entry.route.to_s],
            ["node_type", entry.node_type.to_s],
            ["title", entry.title.to_s],
            ["variant", entry.variant.to_s],
            ["anchor", entry.anchor.to_s],
            ["address", entry.address.to_s],
            ["links", Array(entry.links).map do |link|
              GraphRecord.new([
                ["type", link.type.to_s],
                ["target", link.target.to_s],
                ["route", link.route.to_s],
              ])
            end],
          ])
        end],
      ])
    end

    # the content asset files of a SiteModel, read from the payload roots
    def payload_asset_files(model, roots)
      root_map = {}
      (roots || {}).each do |key, value|
        slug = Metanorma::Document::Collection::Graph.slug(key.to_s)
        root_map[slug] ||= value.to_s unless slug.empty?
      end
      files = {}
      Array(model.assets).each do |asset|
        path = asset.path.to_s
        next unless path.start_with?("assets/content/")

        slug, relative = path.delete_prefix("assets/content/").split("/", 2)
        next if slug.to_s.empty? || relative.to_s.empty?

        root = root_map[slug]
        next if root.nil?

        full = File.expand_path(relative, root)
        root_expanded = File.expand_path(root)
        next unless full.start_with?("#{root_expanded}#{File::SEPARATOR}")
        next unless File.file?(full)

        files[path] = File.binread(full)
      end
      files.merge!(model.embedded_files) if model.embedded_files
      files
    end

    # a profile's stylesheet reference: `gem:<gem>/<path>` resolves inside
    # the installed gem, anything else against the sample directory
    def resolve_reference(reference)
      value = reference.to_s
      return nil if value.empty?
      return File.expand_path(value, workspace.sample) unless value.start_with?("gem:")

      gem_name, path = value.delete_prefix("gem:").split("/", 2)
      spec = Gem.loaded_specs[gem_name] || Gem::Specification.find_by_name(gem_name)
      File.join(spec.full_gem_path, path.to_s)
    end

    # the diagnostics that fail a collection output: every error except a
    # dangling cross-reference inside a source document
    # (unresolved_internal_link), which is reported as a warning — the same
    # policy the needs × provides join applies to an unresolved need
    def failing_diagnostics(result)
      output_errors = Array(result.outputs).flat_map do |output|
        Array(output.diagnostics).select(&:error?)
      end
      (result.diagnostics + output_errors).select do |diagnostic|
        diagnostic.error? && diagnostic.code.to_s != UNRESOLVED_LINK_CODE
      end
    end

    # The node kinds whose page is a fragment of its payload's model tree
    # (PayloadCatalog fragment resolution) rather than the whole payload.
    FRAGMENT_ENTRY_KINDS = %w[clause section annex subclause].freeze

    # A clause/section/annex view entry carries no payload of its own: its
    # page content is the fragment of its node inside the nearest payload
    # ancestor's model tree. An entry of that kind with no content means the
    # node was not located in any payload model tree — the page would be
    # silently empty, so it is reported as a failing diagnostic subject.
    # Entries that are ancestors of other entries (aggregate/hub pages) are
    # excluded: they carry navigation, not a payload fragment.
    # An entry the site model builder omitted for lack of a payload fragment
    # (the builder's `omitted_unresolved_fragment` warning) is already out of
    # the routes: it is not an empty page and not a failure.
    # +keys+ (a sliced build's payload keys, #70) restricts the check to the
    # entries this shard owns: the other members' entries carry no content
    # by design in a slice.
    def fragment_entries_without_content(model, keys: nil)
      entries = Array(model&.view_entries)
      aggregates = entries.each_with_object({}) do |entry, set|
        Array(entry.ancestors).each { |id| set[id.to_s] = true }
      end
      entries.select do |entry|
        FRAGMENT_ENTRY_KINDS.include?(entry.node_type.to_s) &&
          entry.content.nil? &&
          !entry.omitted &&
          (keys.nil? || keys.include?(entry.payload_key.to_s)) &&
          !aggregates[entry.id.to_s]
      end
    end

    OMITTED_FRAGMENT_CODE = "omitted_unresolved_fragment"

    def report_unresolved_links(result)
      result.diagnostics.each do |diagnostic|
        next unless diagnostic.code.to_s == UNRESOLVED_LINK_CODE

        puts "warning: #{diagnostic.message}"
      end
    end

    # The site model builder omits a clause/section entry with no payload
    # fragment in any payload model tree (dropping its route) and carries an
    # `omitted_unresolved_fragment` warning; surface it.
    def report_omitted_fragments(result, model)
      diagnostics = Array(result&.diagnostics) +
        Array(result&.outputs).flat_map { |output| Array(output.diagnostics) } +
        Array(model&.diagnostics)
      diagnostics.uniq(&:object_id).each do |diagnostic|
        next unless diagnostic.code.to_s == OMITTED_FRAGMENT_CODE

        puts "warning: #{diagnostic.message}"
      end
    end

    # A dangling cross-reference inside a source document is reported as a
    # warning, not a failing error: the pipeline's site model records it as
    # an error and then refuses to emit the site at all. Apply the policy to
    # the built model and the result's diagnostics (dedupe arrays share the
    # diagnostic objects) before emission so the site is emitted and the
    # warning still surfaces in the result diagnostics.
    def warn_unresolved_links!(result, model)
      diagnostics = Array(result&.diagnostics) +
        Array(result&.outputs).flat_map { |output| Array(output.diagnostics) } +
        Array(model&.diagnostics)
      diagnostics.uniq(&:object_id).each do |diagnostic|
        next unless diagnostic.code.to_s == UNRESOLVED_LINK_CODE
        next unless diagnostic.error?

        diagnostic.severity = "warning"
      end
    end

    # a Relaton bibliographic record: the model when a step produced it,
    # the data source's YAML otherwise
    def relaton_record(model)
      require "relaton"

      return model.content if model.content.is_a?(Relaton::Bib::Bibdata)

      Relaton::Bib::Bibdata.from_yaml(File.read(model.path))
    end

    # the leaf payloads: each leaf's typed Metanorma document model (the
    # flavor's document root), keyed by the leaf's target id — the collection
    # node's payload reference. The model comes from the compiled leaf's
    # carried presentation model when the compile step kept it, else it is
    # loaded from the leaf's presentation XML. The whole document root is
    # the payload: a view entry selected at clause/section grain takes its
    # page content as the fragment of that node inside the model tree
    # (PayloadCatalog fragment resolution), never by slicing rendered
    # output. The explicit `payload: sections` arg keeps the legacy
    # sections-only slice of the S-4 loose-leaf booklets.
    # Returns the payloads and their roots (the assets directories). A leaf
    # whose compiled output carries the typed presentation model is
    # payloaded from that model without re-reading the presentation XML; the
    # XML is read only as a fallback (a cache-rehydrated child, or a leaf
    # with no carried model), and the leaf's base directory is the asset root
    # when the XML is absent.
    # +keys+ (a sliced build's payload keys, #70) selects only the leaf
    # payloads this shard owns, so the other members' presentation models
    # are neither read nor parsed by this shard.
    def leaf_payloads(payload: nil, keys: nil)
      grain = payload.to_s
      payloads = {}
      roots = {}
      leaf_children.each do |child|
        ref = child.attributes["source_id"].to_s
        next if keys && !keys.include?(ref)
        next if ref.empty?

        xml = child.attributes["presentation_xml"].to_s
        xml_path = !xml.empty? && File.file?(xml) ? xml : nil
        model = compiled_model(child)
        next if model.nil? && xml_path.nil?

        model ||= document_model(xml_path, flavor: child.attributes["flavor"].to_s)
        payloads[ref] = grain == "sections" ? sections_model(model) : model
        root = xml_path ? File.dirname(xml_path) : child.attributes["base_dir"].to_s
        roots[ref] = root unless root.empty?
      end
      [payloads, roots]
    end

    # the presentation model a compiled leaf carries (compile-documents
    # parses the presentation XML once per leaf and keeps the model)
    def compiled_model(child)
      content = child.content
      content.is_a?(Lutaml::Model::Serializable) ? content : nil
    end

    def sections_model(root)
      if root.class.attributes.key?(:sections) && root.sections
        root.sections
      else
        root
      end
    end

    # the leaf's presentation model read from its presentation XML in the
    # flavor the compile step recorded on the leaf's output attributes
    # (the compile default when the document declares none)
    def document_model(xml_path, sections: false, flavor: nil)
      xml = File.read(xml_path)
      name = flavor.to_s
      name = "standoc" if name.empty?
      step = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
      root = step.flavor_class(name).from_xml(xml)
      sections ? sections_model(root) : root
    end

    # the compiled children of the html sets (one per leaf document)
    def leaf_children
      sets = Array(inputs.fetch("html"))
      %w[schema_html schema_documents schema_sets].each do |port|
        sets += Array(inputs[port]) if inputs.key?(port)
      end
      sets.uniq { |set| [set.id.to_s, set.kind.to_s] }.flat_map do |set|
        set.kind.to_s == "metanorma:html-set@1" ? Array(set.children) : [set]
      end
    end

    # Restore the EXPRESS-G figure copies a leaf compile staged from their
    # snapshots before the site/PDF pass reads them: the source imagesdir
    # copies are cleaned when a staging leg ends, while the compiled leaf
    # carries the snapshot records. An absolute-path figure source that
    # the site builder externalizes or the PDF renderer embeds must exist
    # on disk when the payload is rendered (#131, #145). The restored
    # copies are recorded in the build manifest and removed when the
    # build ends.
    def restore_staged_figures!
      leaf_children.each do |child|
        StagedFigures.restore(child.attributes)
      end
    end

    # the leaf presentation XMLs keyed by the leaf's target id
    def presentation_xmls
      leaf_children.each_with_object({}) do |child, map|
        ref = child.attributes["source_id"].to_s
        xml = child.attributes["presentation_xml"].to_s
        map[ref] = xml unless ref.empty? || xml.empty?
      end
    end

    # the flavors of the leaf presentation XMLs keyed by the leaf's target id
    def presentation_flavors
      leaf_children.each_with_object({}) do |child, map|
        ref = child.attributes["source_id"].to_s
        flavor = child.attributes["flavor"].to_s
        map[ref] = flavor unless ref.empty? || flavor.empty?
      end
    end

    # the base directories (asset roots) of the leaf presentation XMLs
    # keyed by the leaf's target id
    def presentation_base_dirs
      leaf_children.each_with_object({}) do |child, map|
        ref = child.attributes["source_id"].to_s
        base = child.attributes["base_dir"].to_s
        map[ref] = base unless ref.empty? || base.empty?
      end
    end
  end
end
