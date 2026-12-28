# frozen_string_literal: true

require "fileutils"
require "moxml"
require "tmpdir"

module NextGraph
  class MetanormaProcessor < Processor
    # The complete-edition envelope: the leaf documents of one PDF route
    # (the collection pipeline's view entries, in structural order) composed
    # into one presentation XML document — the collection's bibliographic
    # record as the bibdata, one clause per part, one clause per leaf
    # document carrying the leaf's own sections — and rendered through the
    # flavor's XSL-FO stylesheet (mn2pdf). The hierarchy is the collection
    # graph's: the part comes from the entry's breadcrumb, the leaf's
    # sections are copied as they were compiled.
    class EditionEnvelope
      def initialize(entries:, xmls:, bibdata:, stylesheet:, work_dir:)
        @entries = Array(entries)
        @xmls = xmls
        @bibdata = bibdata
        @stylesheet = stylesheet
        @work_dir = work_dir
      end

      def pdf
        require "metanorma"

        FileUtils.mkdir_p(@work_dir)
        xml_path = File.join(@work_dir, "edition.presentation.xml")
        pdf_path = File.join(@work_dir, "edition.pdf")
        File.write(xml_path, xml)
        Metanorma::Output::XslfoPdf.new.convert(
          xml_path, pdf_path, @stylesheet, { "--param baseassetpath=" => @work_dir },
        )
        raise GraphActionError, "edition envelope: PDF not produced at #{pdf_path}" unless File.exist?(pdf_path)

        File.binread(pdf_path)
      end

      # the merged presentation XML document
      def xml
        base = parse(first_xml)
        root = base.root
        rewrite_bibdata(root)
        remove(root, "preface")
        sections = root.elements.find { |e| e.name == "sections" }
        raise GraphActionError, "edition envelope: no <sections> in #{first_xml}" unless sections

        sections.elements.to_a.each(&:remove)
        part_groups.each do |part_title, entries|
          part_clause = clause(base, part_id(entries.first), part_title)
          sections.add_child(part_clause)
          entries.each do |entry|
            leaf_clause = clause(base, entry.id, entry.title.to_s)
            part_clause.add_child(leaf_clause)
            Array(leaf_xml(entry)).each { |node| leaf_clause.add_child(node) }
          end
        end
        declaration(base) + root.to_xml
      end

      private

      # the entries grouped by their part (the breadcrumb's part ancestor),
      # in structural order
      def part_groups
        @entries.each_with_object([]) do |entry, groups|
          part = Array(entry.breadcrumb).reverse.find { |crumb| crumb.kind.to_s == "part" }
          title = part&.title.to_s
          title = "Part #{entry.ancestors.join(' ')}" if title.empty? && entry.ancestors.to_a.any?
          group = groups.find { |t, _| t == title }
          group ? group[1] << entry : groups << [title, [entry]]
        end
      end

      def part_id(entry)
        Array(entry.breadcrumb).reverse.find { |crumb| crumb.kind.to_s == "part" }&.id.to_s
      end

      def first_xml
        @xmls[@entries.first.payload&.ref.to_s] || @xmls.values.first
      end

      def leaf_xml(entry)
        path = @xmls[entry.payload&.ref.to_s] || @xmls[entry.id.to_s]
        return [] unless path

        doc = parse(path)
        sections = doc.root.elements.find { |e| e.name == "sections" }
        nodes = sections ? sections.elements.to_a : []
        nodes = (nodes + annexes_of(doc)).map(&:clone)
        qualify_ids(nodes, entry.id.to_s)
        nodes
      end

      # the leaf documents were compiled independently: their generated
      # element ids (tables, clauses, figures) repeat across leaves, and the
      # merged edition requires unique ids. Every leaf's ids are qualified
      # by the leaf's entry id; references within the leaf follow.
      def qualify_ids(nodes, leaf)
        elements = nodes.flat_map { |node| [node] + descendants(node) }
        ids = elements.each_with_object({}) do |element, map|
          value = element["id"].to_s
          map[value] = "#{leaf}--#{value}" unless value.empty?
        end
        elements.each do |element|
          element["id"] = ids[element["id"].to_s] if element["id"]
          %w[target semx-id].each do |name|
            replacement = ids[element[name].to_s]
            element[name] = replacement if replacement
          end
        end
      end

      def descendants(element)
        element.elements.to_a.flat_map { |child| [child] + descendants(child) }
      end

      def annexes_of(doc)
        doc.root.elements.select { |e| e.name == "annex" }
      end

      def parse(path)
        Moxml.new(:leptris).parse(File.read(path))
      end

      def declaration(doc)
        doc.to_xml.split("?>", 2).first.to_s + "?>\n"
      end

      # the collection's record as the document's bibdata: the publication
      # title and identifier replace the leaf's; the part title goes
      def rewrite_bibdata(root)
        bibdata = root.elements.find { |e| e.name == "bibdata" }
        return unless bibdata

        titles = bibdata.elements.select { |e| e.name == "title" }
        titles.each(&:remove)
        main = @bibdata.title.find { |t| t.type.to_s == "title-intro" } ||
               @bibdata.title.find { |t| t.type.to_s == "title-main" } || @bibdata.title.first
        language = main&.language.to_s
        if main
          title = root.document.create_element("title")
          title["language"] = language unless language.empty?
          title["type"] = "main"
          title.text = main.content.to_s
          bibdata.add_child(title)
        end
        identifiers = bibdata.elements.select { |e| e.name == "docidentifier" }
        identifiers.each(&:remove)
        primary = @bibdata.docidentifier.find(&:primary) || @bibdata.docidentifier.first
        if primary
          identifier = root.document.create_element("docidentifier")
          identifier["type"] = primary.type.to_s unless primary.type.to_s.empty?
          identifier["primary"] = "true"
          identifier.text = primary.content.to_s
          bibdata.add_child(identifier)
        end
        edition = bibdata.elements.find { |e| e.name == "edition" }
        edition.text = @bibdata.edition.content.to_s if edition && @bibdata.edition&.content
      end

      def remove(root, name)
        root.elements.select { |e| e.name == name }.each(&:remove)
      end

      def clause(doc, id, title)
        element = doc.create_element("clause")
        element["id"] = id.to_s unless id.to_s.empty?
        heading = doc.create_element("title")
        heading.text = title.to_s
        element.add_child(heading)
        element
      end
    end
  end
end
