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
      require "metanorma-iho"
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
    # A leaf that is one section of a larger publication (S-4's loose-leaf
    # booklets) is payloaded as the document's sections: the page carries
    # the section's native content, not the booklet's standalone cover,
    # boilerplate and contents page. A leaf that is itself the node (a
    # part's whole document) is payloaded as the document root.
    # Returns the payloads and their roots (the assets directories).
    def leaf_payloads
      section_refs = leaf_refs_by_kind("section", "annex")
      payloads = {}
      roots = {}
      leaf_children.each do |child|
        ref = child.attributes["source_id"].to_s
        xml = child.attributes["presentation_xml"].to_s
        next if ref.empty? || xml.empty? || !File.file?(xml)

        payloads[ref] = document_model(xml, sections: section_refs.include?(ref))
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

    def document_model(xml_path, sections: false)
      xml = File.read(xml_path)
      flavor = xml[/\bflavor="([^"]+)"/, 1] || "standoc"
      step = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
      root = step.flavor_class(flavor).from_xml(xml)
      sections && root.respond_to?(:sections) && root.sections ? root.sections : root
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
  end
end
