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
      # The mn2pdf JVM options set here when the caller did not set
      # JAVA_OPTS: the renderer lays out the whole document in memory and
      # mn2pdf's 3g default runs out of heap near the final page of a
      # complete collection edition, while an uncapped heap lets the JVM
      # grow far past what the layout needs. A 5g cap completes the
      # 43-part SRL edition with a peak JVM RSS of about 6.1GB; the XML
      # entity limits lift the JDK defaults a large presentation XML
      # exceeds.
      DEFAULT_JAVA_OPTS = "-Xss10m -Xmx5g -Djava.awt.headless=true " \
                          "-Djdk.xml.maxGeneralEntitySizeLimit=0 " \
                          "-Djdk.xml.totalEntitySizeLimit=0"

      # The document's own fonts from the parsed presentation metadata
      # (`<metanorma-extension><presentation-metadata><fonts>`).
      def self.presentation_fonts(root)
        return [] unless root.class.attributes.key?(:metanorma_extension)

        extension = root.metanorma_extension
        metadata = extension&.presentation_metadata
        Array(metadata&.fonts).map(&:to_s).reject(&:empty?).uniq
      end

      # The [main, override] XSL stylesheets for a profile stylesheet under
      # a flavor.
      def self.stylesheets(stylesheet:, flavor: nil)
        new(stylesheet: stylesheet, flavor: flavor).stylesheets
      end

      def initialize(stylesheet:, flavor: nil, asset_path: nil, fonts: nil)
        @stylesheet = stylesheet.to_s
        @flavor = flavor.to_s
        @asset_path = asset_path.to_s
        @fonts = Array(fonts).map(&:to_s).reject(&:empty?).uniq
      end

      def stylesheets
        @stylesheets ||= resolve_stylesheets
      end

      def convert(xml_path:, pdf_path:)
        require "metanorma"

        main, override = stylesheets
        with_java_opts do
          Metanorma::Output::XslfoPdf.new.convert(
            xml_path, pdf_path, main, mn2pdf_options(override),
          )
        end
      end

      private

      # Bound the mn2pdf JVM's heap unless the caller chose their own
      # JAVA_OPTS (mn2pdf reads its options from the environment). A
      # worker Ractor cannot write ENV, so it keeps mn2pdf's default.
      def with_java_opts
        previous = ENV["JAVA_OPTS"]
        return yield unless previous.to_s.strip.empty?
        return yield unless main_ractor?

        begin
          ENV["JAVA_OPTS"] = DEFAULT_JAVA_OPTS
          yield
        ensure
          ENV["JAVA_OPTS"] = previous
        end
      end

      def main_ractor?
        return true unless defined?(Ractor)
        return true unless Ractor.respond_to?(:main)

        Ractor.current == Ractor.main
      rescue StandardError
        true
      end

      def mn2pdf_options(override)
        options = { "--param baseassetpath=" => @asset_path }
        options["--xsl-file-override"] = override if override
        manifest = font_manifest
        options[:font_manifest] = manifest if manifest && !manifest.empty?
        options
      end

      def resolve_stylesheets
        require "metanorma"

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
        return [nil, nil] if data.nil?

        config = data.config
        directory = data.directory.to_s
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
        return nil unless processor.is_a?(::Metanorma::Processor)

        processor.flavor_data
      end

      def override_path(config, directory)
        name = config&.base_override&.filename_attributes&.pdfstylesheet_override.to_s
        return nil if name.empty? || directory.nil?

        File.expand_path(name, directory)
      end

      def base_stylesheet(base_flavor)
        return nil if base_flavor.empty?

        processor = processor_for(base_flavor)
        return nil unless processor.is_a?(::Metanorma::Generic::Processor)

        config = processor.configuration
        path = config.is_a?(::Metanorma::Generic::Configuration) ? config.pdf_stylesheet.to_s : ""
        path.empty? || !File.file?(path) ? nil : path
      rescue StandardError
        nil
      end

      def processor_for(flavor)
        MetanormaFlavors.load_document_classes([flavor])
        canonical = Metanorma::Core::FlavorLoader.taste2flavor(flavor.to_sym)
        registry = Metanorma::Registry.instance
        registry.find_processor(canonical) || registry.find_processor(flavor.to_sym)
      end

      def font_manifest
        return nil if @flavor.empty?

        processor = processor_for(@flavor)
        return nil if processor.nil?

        source = source_fonts
        return nil unless Metanorma::Util::FontistHelper.has_custom_fonts?(
          processor, source, {}, taste: @flavor,
        )

        Metanorma::Util::FontistHelper.location_manifest(
          processor, source, taste: @flavor, continue_without_fonts: true,
        )
      end

      def source_fonts
        @fonts.empty? ? {} : { fonts: @fonts.join(";") }
      end

      def same_file?(first, second)
        File.expand_path(first) == File.expand_path(second)
      end
    end
  end
end
