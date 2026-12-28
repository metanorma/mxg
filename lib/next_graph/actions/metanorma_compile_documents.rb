# frozen_string_literal: true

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

    def call
      load_metanorma!
      documents = inputs.fetch("documents")
      children = document_set?(documents) ? documents.children : [documents]
      raise GraphActionError, "metanorma.compile-documents: document set is empty" if children.empty?

      load_document_flavors!(children)
      output_children = children.map { |child| compile(child, documents) }
      GraphModel.new(id: result_id, kind: process.method.output_kind,
                     root: step_dir, content: output_children,
                     children: output_children,
                     attributes: documents.attributes,
                     aliases: documents.aliases,
                     provenance: provenance)
    end

    private

    # compile the document where it lives (its include:: directives and
    # images resolve against its own directory) and write the outputs under
    # the step directory at the document's relative path
    def compile(child, documents)
      relative = relative_path(child, documents)
      out_dir = File.join(step_dir, File.dirname(relative))
      FileUtils.mkdir_p(out_dir)
      src = compile_source(child, relative)
      # relative assets (images, imagesdir) resolve against the directory of
      # the document the compiled file derives from — the preprocessed
      # document is written under the step directory, its origin is not
      base_dir = if process.args["base_dir"]
                   File.expand_path(process.args["base_dir"], workspace.sample)
                 else
                   File.dirname(child.source_path || child.path)
                 end
      compiler = Metanorma::Compile.new
      compiler.compile(src,
                       extension_keys: %i[html xml],
                       output_dir: out_dir,
                       base_dir: base_dir,
                       novalid: !process.args.fetch("validate"),
                       agree_to_terms: true,
                       continue_without_fonts: true)
      unless compiler.errors.empty?
        raise GraphActionError, "metanorma.compile-documents failed for #{child.id}: #{compiler.errors.inspect}"
      end

      html = File.join(out_dir, File.basename(src, ".adoc") + ".html")
      raise GraphActionError, "metanorma.compile-documents: missing #{html}" unless File.exist?(html)

      html_relative = relative.sub(/\.adoc\z/, ".html")
      presentation = File.join(out_dir, File.basename(src, ".adoc") + ".presentation.xml")
      presentation = html.sub(/\.html\z/, ".presentation.xml") unless File.exist?(presentation)
      flavor = MetanormaFlavors.document_flavor(child.content, path: child.path)
      attrs = child.attributes.map { |k, v| [k, v] } +
              [["relative_path", html_relative], ["presentation_xml", presentation],
               ["source_id", child.attributes["source_id"].to_s.empty? ? child.id : child.attributes["source_id"]]]
      attrs << ["flavor", flavor] unless flavor.empty?
      GraphModel.new(id: "#{result_id}/#{child.id}",
                     kind: "file:metanorma+html", path: html,
                     attributes: GraphRecord.new(attrs),
                     aliases: child.aliases,
                     provenance: provenance)
    end

    # a document set's children are its documents; any other model (a
    # ceradoc document with attachments as children) is the document itself
    def document_set?(documents)
      documents.kind.to_s == "metanorma:document-set@1" && documents.children.any?
    end

    # the file compiled: a document whose source still carries include::
    # directives is compiled from its resolved document model serialized
    # beside the outputs — the parse step resolved the includes, and the
    # compile's include jail refuses any include reaching outside the
    # document's own directory; a flat source file compiles as it is. The
    # serialized copy is not at the source's directory, so the header's
    # file references (the imagesdir) are rebased onto it.
    def compile_source(child, relative)
      path = child.path
      content = child.content
      return path unless path && File.file?(path) &&
        content.is_a?(Ceradoc::CoreModel::DocumentElement) &&
        File.read(path).match?(/^include::/)

      require "ceradoc"
      src = File.join(step_dir, relative)
      FileUtils.mkdir_p(File.dirname(src))
      text = MetanormaDocumentPreprocessor.rebase_file_references(
        Ceradoc.serialize(content, to: :asciidoc),
        File.dirname(path), File.dirname(src),
      )
      File.write(src, text)
      src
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
