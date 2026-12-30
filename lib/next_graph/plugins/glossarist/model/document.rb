# frozen_string_literal: true

module NextGraph
  module Plugins
    class Glossarist < Plugin
      module Model
        # The document context the plugin's source processor reads: the
        # document attributes (the docfile, shared with the source parse and
        # its includes) and the path resolver surface the plugin's
        # relative_file_path calls.
        #
        # Wraps the plugin framework's Context; one instance is held per
        # source parse by Model::Source, stored in the context's plugin
        # state, so the document and its includes read the same docfile.
        class Document
          attr_reader :context, :attributes

          def initialize(context)
            @context = context
            @attributes = context.attributes
            docfile = context.docfile
            @attributes["docfile"] ||= File.expand_path(docfile) if docfile
          end

          # The path resolver surface the plugin's relative_file_path calls:
          # resolve +file+ against +base+, with a relative base taken against
          # the context's base directory (and the working directory when the
          # context has none).
          def path_resolver
            self
          end

          def system_path(file, base = nil)
            base_dir = base.to_s.empty? ? context.base_dir : base.to_s
            if context.base_dir && !absolute_path?(base_dir)
              base_dir = File.expand_path(base_dir, context.base_dir.to_s)
            end
            File.expand_path(file.to_s,
                             base_dir.to_s.empty? ? "." : base_dir.to_s)
          end

          def attr(name)
            key = name.to_s
            attributes[key] || attributes[key.tr("-", "_")] ||
              attributes[key.tr("_", "-")]
          end

          private

          def absolute_path?(path)
            path.start_with?("/") || path.match?(/\A[A-Za-z]:[\\\/]/)
          end
        end
      end
    end
  end
end
