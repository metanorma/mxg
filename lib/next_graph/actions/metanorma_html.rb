# frozen_string_literal: true

module NextGraph
  # metanorma.html — the document model compiled into the Metanorma HTML
  # document through the ceradoc model front end.
  class MetanormaHtml < GraphProcessAction
    method_name "html"

    # the model front end is the compile identity: a cache entry from
    # another compile front end can never be reused for a model compile
    def self.cache_variant(_workspace)
      "model"
    end

    def call
      load_metanorma!
      document = inputs.fetch("document")
      load_document_flavor!(document)
      src = document.path || document.source_path or
        raise GraphActionError, "metanorma.html: document has no source"
      logical_src = workspace.original_source(src)
      prepared_src = workspace.prepared_source(logical_src)
      dir = step_dir
      base_dir = if process.args["base_dir"]
                   File.expand_path(process.args["base_dir"], workspace.sample)
                 else
                   File.dirname(logical_src)
                 end
      html = File.join(dir, File.basename(src, File.extname(src)) + ".html")
      unless workspace.compile_enabled?
        unless File.file?(html)
          raise GraphActionError,
                "metanorma.html: --no-compile has no existing output for #{document.id}"
        end
        return GraphModel.new(id: result_id, kind: result_kind, path: html,
                              provenance: provenance)
      end
      # a document preprocessed by an earlier process carries the staged
      # figure copies it needs: restore any copy missing from its
      # destination from the recorded snapshot before compiling (#131)
      StagedFigures.restore(document.attributes)
      compiler = Metanorma::Compile.new
      begin
        MathCache.with_dir(workspace) do
          compiler.compile(prepared_src, **compile_options(out_dir: dir, base_dir: base_dir))
        end
      rescue GraphError
        raise
      rescue StandardError => e
        raise GraphActionError,
              "metanorma.html failed: #{e.class}: #{e.message}"
      end
      raise GraphActionError, "metanorma.html failed: #{compiler.errors.inspect}" unless compiler.errors.empty?

      raise GraphActionError, "metanorma.html: missing #{html}" unless File.exist?(html)

      GraphModel.new(id: result_id, kind: result_kind, path: html,
                     provenance: provenance)
    end

    # Options handed to Metanorma::Compile for the HTML document — always
    # the model front end. Only HTML is requested (the core derives the
    # presentation XML implicitly but never materialises semantic XML
    # unless :xml is requested), so a standalone HTML render writes no
    # semantic document.xml. Public so the build-flag contract is
    # spec-able without compiling.
    def compile_options(out_dir:, base_dir:)
      {
        extension_keys: [:html],
        frontend: "model",
        output_dir: out_dir,
        base_dir: base_dir,
        novalid: !process.args.fetch("validate") ||
          workspace.build_options.no_valid?,
        agree_to_terms: true,
        continue_without_fonts: true,
        **marker_options,
      }
    end
    public :compile_options

    private

    def marker_options
      return {} unless workspace.build_options.unresolved_eref_markers?

      { unresolved_eref_markers: true }
    end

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
