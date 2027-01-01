# frozen_string_literal: true

module NextGraph
  # The plugin subsystem — the in-repo home of the metanorma-plugin-*
  # features. A plugin family is one model/tool family (`lutaml`,
  # `datastruct`, `openapi`, `asyncapi`, `glossarist`, `plantuml`,
  # `etassia`); its family file is `next_graph/plugins/<family>.rb` and
  # its implementation lives under `next_graph/plugins/<family>/`.
  #
  # A plugin implements two hooks over a document source:
  #
  #   preprocess_source(text, context)  — rewrite the source text before
  #                                       ceradoc parses it (line-level
  #                                       macro expansion)
  #   postprocess_core(core, context)   — transform the parsed CoreModel
  #                                       (typed inline expansion)
  #
  # `Context` is the per-parse source context (base_dir, docfile and the
  # shared attributes) — the same context the Metanorma document builder
  # supplies, or one wrapped around a standalone ceradoc parse with
  # `Plugins.with_context`.
  #
  # The ceradoc hooks are registered once by `Plugins.install!`: one
  # before_parse hook and one final after_parse hook drive every plugin
  # family in `FAMILIES` order, so adding a plugin is adding its family
  # class (and listing it in `FAMILIES`), never editing the hook code.
  module Plugins
    FAMILIES = %w[
      lutaml
      datastruct
      openapi
      asyncapi
      glossarist
      plantuml
      etassia
    ].freeze

    FAMILY_CLASSES = FAMILIES.to_h do |family|
      [family, family.split("_").map(&:capitalize).join.to_sym]
    end.freeze

    FAMILIES.each do |family|
      autoload FAMILY_CLASSES.fetch(family), "next_graph/plugins/#{family}"
    end

    HOOK_NAME = "next-graph-plugins-before-parse"
    AFTER_HOOK_NAME = "next-graph-plugins-after-parse"
    ASCIIDOC_FORMATS = %w[asciidoc adoc ascii_doc].freeze
    INSTALLED_KEY = :next_graph_plugins_installed

    autoload :Context, "next_graph/plugins/context"
    autoload :Plugin, "next_graph/plugins/plugin"
    autoload :Registry, "next_graph/plugins/registry"
    autoload :LiquidRactorSupport, "next_graph/plugins/liquid_ractor_support"

    class << self
      def registry
        @registry ||= Registry.new
      end

      def plugin(name)
        registry.plugin(name)
      end

      def plugins
        registry.plugins
      end

      def family_class(name)
        const_name = FAMILY_CLASSES.fetch(name.to_s) do
          raise ArgumentError, "unknown plugin family: #{name.inspect}"
        end
        const_get(const_name)
      end

      # Register the single ceradoc before_parse/after_parse hook pair.
      # Idempotent; safe to call from every entry point that parses
      # document sources. Ceradoc's default hook registry is per Ractor,
      # so each worker Ractor installs the pair on its own context.
      def install!
        return true if installed?

        require "ceradoc"
        return false unless defined?(::Ceradoc::Hooks)

        ::Ceradoc::Hooks.register(:before_parse, name: HOOK_NAME) do |text, format:, **|
          Plugins.preprocess_source(text, format)
        end
        ::Ceradoc::Hooks.register(:after_parse, name: AFTER_HOOK_NAME) do |model, format: nil, final: nil, **|
          Plugins.postprocess_core(model, format, final: final)
        end
        Ractor.current[INSTALLED_KEY] = true
      end

      def installed?
        Ractor.current[INSTALLED_KEY] == true
      end

      # Make the plugin registry readable from worker Ractors: instantiate
      # every family in the main Ractor and publish the registry as a
      # frozen shareable snapshot. A build that never installed the
      # ceradoc hooks has no plugin state for a worker, so nothing is
      # published. Returns true when a worker can read the registry.
      def prepare_ractors!
        return false unless installed?

        registry.plugins
        Ractor.make_shareable(registry) unless Ractor.shareable?(registry)
        LiquidRactorSupport.prepare!
        true
      rescue StandardError, Ractor::Error
        false
      end

      # Run the block with a plugin context for the given source. The
      # context is what the ceradoc hooks read during the parse (including
      # the included files parsed inside it).
      def with_context(base_dir:, docfile: nil, attributes: nil,
                       defer_postprocess: false)
        install!
        Context.with(base_dir: base_dir, docfile: docfile,
                     attributes: attributes,
                     defer_postprocess: defer_postprocess) do
          yield Context.current
        end
      end

      # The active source context: the one set by `with_context`, or the
      # Metanorma document builder's source context when the parse is
      # driven through `Metanorma::Document::Builder::Source`.
      def current_context
        Context.current
      end

      def asciidoc_format?(format)
        ASCIIDOC_FORMATS.include?(format.to_s)
      end

      def preprocess_source(text, format)
        return text unless asciidoc_format?(format)

        context = current_context
        return text unless context

        registry.preprocess_source(text, context)
      end

      def postprocess_core(core, format, final: nil, **)
        return core unless asciidoc_format?(format)

        context = current_context
        return core unless context
        return core if final == false
        return core if context.defer_postprocess? && final != true
        # Ceradoc's per-include parse inside the Metanorma source builder
        # carries no final flag; the builder's whole-document final pass
        # postprocesses the resolved CoreModel.
        return core if final != true && context.from_source_context?

        registry.postprocess_core(core, context)
      end
    end
  end
end
