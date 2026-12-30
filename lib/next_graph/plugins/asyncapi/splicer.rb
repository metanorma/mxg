# frozen_string_literal: true

module NextGraph
  module Plugins
    class Asyncapi < Plugin
      # Splices rendered AsciiDoc in place of an
      #
      #   [asyncapi,path=/to/document.yaml]
      #   --
      #   --
      #
      # envelope. The directive grammar is the plugin's own: an attribute
      # line matching {ASYNCAPI_ATTRS} and the `--` envelope that follows.
      class Splicer
        ASYNCAPI_ATTRS = /\A\[asyncapi([,\]].*)?\]\s*\z/

        def initialize(base_dir)
          @base_dir = base_dir
        end

        # Replaces each `[asyncapi,...]` envelope in +lines+ with the
        # rendered sections and returns the resulting lines.
        def splice(lines)
          remaining = lines.dup
          out = []
          while (line = remaining.shift)
            if line.match?(ASYNCAPI_ATTRS)
              out.concat(consume_and_render(line, remaining))
            else
              out << line
            end
          end
          out
        end

        private

        def dashed?(line)
          line&.strip == "--"
        end

        def consume_and_render(attr_line, lines)
          envelope(lines) or
            raise ::ArgumentError,
                  "asyncapi block needs a -- -- envelope: #{attr_line}"
          source = attrs_path(attr_line)
          document = Document.load(source, base_dir: @base_dir)
          Renderer.new(document).render.split("\n")
        end

        # The closing -- is optional; a missing opening envelope raises
        # from consume_and_render.
        def envelope(lines)
          lines.shift while lines.first && lines.first.strip.empty?
          return nil unless dashed?(lines.shift)

          body = []
          while (line = lines.shift) && !dashed?(line)
            body << line
          end
          body
        end

        def attrs_path(attr_line)
          path = attr_line[/path=("([^"]+)"|(\S+?))\]/, 2] ||
            attr_line[/path=("([^"]+)"|(\S+?))\]/, 3] ||
            attr_line[/path=([^\]\s]+)/, 1]
          raise ::ArgumentError, "asyncapi block needs a path" unless path

          path
        end
      end
    end
  end
end
