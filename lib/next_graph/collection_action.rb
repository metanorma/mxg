# frozen_string_literal: true

module NextGraph
  # The shared plumbing of the collection actions (metanorma.collection-site,
  # metanorma.collection-pdf): the rendering configuration file, the
  # document-collection pipeline over the graph the collection-graph step
  # built, and the per-leaf payloads read off the compiled HTML sets.
  module CollectionAction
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

    # emit the SiteModel through the output's site serializer, carrying the
    # content assets read from the payload roots
    def site_serializer_emit(model, configuration, name, roots)
      output = configuration.outputs.find { |item| item.name.to_s == name.to_s }
      raise GraphActionError, "collection configuration declares no output #{name.inspect}" unless output

      assets = payload_asset_files(model, roots)
      case output.kind.to_s
      when "site-spa"
        Metanorma::Document::SiteModel::SpaSerializer.new(
          model, asset_files: assets
        ).emit
      when "site-static"
        Metanorma::Document::SiteModel::StaticSerializer.new(
          model, asset_files: assets
        ).emit
      else
        raise GraphActionError, "metanorma.collection-site: output #{name.inspect} is kind " \
                                "#{output.kind.inspect}, not a site output"
      end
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
      result.diagnostics.select do |diagnostic|
        diagnostic.error? && diagnostic.code.to_s != "unresolved_internal_link"
      end
    end

    def report_unresolved_links(result)
      result.diagnostics.each do |diagnostic|
        next unless diagnostic.code.to_s == "unresolved_internal_link"

        puts "warning: #{diagnostic.message}"
      end
    end

    # a Relaton bibliographic record: the model when a step produced it,
    # the data source's YAML otherwise
    def relaton_record(model)
      require "relaton"

      return model.content if model.content.is_a?(Relaton::Bib::Bibdata)

      Relaton::Bib::Bibdata.from_yaml(File.read(model.path))
    end

    # the leaf payloads: each leaf's presentation XML loaded into its
    # typed Metanorma document model (the flavor's document root), keyed by
    # the leaf's target id — the collection node's payload reference; the
    # site model renders the content from the model and indexes its anchors.
    # The payload grain follows the node kind unless the site method's
    # `payload` arg selects it explicitly: a `document` leaf (or the
    # explicit `payload: document`) is payloaded as the whole document root
    # — bibdata, preface, sections, bibliography; a `section` or `annex`
    # leaf (or the explicit `payload: sections`) is payloaded as the
    # document's sections — the S-4 loose-leaf booklets' native content,
    # not the booklet's standalone cover, boilerplate and contents page.
    # Returns the payloads and their roots (the assets directories).
    def leaf_payloads(payload: nil)
      grain = payload.to_s
      section_refs = grain == "sections" ? nil : leaf_refs_by_kind("section", "annex")
      payloads = {}
      roots = {}
      leaf_children.each do |child|
        ref = child.attributes["source_id"].to_s
        xml = child.attributes["presentation_xml"].to_s
        next if ref.empty? || xml.empty? || !File.file?(xml)

        sections = grain == "document" ? false : (section_refs.nil? || section_refs.include?(ref))
        payloads[ref] = document_model(xml, sections: sections,
                                            flavor: child.attributes["flavor"].to_s)
        roots[ref] = File.dirname(xml)
      end
      [payloads, roots]
    end

    # the payload references of the collection nodes of the given kinds
    def leaf_refs_by_kind(*kinds)
      graph = inputs.fetch("graph").content
      Array(graph.nodes).filter_map do |node|
        next unless kinds.include?(node.kind.to_s)

        node.payload&.ref.to_s
      end
    end

    def document_model(xml_path, sections: false, flavor: nil)
      xml = File.read(xml_path)
      name = flavor.to_s
      name = xml[/\bflavor="([^"]+)"/, 1].to_s if name.empty?
      name = "standoc" if name.empty?
      step = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
      root = step.flavor_class(name).from_xml(xml)
      if sections && root.class.attributes.key?(:sections) && root.sections
        root.sections
      else
        root
      end
    end

    # the compiled children of the html sets (one per leaf document)
    def leaf_children
      Array(inputs.fetch("html")).flat_map do |set|
        set.kind.to_s == "metanorma:html-set@1" ? Array(set.children) : [set]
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
