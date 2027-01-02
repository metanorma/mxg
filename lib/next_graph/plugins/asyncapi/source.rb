# frozen_string_literal: true

module NextGraph
  module Plugins
    class Asyncapi < Plugin
      # Source-text preprocessing for the document front end: the
      # `[asyncapi,path=...]` directive replaced by the renderer's sections
      # before ceradoc parses the document. Relative paths resolve against
      # the document's docfile directory, falling back to the context base
      # directory.
      class Source
        def initialize(context)
          @context = context
        end

        def process(text)
          lines = text.lines(chomp: true)
          join(splicer.splice(lines), text)
        end

        private

        def splicer
          @splicer ||= Splicer.new(base_dir)
        end

        # The docfile's directory, else the context base directory.
        def base_dir
          docfile = @context.docfile
          return @context.base_dir if docfile.nil? || docfile.to_s.empty?

          ::File.dirname(docfile)
        end

        # Reassemble the spliced lines, preserving whether the source
        # ended in a newline.
        def join(lines, text)
          result = lines.join("\n")
          text.end_with?("\n") ? "#{result}\n" : result
        end
      end
    end
  end
end
