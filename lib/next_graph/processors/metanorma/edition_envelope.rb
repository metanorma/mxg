# frozen_string_literal: true

require "fileutils"
require "json"

module NextGraph
  class MetanormaProcessor < Processor
    # The complete-edition envelope: the leaf documents of one PDF route
    # (the collection pipeline's view entries, in structural order) composed
    # into one Metanorma document model and serialized through the model's
    # own XML mapping (`to_xml`) — no DOM surgery. The composition is the
    # Metanorma document model of the leaf's flavor:
    #
    # - the collection's Relaton record supplies the bibliography identity
    #   (title, primary identifier, edition) over the first leaf's bibdata,
    #   whose flavor contributors, dates and logo stay;
    # - a preface carries the table-of-contents placeholder clause the
    #   flavor's XSL expands into the edition's table of contents;
    # - the body is one clause per part carrying one clause per leaf with
    #   the leaf model's own sections (a leaf that is itself a part is that
    #   clause; a flat collection with no part crumb places its leaf clauses
    #   directly under the sections);
    # - every leaf element id is qualified by the leaf's entry id on the
    #   model (its targets and semx-ids follow), so the merged edition's ids
    #   stay unique;
    # - leaf annexes are carried as the edition's annexes — the schema's
    #   document-level position — with the same qualified ids.
    #
    # The composed model serializes schema-shaped through its flavor's XML
    # mapping and renders through the flavor's XSL-FO stylesheet (mn2pdf).
    class EditionEnvelope
      Leaf = Struct.new(:entry, :root, :sections_children, :annexes,
                        keyword_init: true)
      Group = Struct.new(:part, :leaves, keyword_init: true)

      def initialize(entries:, xmls:, bibdata:, stylesheet:, work_dir:,
                     flavors: {}, asset_path: nil)
        @entries = Array(entries)
        @xmls = xmls || {}
        @bibdata = bibdata
        @stylesheet = stylesheet.to_s
        @work_dir = work_dir.to_s
        @flavors = flavors || {}
        @asset_path = (asset_path || work_dir).to_s
        @source_fonts = []
      end

      attr_reader :entries

      def pdf
        require "metanorma"

        FileUtils.mkdir_p(@work_dir)
        xml_path = File.join(@work_dir, "edition.presentation.xml")
        pdf_path = File.join(@work_dir, "edition.pdf")
        write_xml(xml_path)
        PdfRender.new(stylesheet: @stylesheet, flavor: edition_flavor,
                      asset_path: @asset_path, fonts: @source_fonts)
          .convert(xml_path: xml_path, pdf_path: pdf_path)
        raise GraphActionError, "edition envelope: PDF not produced at #{pdf_path}" unless File.exist?(pdf_path)

        File.binread(pdf_path)
      end

      # the composed presentation XML document, serialized from the model
      def xml
        require "metanorma/document"
        require "metanorma/mirror/output/pipeline"

        leaves = @entries.filter_map { |entry| leaf_for(entry) }
        raise GraphActionError, "edition envelope: no compiled leaf documents" if leaves.empty?

        @source_fonts = leaves.flat_map do |leaf|
          PdfRender.presentation_fonts(leaf.root)
        end.uniq
        first = leaves.first
        root = first.root
        root.bibdata = collection_bibdata(root.bibdata)
        root.preface = toc_preface(root, first)
        assign_sections(root, compose_sections(root, leaves))
        root.annex = leaf_annexes(leaves) if root.class.attributes.key?(:annex)

        # escape_entities: true writes literal character data: without it
        # lutaml's legacy default passes any entity-like text (&Alpha;
        # from a corpus character-name table) through raw, and the
        # edition XML is not well formed for the XSLT/FO parser.
        root.to_xml(declaration: true, encoding: "UTF-8",
                    escape_entities: true)
      end

      private

      # Compose the edition XML and write it to +xml_path+. The composition
      # holds every leaf document model, the composed edition model and its
      # serialized XML in memory at once (several GB for a full collection),
      # while the PDF render spawns a JVM with its own heap; running both in
      # one process adds their peaks. Where the platform can fork, the
      # composition runs in a child process that exits with its heap before
      # the renderer starts, so the process tree holds only one peak at a
      # time. The child hands its source-font list back in a sidecar file.
      def write_xml(xml_path)
        fonts_path = File.join(@work_dir, "edition.presentation.fonts.json")
        if ProcessIsolation.forkable?
          compose_in_child(xml_path, fonts_path)
          @source_fonts = JSON.parse(File.read(fonts_path)) if File.file?(fonts_path)
        else
          File.write(xml_path, xml)
        end
      end

      def compose_in_child(xml_path, fonts_path)
        status = ProcessIsolation.run do
          compose_child(xml_path, fonts_path)
        end
        return if status.success?

        raise GraphActionError,
              "edition envelope: composing the edition XML failed " \
              "(child exit status #{status.to_i})"
      rescue ProcessIsolation::Unavailable
        File.write(xml_path, xml)
      end

      def compose_child(xml_path, fonts_path)
        File.write(xml_path, xml)
        File.write(fonts_path, JSON.generate(Array(@source_fonts)))
        exit!(0)
      rescue Exception => e # rubocop:disable Lint/RescueException
        warn "edition envelope: #{e.class}: #{e.message}"
        exit!(1)
      end

      def edition_flavor
        @entries.each do |entry|
          flavor = flavor_for(entry)
          return flavor unless flavor.empty?
        end
        ""
      end

      # --- leaves ----------------------------------------------------------

      def leaf_for(entry)
        path = xml_path_for(entry)
        return nil if path.nil?

        root = parse_leaf(path, flavor_for(entry))
        leaf = Leaf.new(entry: entry, root: root, sections_children: [],
                        annexes: [])
        qualify_leaf!(leaf)
        leaf
      end

      def xml_path_for(entry)
        ref = entry.payload&.ref.to_s
        path = ref.empty? ? nil : @xmls[ref]
        path ||= @xmls[entry.id.to_s]
        path && File.file?(path) ? path : nil
      end

      def flavor_for(entry)
        ref = entry.payload&.ref.to_s
        flavor = ref.empty? ? "" : @flavors[ref].to_s
        flavor = @flavors[entry.id.to_s].to_s if flavor.empty?
        flavor
      end

      def parse_leaf(path, flavor)
        flavor = "standoc" if flavor.to_s.empty?
        MetanormaFlavors.load_document_classes([flavor])
        parser = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
        parser.flavor_class(flavor).from_xml(File.read(path))
      end

      # --- bibliography ----------------------------------------------------

      # the collection record as the edition's bibliography identity: the
      # publication's title and primary identifier replace the leaf's, and
      # the edition number is the collection's; the leaf's remaining
      # bibdata (contributors, dates, logo) stays.
      def collection_bibdata(bibdata)
        if bibdata.nil?
          raise GraphActionError, "edition envelope: the leaf document has no bibdata"
        end
        if @bibdata.nil?
          raise GraphActionError, "edition envelope: the collection has no Relaton record (bibdata)"
        end

        replace_titles(bibdata)
        replace_identifiers(bibdata)
        replace_edition(bibdata)
        bibdata
      end

      def replace_titles(bibdata)
        titles = Array(@bibdata.title)
        main = titles.find { |title| title.type.to_s == "title-intro" } ||
               titles.find { |title| title.type.to_s == "title-main" } ||
               titles.first
        return if main.nil?

        title = main.dup
        title.type = "main"
        bibdata.title = [title]
      end

      def replace_identifiers(bibdata)
        identifiers = Array(@bibdata.docidentifier)
        primary = identifiers.find(&:primary) || identifiers.first
        return if primary.nil?

        identifier = primary.dup
        identifier.type = primary.type.to_s
        identifier.primary = true
        assign_identifier_content(identifier, primary.content.to_s)
        bibdata.docidentifier = [identifier]
      end

      # a flavor's Docidentifier content setter may parse the identifier with
      # its pubid grammar after assigning the content; a collection
      # identifier outside that grammar (an "(all parts)" spelling) parses
      # to no pubid but keeps its content — the rendered identifier is the
      # collection record's text.
      def assign_identifier_content(identifier, content)
        identifier.content = content
      rescue StandardError
        nil
      end

      def replace_edition(bibdata)
        edition = Array(@bibdata.edition).first
        return if edition.nil?

        existing = Array(bibdata.edition).first
        if existing
          existing.content = edition.content.to_s
          bibdata.edition = existing
          return
        end

        copy = edition.dup
        copy.content = edition.content.to_s
        number = edition.number.to_s
        copy.number = number unless number.empty?
        bibdata.edition = copy
      end

      # --- table of contents -------------------------------------------------

      # the edition's preface holds the table-of-contents placeholder: the
      # first leaf's toc clause when it has one (its localized title and id),
      # else a fresh contents clause the flavor's XSL fills.
      def toc_preface(root, first)
        unless root.class.attributes.key?(:preface)
          raise GraphActionError, "edition envelope: the document model has no preface for the table of contents"
        end

        preface_class = root.class.attributes[:preface].type
        preface = preface_class.new
        toc = inherited_toc_clause(root) || built_toc_clause(preface_class, first)
        attach_named(preface, "clause", toc)
        preface
      end

      def inherited_toc_clause(root)
        preface = root.preface
        return nil if preface.nil?

        preface.class.mappings_for(:xml).elements.each do |rule|
          next unless rule.name.to_s == "clause"
          next unless preface.class.attributes.key?(rule.to)

          Array(preface.public_send(rule.to)).each do |child|
            return child if scalar_attribute(child, :type).to_s == "toc"
          end
        end
        nil
      end

      def built_toc_clause(preface_class, first)
        rule = preface_class.mappings_for(:xml).elements.find do |item|
          item.name.to_s == "clause"
        end
        clause_class = rule && preface_class.attributes[rule.to]&.type
        if clause_class.nil?
          raise GraphActionError, "edition envelope: the preface model declares no clause for the table of contents"
        end

        clause = clause_class.new
        clause.type = "toc"
        clause.id = "#{first.entry.id}--contents"
        fmt_title_class = clause_class.attributes[:fmt_title]&.type
        if fmt_title_class
          fmt_title = fmt_title_class.new(depth: "1", text: ["Contents"])
          attach_named(clause, "fmt-title", fmt_title)
        end
        clause
      end

      # --- body --------------------------------------------------------------

      def assign_sections(root, sections)
        root.sections = if root.class.attributes[:sections].collection?
                          [sections]
                        else
                          sections
                        end
      end

      def compose_sections(root, leaves)
        sections = sections_of(root)
        raise GraphActionError, "edition envelope: the document model has no sections" if sections.nil?

        sections_class = sections.class
        clause_class = sections_class.attributes[:clause]&.type
        if clause_class.nil?
          raise GraphActionError, "edition envelope: #{sections_class} declares no clause model"
        end

        composed = sections_class.new
        part_groups(leaves).each do |group|
          place_group(composed, clause_class, group)
        end
        composed
      end

      def sections_of(root)
        value = root.sections
        value.is_a?(Array) ? value.first : value
      end

      # the leaves grouped by their part (the breadcrumb's part ancestor), in
      # structural order; a leaf with no part crumb is its own group and is
      # placed directly under the sections.
      def part_groups(leaves)
        groups = []
        leaves.each do |leaf|
          crumb = part_crumb(leaf.entry)
          if crumb.nil?
            groups << Group.new(part: nil, leaves: [leaf])
            next
          end
          key = [crumb.id.to_s, crumb.title.to_s]
          group = groups.find do |item|
            item.part && [item.part.id.to_s, item.part.title.to_s] == key
          end
          if group
            group.leaves << leaf
          else
            groups << Group.new(part: crumb, leaves: [leaf])
          end
        end
        groups
      end

      def part_crumb(entry)
        Array(entry.breadcrumb).reverse.find { |crumb| crumb.kind.to_s == "part" }
      end

      def place_group(sections, clause_class, group)
        if group.part.nil?
          attach_named(sections, "clause",
                       leaf_clause(clause_class, group.leaves.first))
          return
        end
        if group.leaves.length == 1 &&
           group.part.id.to_s == group.leaves.first.entry.id.to_s
          leaf = group.leaves.first
          attach_named(sections, "clause",
                       leaf_clause(clause_class, leaf,
                                   id: group.part.id, title: group.part.title))
          return
        end

        part = clause_node(clause_class, group.part.id, group.part.title)
        group.leaves.each do |leaf|
          attach_named(part, "clause", leaf_clause(clause_class, leaf))
        end
        attach_named(sections, "clause", part)
      end

      def leaf_clause(clause_class, leaf, id: nil, title: nil)
        clause = clause_node(clause_class, id || leaf.entry.id,
                             title || leaf.entry.title)
        leaf.sections_children.each do |element_name, child|
          attach_named(clause, element_name, child)
        end
        clause
      end

      def clause_node(clause_class, id, title)
        clause = clause_class.new
        clause.id = id.to_s unless id.to_s.empty?
        title_class = clause_class.attributes[:title]&.type
        if title_class
          attach_named(clause, "title", title_class.new(text: [title.to_s]))
        end
        clause
      end

      # the leaf's section children as [element name, model] in source
      # (document) order
      def leaf_section_children(leaf)
        sections = sections_of(leaf.root)
        return [] if sections.nil?

        ordered_children(sections)
      end

      def ordered_children(container)
        Metanorma::Document::Sts::Transformer::SourceOrder
          .entries(container)
          .filter_map do |attr, child|
            next if child.is_a?(String)

            name = element_name_for(container.class, attr)
            [name, child] if name
          end
      end

      def element_name_for(model_class, attr)
        rule = model_class.mappings_for(:xml).elements.find do |item|
          item.to == attr
        end
        rule&.name&.to_s
      end

      # qualify the ids of every section child and annex of one leaf
      # together, so references between the leaf's own sections and annexes
      # follow the qualification
      def qualify_leaf!(leaf)
        children = leaf_section_children(leaf)
        annexes = leaf.root.class.attributes.key?(:annex) ? Array(leaf.root.annex) : []
        qualify_ids(children.map(&:last) + annexes, leaf.entry.id.to_s)
        leaf.sections_children = children
        leaf.annexes = annexes
      end

      def leaf_annexes(leaves)
        leaves.flat_map(&:annexes)
      end

      def attach_named(parent, element_name, child)
        Metanorma::Document::OrderedChildren.attach(parent, element_name, child)
      rescue ArgumentError => e
        raise GraphActionError,
              "edition envelope: cannot place #{element_name} in #{parent.class}: #{e.message}"
      end

      # --- id uniqueness -----------------------------------------------------

      # Leaf documents were compiled independently: their generated ids
      # (clauses, tables, figures, bibliography entries) repeat across
      # leaves, and the merged edition needs unique ids. Every leaf id is
      # qualified by the leaf's entry id on the model; the leaf's own
      # targets and semx-ids follow.
      def qualify_ids(roots, leaf)
        roots = Array(roots)
        walker = Metanorma::Document::SiteModel::ModelWalker
        nodes = roots.flat_map { |root| walker.each_node(root).to_a }
        nodes = nodes.uniq(&:object_id)
        items = roots.flat_map { |root| walker.each_reference_item(root).to_a }
        items = items.uniq(&:object_id)
        ids = {}
        nodes.each do |model|
          value = id_value(model)
          ids[value] = "#{leaf}--#{value}" unless value.nil? || value.empty?
        end
        items.each do |item|
          value = reference_id(item)
          ids[value] ||= "#{leaf}--#{value}" unless value.nil? || value.empty?
        end
        nodes.each do |model|
          value = id_value(model)
          assign_scalar(model, :id, ids[value]) if value && ids.key?(value)
          %i[target target_attr semx_id].each do |name|
            replacement = ids[scalar_attribute(model, name)]
            assign_scalar(model, name, replacement) if replacement
          end
        end
        qualify_reference_items(items, ids)
        nodes
      end

      # Bibliography entries deserialize to Relaton item data rather than a
      # document model node, so the walk above never reaches them: their id
      # and citation anchor follow the same qualification as the references
      # element that carries them.
      def qualify_reference_items(items, ids)
        items.each do |item|
          value = reference_id(item)
          next unless value && ids.key?(value)

          qualified = ids[value]
          item.id = qualified
          next unless item.is_a?(Metanorma::Document::ReferenceItemData)

          item.anchor = qualified unless item.anchor.to_s.empty?
        end
      end

      def reference_id(item)
        value = item.id
        value.nil? || value.to_s.empty? ? nil : value.to_s
      end

      def id_value(model)
        return nil unless xml_attribute?(model, :id)

        scalar_attribute(model, :id)
      end

      def xml_attribute?(model, name)
        return false unless model.is_a?(Lutaml::Model::Serializable)

        mappings = model.class.mappings_for(:xml)
        mappings && mappings.attributes.any? { |rule| rule.to == name }
      end

      def scalar_attribute(model, name)
        return nil unless model.is_a?(Lutaml::Model::Serializable)
        return nil unless model.class.attributes.key?(name)

        value = model.public_send(name)
        return nil if value.is_a?(Lutaml::Model::Serializable) || value.is_a?(Array)

        value.to_s
      end

      def assign_scalar(model, name, value)
        return unless model.class.attributes.key?(name)

        model.public_send("#{name}=", value)
      end
    end
  end
end
