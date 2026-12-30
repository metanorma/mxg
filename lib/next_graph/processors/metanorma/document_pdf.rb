# frozen_string_literal: true

require "fileutils"

module NextGraph
  class MetanormaProcessor < Processor
    # One document's own PDF: the document's compiled presentation XML
    # converted through the profile's XSL-FO stylesheet (mn2pdf) — no
    # envelope, no id rewriting: the document's publication as compiled.
    # A flat collection's per-entry PDF deliverable renders each document
    # this way, identical to the document's own PDF output.
    class DocumentPdf
      def initialize(xml_path:, stylesheet:, work_dir:, asset_path: nil,
                     flavor: nil)
        @xml_path = xml_path.to_s
        @stylesheet = stylesheet.to_s
        @work_dir = work_dir.to_s
        @asset_path = asset_path
        @flavor = flavor.to_s
      end

      attr_reader :xml_path, :stylesheet, :work_dir

      def pdf
        require "metanorma"

        FileUtils.mkdir_p(work_dir)
        pdf_path = File.join(work_dir, "document.pdf")
        PdfRender.new(stylesheet: stylesheet, flavor: @flavor,
                      asset_path: asset_path, fonts: presentation_fonts)
          .convert(xml_path: xml_path, pdf_path: pdf_path)
        raise GraphActionError, "document PDF: PDF not produced at #{pdf_path}" unless File.exist?(pdf_path)

        File.binread(pdf_path)
      end

      private

      def asset_path
        @asset_path.to_s.empty? ? File.dirname(File.expand_path(xml_path)) : @asset_path.to_s
      end

      def presentation_fonts
        return [] if @flavor.empty?

        require "metanorma/document"
        require "metanorma/mirror/output/pipeline"
        MetanormaFlavors.load_document_classes([@flavor])
        parser = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
        root = parser.flavor_class(@flavor).from_xml(
          File.read(xml_path, encoding: "UTF-8"),
        )
        PdfRender.presentation_fonts(root)
      end
    end
  end
end
