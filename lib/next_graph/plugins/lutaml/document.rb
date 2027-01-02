# frozen_string_literal: true

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # The document context the LutaML macros read from inside the ceradoc
      # model front end: the subset of the Asciidoctor document API the
      # plugin's rendering code relies on (document attributes, the path
      # resolver, and the catalog). One instance is kept per source parse
      # in the source context's attributes, so state the preprocessors
      # keep on the document (the XMI index, language, parsed document
      # caches) is shared across the document and its includes.
      class Document
        # No Asciidoctor extension registry in the model front end: there
        # is no post-parse inline macro to install.
        class NullExtensions
          def inline_macro(*_args)
            nil
          end
        end

        # AsciiDoc attribute entry (`:name: value`, `:!name:`, `:name!:`).
        ATTRIBUTE_ENTRY = /\A:(!?)([A-Za-z0-9_][\w-]*)(!?):(?:[ \t]+(.*?))?\s*\z/

        attr_reader :attributes, :base_dir, :context

        def initialize(context)
          @context = context
          @base_dir = context.base_dir
          @attributes = context.attributes
          docfile = context.docfile
          @attributes["docfile"] ||= File.expand_path(docfile) if docfile
          if @attributes["docfile"] && !@attributes["docdir"]
            @attributes["docdir"] = File.dirname(@attributes["docfile"])
          end
        end

        # The path resolver surface the plugin's Utils.relative_file_path
        # calls: resolve +file+ against +base+, with a relative base
        # taken against the document directory.
        def path_resolver
          self
        end

        def system_path(file, base = nil)
          base_dir = base.to_s.empty? ? @base_dir : base.to_s
          base_dir = File.expand_path(base_dir, @base_dir.to_s) if
            @base_dir && !absolute_path?(base_dir)
          File.expand_path(file.to_s, base_dir.to_s.empty? ? "." : base_dir)
        end

        def attr(name)
          key = name.to_s
          attributes[key] || attributes[key.tr("-", "_")] ||
            attributes[key.tr("_", "-")]
        end

        def set_attribute(name, value)
          attributes[name.to_s] = value
        end

        def unset_attribute(name)
          attributes.delete(name.to_s)
        end

        # Scan the document source's attribute entries into the document
        # attributes: source-expanded macros read them at expansion time
        # (the legacy parser applied them at parse time, before the macros
        # ran). A programmatically supplied docfile is locked, matching
        # Asciidoctor's API attribute precedence.
        def scan_attribute_entries(lines)
          lines.each do |line|
            match = ATTRIBUTE_ENTRY.match(line.to_s.chomp)
            next unless match

            name = match[2]
            if name == "docfile" && attributes["docfile"]
              next
            end

            if match[1] == "!" || match[3] == "!"
              attributes.delete(name)
            else
              attributes[name] = match[4].to_s.strip
            end
          end
          attributes
        end

        # Kept for the i18n label lookup: the language line is recorded
        # by the plugin's own preprocessor scan.
        def document_language
          attr("language") || attributes["lutaml_document_language"]
        end

        def parent_document
          nil
        end

        def extensions
          @extensions ||= NullExtensions.new
        end

        def catalog
          @catalog ||= { refs: {} }
        end

        private

        def absolute_path?(path)
          path.start_with?("/") || path.match?(/\A[A-Za-z]:[\\\/]/)
        end
      end
    end
  end
end
