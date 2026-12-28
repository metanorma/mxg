# frozen_string_literal: true

module NextGraph
  # metanorma.html — the document model compiled into the Metanorma HTML
  # document.
  class MetanormaHtml < GraphProcessAction
    method_name "html"

    def call
      load_metanorma!
      document = inputs.fetch("document")
      load_document_flavor!(document)
      src = document.path || document.source_path or
        raise GraphActionError, "metanorma.html: document has no source"
      dir = step_dir
      base_dir = if process.args["base_dir"]
                   File.expand_path(process.args["base_dir"], workspace.sample)
                 else
                   File.dirname(src)
                 end
      compiler = Metanorma::Compile.new
      compiler.compile(src,
                        extension_keys: [:html],
                        output_dir: dir,
                        base_dir: base_dir,
                        novalid: !process.args.fetch("validate"),
                        agree_to_terms: true,
                        continue_without_fonts: true)
      raise GraphActionError, "metanorma.html failed: #{compiler.errors.inspect}" unless compiler.errors.empty?

      html = File.join(dir, File.basename(src, File.extname(src)) + ".html")
      raise GraphActionError, "metanorma.html: missing #{html}" unless File.exist?(html)

      GraphModel.new(id: result_id, kind: process.method.output_kind, path: html,
                     provenance: provenance)
    end

    private

    def load_metanorma!
      return if defined?(Metanorma::Compile)

      # relaton loads its LutaML models before metanorma renders; loading it
      # later leaves Relaton's contributor model mapping incomplete.
      require "relaton"
      require "metanorma"
      require "metanorma/document"
    end

    # load the flavor gem the document declares (:mn-document-class:)
    def load_document_flavor!(document)
      flavor = MetanormaFlavors.document_flavor(document.content,
                                                path: document.path || document.source_path)
      MetanormaFlavors.load_document_classes([flavor]) unless flavor.empty?
    end
  end
end
