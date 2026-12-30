# frozen_string_literal: true

module NextGraph
  module Plugins
    # The document source context a plugin reads while transforming one
    # document parse: the base directory relative paths resolve against,
    # the document's own file path, and the attributes shared by the
    # document and its includes. When a context wraps the Metanorma
    # document builder's source context, it shares that context's
    # attributes hash, so plugin state persists across the before_parse
    # and after_parse hooks and across included files.
    class Context
      THREAD_KEY = :next_graph_plugins_context

      attr_reader :base_dir, :docfile, :attributes

      def initialize(base_dir:, docfile: nil, attributes: nil,
                     defer_postprocess: false, from_source_context: false)
        @base_dir = normalize_base_dir(base_dir)
        @docfile = normalize_docfile(docfile)
        @attributes = attributes || {}
        @attributes["docfile"] ||= @docfile if @docfile
        @defer_postprocess = defer_postprocess == true
        @from_source_context = from_source_context == true
      end

      # When true, the after_parse hook leaves the model unprocessed until
      # the driver finishes include resolution and calls the final pass
      # (the Ceradoc parse + resolve_includes flow).
      def defer_postprocess?
        @defer_postprocess
      end

      # True when this context wraps the Metanorma document builder's
      # source context: its per-include after_parse hook (which carries no
      # final flag) must leave the included fragment untouched until the
      # builder's whole-document final pass.
      def from_source_context?
        @from_source_context
      end

      def self.current
        Thread.current[THREAD_KEY] || source_context
      end

      def self.with(base_dir:, docfile: nil, attributes: nil,
                    defer_postprocess: false)
        previous = Thread.current[THREAD_KEY]
        Thread.current[THREAD_KEY] = new(
          base_dir: base_dir, docfile: docfile, attributes: attributes,
          defer_postprocess: defer_postprocess,
        )
        yield Thread.current[THREAD_KEY]
      ensure
        Thread.current[THREAD_KEY] = previous
      end

      def self.source_context
        return unless defined?(::Metanorma::Document::Builder::Source) &&
          ::Metanorma::Document::Builder::Source.respond_to?(:document_context)

        source = ::Metanorma::Document::Builder::Source.document_context
        return unless source

        wrap(source)
      end

      def self.wrap(source)
        return source if source.is_a?(self)

        new(
          base_dir: source.base_dir,
          docfile: source.respond_to?(:docfile) ? source.docfile : nil,
          attributes: source.respond_to?(:attributes) ? source.attributes : nil,
          from_source_context: true,
        )
      end

      # Per-plugin state stored on the shared attributes hash under the
      # plugin's own key, so one parse's state is isolated from other
      # plugins and from the document's AsciiDoc attributes.
      def state(plugin_name)
        attributes["plugin.#{plugin_name}"] ||= {}
      end

      # Resolve a file path the way the document builder does: relative
      # paths resolve against the context base directory.
      def expand_path(path)
        return path.to_s if path.to_s.empty? || base_dir.nil?

        File.expand_path(path.to_s, base_dir)
      end

      private

      def normalize_base_dir(base_dir)
        return nil if base_dir.nil? || base_dir.to_s.empty?

        File.expand_path(base_dir.to_s)
      end

      def normalize_docfile(docfile)
        return nil if docfile.nil? || docfile.to_s.empty?

        File.expand_path(docfile.to_s, base_dir.to_s)
      end
    end
  end
end
