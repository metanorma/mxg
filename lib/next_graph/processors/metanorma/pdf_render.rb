# frozen_string_literal: true

module NextGraph
  class MetanormaProcessor < Processor
    # One presentation-XML to PDF conversion through mn2pdf with the PDF
    # publication's XSL parameters:
    #
    # - a profile stylesheet that is a flavor's `pdf-stylesheet-override`
    #   (the PDFA taste's pdfa.xsl) is merged over the base flavor's PDF
    #   stylesheet: mn2pdf takes the base as the main stylesheet and the
    #   flavor's file as the override (`--xsl-file-override`); a complete
    #   stylesheet is its own main stylesheet with no override;
    # - the flavor's font manifest (its declared typefaces and script
    #   fallbacks overlaid with the document's own presentation fonts)
    #   configures mn2pdf's fonts and supplies the stylesheet's `$font_*`
    #   XSL variables — a stylesheet referencing `$font_noto_sans` (the
    #   PDFA stylesheet) fails in the XSL compiler without it;
    # - the asset base path anchors the relative assets of the XML.
    class PdfRender
      # The [main, override] XSL stylesheets for a profile stylesheet under
      # a flavor.
      def self.stylesheets(stylesheet:, flavor: nil)
        new(stylesheet: stylesheet, flavor: flavor).stylesheets
      end

      def initialize(stylesheet:, flavor: nil, asset_path: nil)
        @stylesheet = stylesheet.to_s
        @flavor = flavor.to_s
        @asset_path = asset_path.to_s
      end

      def stylesheets
        @stylesheets ||= resolve_stylesheets
      end

      def convert(xml_path:, pdf_path:, document_xml:)
        require "metanorma"

        main, override = stylesheets
        Metanorma::Output::XslfoPdf.new.convert(
          xml_path, pdf_path, main, mn2pdf_options(document_xml, override),
        )
      end

      private

      def mn2pdf_options(document_xml, override)
        options = { "--param baseassetpath=" => @asset_path }
        options["--xsl-file-override"] = override if override
        manifest = font_manifest(document_xml)
        options[:font_manifest] = manifest if manifest && !manifest.empty?
        options
      end

      def resolve_stylesheets
        config, directory = flavor_source
        override = override_path(config, directory)
        return [@stylesheet, nil] unless override &&
                                          same_file?(override, @stylesheet)

        base = base_stylesheet(config&.base_flavor.to_s)
        if base.nil?
          raise GraphActionError,
                "PDF render: stylesheet #{@stylesheet.inspect} is the " \
                "#{@flavor.inspect} flavor's pdf-stylesheet-override, but " \
                "base flavor #{config&.base_flavor.inspect} resolves no PDF " \
                "stylesheet"
        end
        [base, @stylesheet]
      end

      def flavor_source
        return [nil, nil] if @flavor.empty?

        taste = taste_config(@flavor)
        if taste
          directory = taste.directory.to_s
          return [taste, directory.empty? ? nil : File.expand_path(directory)]
        end
        data = flavor_data(@flavor)
        config = data&.config
        directory = data&.directory.to_s
        [config, directory.empty? ? nil : File.expand_path(directory)]
      end

      def taste_config(flavor)
        return nil unless defined?(Metanorma::TasteRegister)

        Metanorma::TasteRegister.get_config(flavor)
      rescue StandardError
        nil
      end

      def flavor_data(flavor)
        processor = processor_for(flavor)
        processor&.respond_to?(:flavor_data) ? processor.flavor_data : nil
      end

      def override_path(config, directory)
        name = config&.base_override&.filename_attributes&.pdfstylesheet_override.to_s
        return nil if name.empty? || directory.nil?

        File.expand_path(name, directory)
      end

      def base_stylesheet(base_flavor)
        return nil if base_flavor.empty?

        processor = processor_for(base_flavor)
        return nil if processor.nil?

        mod = processor_module(processor)
        config = mod&.respond_to?(:configuration) ? mod.configuration : nil
        path = config&.respond_to?(:pdf_stylesheet) ? config.pdf_stylesheet.to_s : ""
        path.empty? || !File.file?(path) ? nil : path
      rescue StandardError
        nil
      end

      def processor_module(processor)
        names = processor.class.name.to_s.split("::")
        return nil if names.length < 2

        names[0..-2].reduce(Object) { |mod, name| mod.const_get(name) }
      rescue NameError
        nil
      end

      def processor_for(flavor)
        MetanormaFlavors.load_document_classes([flavor])
        canonical = Metanorma::Core::FlavorLoader.taste2flavor(flavor.to_sym)
        registry = Metanorma::Registry.instance
        registry.find_processor(canonical) || registry.find_processor(flavor.to_sym)
      end

      def font_manifest(content)
        return nil if @flavor.empty?

        processor = processor_for(@flavor)
        return nil if processor.nil?

        source = declared_source_fonts(content)
        return nil unless Metanorma::Util::FontistHelper.has_custom_fonts?(
          processor, source, {}, taste: @flavor,
        )

        Metanorma::Util::FontistHelper.location_manifest(
          processor, source, taste: @flavor, continue_without_fonts: true,
        )
      end

      def declared_source_fonts(content)
        fonts = content.to_s.scan(%r{<fonts>([^<]*)</fonts>}).flatten.uniq.join(";")
        fonts.empty? ? {} : { fonts: fonts }
      end

      def same_file?(first, second)
        File.expand_path(first) == File.expand_path(second)
      end
    end
  end
end
