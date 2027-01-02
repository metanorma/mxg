# frozen_string_literal: true

require "fileutils"

module NextGraph
  module RuntimePath
    # The FO -> PDF runtime interface (#47): an XSL-FO 1.1 document plus its
    # assets and fonts is rendered to PDF bytes by a pluggable backend.
    #
    # The default backend is Arrolio's XSL-FO front end: when the `arrolio`
    # gem is installed, `Arrolio::Frontend::Fo.compile(fo_xml)` compiles the
    # document into a LayoutSpec plus flowables (unsupported elements,
    # properties and vendor extensions become typed ARO-FO-001/002/003
    # diagnostics), `Arrolio::Engine::Paged` lays out the pages and
    # `Arrolio::Renderer::Pdf` writes the PDF bytes. Without the gem the
    # backend is unavailable and rendering fails with a typed
    # `mxg:runtime/backend-unavailable` diagnostic; another backend can be
    # registered with `FoPdf.register`.
    #
    # `FoPdf.summary(fo_xml)` parses an FO document (Moxml/Leptris) and
    # counts the constructs the interface fixture exercises, so the fixture
    # and any real FO output can be checked before rendering.
    module FoPdf
      class Error < RuntimePath::Error
        DEFAULT_CODE = "mxg:runtime/fo-pdf-error"
      end

      # The result of one FO -> PDF render: the written PDF path and SHA-256,
      # the backend used and the backend's typed diagnostics.
      class Result
        attr_reader :pdf_path, :pdf_sha256, :backend, :diagnostics

        def initialize(pdf_path:, pdf_sha256:, backend:, diagnostics: [])
          @pdf_path = pdf_path
          @pdf_sha256 = pdf_sha256
          @backend = backend.to_s
          @diagnostics = Array(diagnostics)
        end

        def pdf
          File.binread(pdf_path)
        end

        def bytesize
          File.size(pdf_path)
        end

        def report
          {
            "backend" => backend,
            "pdf_path" => pdf_path,
            "pdf_sha256" => pdf_sha256,
            "bytes" => bytesize,
            "diagnostics" => diagnostics.map { |item| diagnostic_report(item) },
          }
        end

        private

        def diagnostic_report(item)
          return item if item.is_a?(Hash)
          return item.to_report if item.is_a?(GraphDiagnostic)
          return item.to_h if item.is_a?(Struct)

          { "message" => item.to_s }
        end
      end

      # The FO -> PDF backend interface: a backend renders an XSL-FO XML
      # string to a PDF file at +output_path+ and returns its diagnostics.
      class Backend
        def name
          raise NotImplementedError, "#{self.class}#name is not implemented"
        end

        def available?
          true
        end

        def render(fo_xml:, output_path:, assets_dir: nil, fonts: [])
          raise NotImplementedError, "#{self.class}#render is not implemented"
        end
      end

      # The Arrolio backend: `Arrolio::Frontend::Fo` + `Arrolio::Engine::Paged`
      # + `Arrolio::Renderer::Pdf`. Optional: available only when the arrolio
      # gem (and its engine/renderer) is installed in the Ruby bundle.
      class ArrolioFoBackend < Backend
        def name
          :arrolio
        end

        def available?
          return @available unless @available.nil?

          @available = begin
            require "arrolio"
            defined?(::Arrolio::Frontend::Fo) &&
              defined?(::Arrolio::Engine::Paged) &&
              defined?(::Arrolio::Renderer::Pdf)
          rescue LoadError
            false
          end
        end

        def render(fo_xml:, output_path:, assets_dir: nil, fonts: [])
          unless available?
            raise Error.new(
              "the Arrolio XSL-FO front end is not available in this Ruby bundle " \
              "(the arrolio gem is not installed); install arrolio or register " \
              "another FO->PDF backend with RuntimePath::FoPdf.register",
              code: "mxg:runtime/backend-unavailable",
            )
          end

          compiled = ::Arrolio::Frontend::Fo.compile(fo_xml)
          engine = ::Arrolio::Engine::Paged.new(
            layout_spec: compiled.layout_spec, flowables: compiled.flowables,
          )
          pages = engine.layout
          ::Arrolio::Renderer::Pdf.new.render(
            pages, io: output_path, layout_spec: compiled.layout_spec,
          )
          compiled.diagnostics
        end
      end

      # The construct summary of an XSL-FO 1.1 document: the elements and
      # features the FO->PDF interface must map or diagnose.
      class FoSummary
        attr_reader :page_masters, :page_sequences, :blocks, :tables, :lists,
                    :footnotes, :images, :links, :page_number_expressions,
                    :markers, :vendor_extensions, :writing_modes

        def initialize(page_masters:, page_sequences:, blocks:, tables:,
                       lists:, footnotes:, images:, links:,
                       page_number_expressions:, markers:,
                       vendor_extensions:, writing_modes:)
          @page_masters = page_masters
          @page_sequences = page_sequences
          @blocks = blocks
          @tables = tables
          @lists = lists
          @footnotes = footnotes
          @images = images
          @links = links
          @page_number_expressions = page_number_expressions
          @markers = markers
          @vendor_extensions = Array(vendor_extensions)
          @writing_modes = Array(writing_modes)
        end

        def to_report
          {
            "page_masters" => page_masters,
            "page_sequences" => page_sequences,
            "blocks" => blocks,
            "tables" => tables,
            "lists" => lists,
            "footnotes" => footnotes,
            "images" => images,
            "links" => links,
            "page_number_expressions" => page_number_expressions,
            "markers" => markers,
            "vendor_extensions" => vendor_extensions,
            "writing_modes" => writing_modes,
          }
        end
      end

      NAMESPACES = { "fo" => RuntimePath::FO_NAMESPACE }.freeze

      class << self
        def backends
          @backends ||= { arrolio: ArrolioFoBackend.new }
        end

        def register(name, backend)
          unless backend.is_a?(Backend)
            raise ArgumentError,
                  "backend must be a RuntimePath::FoPdf::Backend, got #{backend.class}"
          end

          backends[name.to_sym] = backend
        end

        def unregister(name)
          backends.delete(name.to_sym)
        end

        def available_backends
          backends.select { |_name, backend| backend.available? }
        end

        # Render an XSL-FO document to PDF through +backend+ (default: the
        # first available backend). Returns a Result with the written PDF's
        # path and SHA-256 and the backend's diagnostics.
        def render(fo_xml:, output_path:, backend: nil, assets_dir: nil,
                   fonts: [])
          selected = resolve_backend(backend)
          target = File.expand_path(output_path.to_s)
          FileUtils.mkdir_p(File.dirname(target))
          diagnostics = Array(
            selected.render(fo_xml: fo_xml, output_path: target,
                            assets_dir: assets_dir, fonts: fonts),
          )
          unless File.file?(target)
            raise Error.new(
              "FO->PDF backend #{selected.name} did not write #{target}",
              code: "mxg:runtime/pdf-missing",
            )
          end
          Result.new(
            pdf_path: target,
            pdf_sha256: GraphCanonical.file_sha256(target),
            backend: selected.name,
            diagnostics: diagnostics,
          )
        end

        # Parse an XSL-FO 1.1 document and count the constructs the FO
        # interface maps or diagnoses. Raises a typed Error when the document
        # is not well-formed XML or not an fo:root document.
        def summary(fo_xml)
          require "moxml"

          context = ::Moxml.new(:leptris)
          document = begin
            context.parse(fo_xml.to_s)
          rescue StandardError => e
            raise Error.new(
              "invalid XSL-FO document: #{e.message}",
              code: "mxg:runtime/invalid-fo",
            )
          end
          root = document.root
          if root.nil? || root.name.to_s != "root"
            raise Error.new(
              "invalid XSL-FO document: expected an fo:root element",
              code: "mxg:runtime/invalid-fo",
            )
          end

          text = fo_xml.to_s
          FoSummary.new(
            page_masters: count(document, "//fo:simple-page-master"),
            page_sequences: count(document, "//fo:page-sequence"),
            blocks: count(document, "//fo:block"),
            tables: count(document, "//fo:table"),
            lists: count(document, "//fo:list-block"),
            footnotes: count(document, "//fo:footnote"),
            images: count(document, "//fo:external-graphic | //fo:instream-foreign-object"),
            links: count(document, "//fo:basic-link"),
            page_number_expressions: count(
              document,
              "//fo:page-number | //fo:page-number-citation | //fo:page-number-citation-last",
            ),
            markers: count(document, "//fo:marker | //fo:retrieve-marker"),
            vendor_extensions: text.scan(/\b(?:fox|axf):[A-Za-z0-9_-]+/).uniq.sort,
            writing_modes: text.scan(/writing-mode\s*=\s*["']([^"']+)["']/).flatten.uniq.sort,
          )
        end

        private

        def resolve_backend(name)
          if name.nil?
            available = available_backends
            return available.values.first unless available.empty?

            raise Error.new(
              "no FO->PDF backend is available (registered: " \
              "#{backends.keys.join(', ')}); install arrolio or register " \
              "another FO->PDF backend with RuntimePath::FoPdf.register",
              code: "mxg:runtime/backend-unavailable",
            )
          end

          backend = backends[name.to_sym]
          if backend.nil?
            raise Error.new(
              "unknown FO->PDF backend #{name.inspect}",
              code: "mxg:runtime/unknown-backend",
            )
          end
          unless backend.available?
            raise Error.new(
              "FO->PDF backend #{backend.name} is not available in this Ruby bundle",
              code: "mxg:runtime/backend-unavailable",
            )
          end

          backend
        end

        def count(document, xpath)
          document.xpath(xpath, NAMESPACES).size
        end
      end
    end
  end
end

module NextGraph
  module RuntimePath
    FoPdfBackend = FoPdf::Backend
    ArrolioFoBackend = FoPdf::ArrolioFoBackend
    FoSummary = FoPdf::FoSummary
  end
end
