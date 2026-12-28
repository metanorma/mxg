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
      def initialize(xml_path:, stylesheet:, work_dir:, asset_path: nil)
        @xml_path = xml_path.to_s
        @stylesheet = stylesheet.to_s
        @work_dir = work_dir.to_s
        @asset_path = asset_path
      end

      attr_reader :xml_path, :stylesheet, :work_dir

      def pdf
        require "metanorma"

        FileUtils.mkdir_p(work_dir)
        pdf_path = File.join(work_dir, "document.pdf")
        Metanorma::Output::XslfoPdf.new.convert(
          xml_path, pdf_path, stylesheet,
          { "--param baseassetpath=" => asset_path },
        )
        raise GraphActionError, "document PDF: PDF not produced at #{pdf_path}" unless File.exist?(pdf_path)

        File.binread(pdf_path)
      end

      private

      def asset_path
        @asset_path.to_s.empty? ? File.dirname(File.expand_path(xml_path)) : @asset_path.to_s
      end
    end
  end
end
