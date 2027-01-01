# frozen_string_literal: true

require "digest"
require "fileutils"
require "pathname"

module NextGraph
  # metanorma.compile-documents — compile every document in a
  # metanorma:document-set@1 (or a single ceradoc document model) to
  # Metanorma HTML (and XML); each compiled child carries its source id,
  # relative path and presentation XML, so a collection's site and PDF
  # steps find the leaf's outputs.
  class MetanormaCompileDocuments < GraphProcessAction
    method_name "compile-documents"

    # the model front end is the compile identity: a cache entry from
    # another compile front end can never be reused for a model compile
    def self.cache_variant(_workspace)
      "model"
    end

    # a cached compile output drops the parsed presentation models carried
    # on its children: downstream site/PDF steps reload them from the
    # presentation XML beside each compiled leaf
    cache_content_omission true

    def call
      load_metanorma!
      documents = inputs.fetch("documents")
      children = document_set?(documents) ? documents.children : [documents]
      raise GraphActionError, "metanorma.compile-documents: document set is empty" if children.empty?

      load_document_flavors!(children)
      output_children = children.map { |child| compile(child, documents) }
      GraphModel.new(id: result_id, kind: result_kind,
                     root: step_dir, content: output_children,
                     children: output_children,
                     attributes: documents.attributes,
                     aliases: documents.aliases,
                     provenance: provenance)
    end

    # The include tree of an AsciiDoc source, resolved with the AsciiDoc
    # include rule the ceradoc model front end uses: a target is relative
    # to the directory of the file that carries the directive (not the
    # top-level document), and globs expand to their matches. The tree
    # stays inside the compile's include jail when every target resolves
    # inside the jail directory (the document directory); a target with a
    # document attribute reference or a remote URI cannot be resolved here
    # and counts as outside.
    class IncludeTree
      INCLUDE_DIRECTIVE = /\Ainclude::([^\[]*)\[/.freeze

      attr_reader :outside, :unresolved

      def initialize(source_path, base_dir)
        @base = File.expand_path(base_dir)
        @outside = []
        @unresolved = []
        walk(File.expand_path(source_path), {}.compare_by_identity)
      end

      def in_tree?
        @outside.empty? && @unresolved.empty?
      end

      private

      def walk(path, visited)
        return if visited[path]

        visited[path] = true
        return unless File.file?(path)

        File.foreach(path) do |line|
          match = line.match(INCLUDE_DIRECTIVE) or next

          resolve(match[1].to_s.strip, File.dirname(path), visited)
        end
      end

      def resolve(target, dir, visited)
        if target.empty? || target.match?(/\{|\}|:\/\//) ||
            target.start_with?("//", "/")
          @unresolved << target
          return
        end

        expanded = File.expand_path(target, dir)
        unless inside?(expanded)
          @outside << expanded
          return
        end

        if expanded.match?(/[*?]/)
          Dir.glob(expanded).sort.each { |match| walk(match, visited) }
        else
          walk(expanded, visited)
        end
      end

      def inside?(path)
        path == @base || path.start_with?("#{@base}#{File::SEPARATOR}")
      end
    end

    # The source a compile step reads for one document. A source whose
    # include:: tree stays inside the compile's include jail (the document
    # directory) compiles as the ORIGINAL source file — the ceradoc model
    # front end resolves those includes itself, what the production
    # Metanorma::Document::Collection::SourceCompiler does. Only an include
    # that leaves the jail is resolved through the parsed document model and
    # compiled from its AsciiDoc serialization written beside the outputs,
    # and only after the serialization passes the fidelity gate. A source
    # without include:: directives compiles as it is.
    class SourceSelection
      attr_reader :child, :relative, :base_dir, :step_dir

      def initialize(child:, relative:, base_dir:, step_dir:)
        @child = child
        @relative = relative
        @base_dir = base_dir
        @step_dir = step_dir
      end

      # the file the compile reads: the original source, or the serialized
      # copy under the step directory when the includes leave the jail
      def prepare
        return @prepared if defined?(@prepared)

        @prepared = select_source
      end

      # true when the compile reads the serialized document model rather
      # than the original source
      def serialized?
        prepare != original_source
      end

      # the original source file a parse copy was derived from (the
      # commentless parse copy under the step directory was never a compile
      # input)
      def original_source(fallback = child.path)
        source = child.source_path.to_s
        !source.empty? && File.file?(source) ? source : fallback
      end

      # the include tree of the source resolved against the compile jail
      def include_tree(original = original_source)
        IncludeTree.new(original, base_dir)
      end

      # the parse -> serialize -> parse fidelity report of the document
      # model against its AsciiDoc serialization
      def fidelity_report
        require "ceradoc"

        text = Ceradoc.serialize(child.content, to: :asciidoc)
        Ceradoc::Fidelity.report(child.content, from: :asciidoc,
                                 to: :asciidoc, output: text)
      end

      private

      def select_source
        require "ceradoc"

        path = child.path
        content = child.content
        return path unless path && File.file?(path) &&
          content.is_a?(Ceradoc::CoreModel::DocumentElement)
        return path unless File.read(path).match?(/^include::/)

        original = original_source(path)
        return original if include_tree(original).in_tree?

        serialized_source(original)
      end

      # a document whose include tree leaves its document directory: compile
      # from the parse step's resolved document model serialized beside the
      # outputs. The serialized copy is not at the source's directory, so the
      # header's file references (the imagesdir) are rebased onto it. The
      # serialization must pass the fidelity gate first.
      def serialized_source(original)
        src = File.join(step_dir, relative)
        FileUtils.mkdir_p(File.dirname(src))
        text = Ceradoc.serialize(child.content, to: :asciidoc)
        verify_fidelity!(text)
        rebased = MetanormaDocumentPreprocessor.rebase_file_references(
          text, File.dirname(original), File.dirname(src),
        )
        File.write(src, rebased)
        src
      end

      # The fidelity gate: parse -> serialize -> parse must give the same
      # Ceradoc document model before the serialization may be compiled
      # (ceradoc#727: the AsciiDoc serializer loses tables and block titles,
      # drops bibliography anchor punctuation, corrupts inline markup, and
      # replaces Metanorma's section ids with slug anchors — none of which
      # may reach compiled output). Every dropped or downgraded construct
      # fails the gate; the error names the constructs that changed.
      def verify_fidelity!(text)
        report = Ceradoc::Fidelity.report(child.content, from: :asciidoc,
                                          to: :asciidoc, output: text)
        return if report.lossless?

        raise GraphActionError, fidelity_error_message(report)
      end

      def fidelity_error_message(report)
        if report.unknown?
          "metanorma.compile-documents: cannot verify the serialized source " \
            "of #{child.id} (its includes leave the document directory): " \
            "#{report.note}"
        else
          losses = report.losses.reject(&:added?)
          constructs = losses.group_by { |loss| [loss.treatment, loss.element_class] }
                             .map { |(treatment, klass), items| "#{items.size} #{treatment} #{klass}" }
                             .join(", ")
          examples = losses.first(6).map(&:to_s).join("; ")
          "metanorma.compile-documents: the serialized source of #{child.id} " \
            "failed the fidelity gate (parse -> serialize -> parse: " \
            "#{report.summary}: #{constructs}): #{examples}"
        end
      end
    end

    private

    # compile the document where it lives (its include:: directives and
    # images resolve against its own directory) and write the outputs under
    # the step directory at the document's relative path.
    #
    # A document whose per-schema render key is unchanged and whose outputs
    # are present is reused without recompiling; an incremental build's
    # schema documents outside the rebuild selection and a --no-compile
    # build reuse whatever is already on disk.
    def compile(child, documents)
      relative = relative_path(child, documents)
      out_dir = File.join(step_dir, File.dirname(relative))
      FileUtils.mkdir_p(out_dir)
      base_dir = compile_base_dir(child)
      src = SourceSelection.new(
        child: child, relative: relative, base_dir: base_dir,
        step_dir: step_dir,
      ).prepare
      extensions = compile_extensions(child)
      base = File.basename(src, ".adoc")
      expected = extensions.map { |ext| File.join(out_dir, "#{base}.#{ext}") }
      key = render_key(child, documents, src, base_dir, extensions)
      reused = reuse_render?(child, out_dir, key, expected)
      unless reused
        run_compile!(child, src, out_dir, base_dir, extensions, expected)
        SchemaRenderKey.write(out_dir, key)
      end

      primary = expected.find { |path| File.file?(path) && path.end_with?(".html") } ||
                expected.find { |path| File.file?(path) }
      unless primary
        raise GraphActionError,
              "metanorma.compile-documents: missing output for #{child.id} under #{out_dir}"
      end

      output_relative = relative.sub(/\.adoc\z/, File.extname(primary))
      presentation = File.join(out_dir, "#{base}.presentation.xml")
      presentation = primary.sub(/\.(html|xml)\z/, ".presentation.xml") unless File.exist?(presentation)
      flavor = MetanormaFlavors.document_flavor(child.content, path: child.path)
      attrs = child.attributes.map { |k, v| [k, v] } +
              [["relative_path", output_relative], ["presentation_xml", presentation],
               ["base_dir", base_dir],
               ["source_id", child.attributes["source_id"].to_s.empty? ? child.id : child.attributes["source_id"]],
               ["render_reused", reused], ["render_key", key]]
      attrs << ["flavor", flavor] unless flavor.empty?
      GraphModel.new(id: "#{result_id}/#{child.id}",
                     kind: "file:metanorma+html", path: primary,
                     content: presentation_model(presentation, flavor),
                     attributes: GraphRecord.new(attrs),
                     aliases: child.aliases,
                     provenance: provenance)
    end

    # Whether a document's existing render outputs may be reused: the
    # expected outputs are present and either the render key matches, the
    # incremental plan marked the document unselected, or --no-compile
    # skips compilation.
    def reuse_render?(child, out_dir, key, expected)
      return false unless expected.all? { |path| File.file?(path) }
      return true unless workspace.compile_enabled?
      return true if child.attributes["render_required"] == false

      SchemaRenderKey.current?(out_dir, key, expected)
    end

    # Invoke Metanorma for one document and verify every expected output
    # was written.
    def run_compile!(child, src, out_dir, base_dir, extensions, expected)
      unless workspace.compile_enabled?
        raise GraphActionError,
              "metanorma.compile-documents: --no-compile has no existing " \
              "output for #{child.id} under #{out_dir}"
      end
      # a cached upstream preprocessed document carries the staged figure
      # copies it needs: restore any copy missing from its destination from
      # the recorded snapshot before the compile reads the source (#131)
      StagedFigures.restore(child.attributes)
      compiler = Metanorma::Compile.new
      begin
        compiler.compile(src, **compile_options(out_dir: out_dir,
                                                base_dir: base_dir,
                                                extensions: extensions))
      rescue SystemExit => e
        unless e.success?
          raise GraphActionError,
                "metanorma.compile-documents failed for #{child.id}: " \
                "#{e.message.to_s.strip}"
        end
      end
      unless compiler.errors.empty?
        raise GraphActionError, "metanorma.compile-documents failed for #{child.id}: #{compiler.errors.inspect}"
      end
      missing = expected.reject { |path| File.file?(path) }
      return if missing.empty?

      raise GraphActionError,
            "metanorma.compile-documents: missing " \
            "#{missing.map { |path| File.basename(path) }.join(', ')} " \
            "for #{child.id}"
    end

    # the output extensions of one compiled document: the --ext build flag
    # (schema-doc output formats) overrides; else the document's declared
    # extensions (a schema template's xml,html / xml); else the default
    # html + xml pair
    def compile_extensions(child)
      override = workspace.build_options.ext.to_s.strip
      unless override.empty?
        return override.split(",").map { |ext| ext.strip.downcase.to_sym }
                       .reject(&:empty?)
      end

      declared = child.attributes["extensions"]
      return %i[html xml] if declared.nil? || declared.to_s.strip.empty?

      declared.to_s.split(",").map { |ext| ext.strip.to_sym }.reject(&:empty?)
    end

    # Options handed to Metanorma::Compile for one document. Public so the
    # build-flag contract (--ext, --no-valid, --unresolved-eref-markers) is
    # spec-able without compiling.
    def compile_options(out_dir:, base_dir:, extensions: nil, child: nil)
      extensions ||= child ? compile_extensions(child) : workspace.compile_extensions
      options = {
        extension_keys: extensions,
        frontend: "model",
        output_dir: out_dir,
        base_dir: base_dir,
        novalid: !process.args.fetch("validate") ||
          workspace.build_options.no_valid?,
        agree_to_terms: true,
        continue_without_fonts: true,
      }
      if workspace.build_options.unresolved_eref_markers?
        options[:unresolved_eref_markers] = true
      end
      options
    end
    public :compile_options

    # The per-schema render reuse key: the generated adoc, the compile
    # configuration (formats, validation, markers, template), the staged
    # figure copies the source resolves (their content digests), the
    # schema source and the rendering toolchain.
    def render_key(child, documents, src, base_dir,
                   extensions = compile_extensions(child))
      config_data = {
        "extensions" => extensions.map(&:to_s),
        "frontend" => "model",
        "validate" => process.args.fetch("validate"),
        "base_dir" => base_dir,
        "no_valid" => workspace.build_options.no_valid?,
        "unresolved_eref_markers" => workspace.build_options.unresolved_eref_markers?,
        "template" => template_digest(documents),
      }
      # a document whose figures were staged includes their content:
      # changing, restoring or losing a figure invalidates the rendered
      # outputs (a document with no staged figures keeps the same key)
      figures = StagedFigures.content_digests(child.attributes)
      config_data["staged_figures"] = figures unless figures.empty?
      config = GraphCanonical.json(config_data)
      source = child.attributes["schema_source"].to_s
      SchemaRenderKey.digest(
        adoc: File.file?(src) ? File.binread(src) : "",
        config: config,
        source: SchemaRenderKey.source_digest(source.empty? ? nil : source),
      )
    end

    def template_digest(documents)
      template = documents.attributes["template"]
      return nil if template.nil? || template.to_s.empty?

      path = template.to_s
      File.file?(path) ? Digest::SHA256.file(path).hexdigest : path
    end
    public :reuse_render?, :render_key

    # The compiled presentation XML parsed into its typed Metanorma document
    # model. Downstream site/PDF steps emit from this resolved model instead
    # of re-reading and re-parsing the XML per emission.
    def presentation_model(xml_path, flavor)
      return nil unless File.file?(xml_path)

      name = flavor.to_s
      name = "standoc" if name.empty?
      step = Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new
      step.flavor_class(name).from_xml(File.read(xml_path))
    rescue StandardError
      nil
    end

    # a document set's children are its documents; any other model (a
    # ceradoc document with attachments as children) is the document itself
    def document_set?(documents)
      documents.kind.to_s == "metanorma:document-set@1" && documents.children.any?
    end

    # The compile's include jail: the explicit base_dir arg, else the
    # document's own directory (the directory relative assets and includes
    # resolve against).
    def compile_base_dir(child)
      if process.args["base_dir"]
        File.expand_path(process.args["base_dir"], workspace.sample)
      else
        File.expand_path(File.dirname(child.source_path || child.path))
      end
    end

    def relative_path(child, documents)
      if documents.root && child.path
        Pathname.new(child.path).relative_path_from(Pathname.new(documents.root)).to_s
      else
        child.attributes["relative_path"] ||
          [child.attributes["schema_id"], File.basename(child.path.to_s)].compact.join("/")
      end
    end

    # load the flavor gems the compiled documents declare
    # (:mn-document-class:) — no flavor is hardcoded
    def load_document_flavors!(children)
      flavors = children.map do |child|
        MetanormaFlavors.document_flavor(child.content, path: child.path)
      end.reject(&:empty?).uniq
      MetanormaFlavors.load_document_classes(flavors)
    end

    def load_metanorma!
      require "relaton" unless defined?(Relaton)
      require "metanorma" unless defined?(Metanorma::Compile)
      require "metanorma/document"
      require "ceradoc"
    end
  end
end
