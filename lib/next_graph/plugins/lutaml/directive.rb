# frozen_string_literal: true

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # The plugin's own directive grammar: the attribute lists and block /
      # inline macros the LutaML preprocessors and macro expansions consume.
      # Ceradoc owns the rest of the AsciiDoc syntax; only the plugin's
      # directives are parsed here.
      module Directive
        module_function

        # A block macro line for one of +names+:
        #   lutaml_klass_table::models.xmi[package="X", name="Y"]
        #   lutaml_ea_diagram::[name="Fig", base_path="./xmi-images"]
        # Returns [name, target, attrs] or nil. Positional attributes are
        # stored under their 1-based position.
        def block_macro(line, names)
          match = /\A([a-z0-9_]+)::([^\[]*)\[(.*)\]\s*\z/.match(
            line.to_s.chomp,
          )
          return nil unless match && names.include?(match[1])

          attrs = {}
          position = 0
          split_tokens(match[3]).each do |token|
            name, value = parse_token(token)
            if name
              attrs[name] = value
            else
              position += 1
              attrs[position] = value
            end
          end
          [match[1], match[2].strip, attrs]
        end

        # An inline macro occurrence in the body of a line:
        # `lutaml_figure::[package="X", name="Y"]`. Returns [start, end, attrs]
        # for the first match at or after +offset+.
        def inline_macro(text, name, from = 0)
          pattern = /#{Regexp.escape(name)}::\[([^\]]*)\]/
          match = pattern.match(text, from)
          return nil unless match

          attrs = {}
          split_tokens(match[1]).each do |token|
            attr_name, value = parse_token(token)
            attrs[attr_name] = value if attr_name
          end
          [match.begin(0), match.end(0), attrs]
        end

        # A directive attribute list line:
        #   [lutaml_gml_dictionary,"path",context=dict]
        #   [lutaml_diagram]
        # Returns [style, positionals, attrs] or nil.
        def attrlist_line(line)
          match = /\A\[(.+)\]\s*\z/.match(line.to_s.chomp)
          match && parse_attrlist(match[1])
        end

        def parse_attrlist(text)
          tokens = split_tokens(text)
          return [nil, [], {}] if tokens.empty?

          style = nil
          positionals = []
          attrs = {}
          tokens.each_with_index do |token, index|
            name, value = parse_token(token)
            if name
              attrs[name] = value
            elsif index.zero?
              style = value
            else
              positionals << value
            end
          end
          [style, positionals, attrs]
        end

        def split_tokens(text)
          tokens = []
          current = +""
          quote = nil
          escaped = false
          text.to_s.each_char do |char|
            if escaped
              current << char
              escaped = false
            elsif char == "\\"
              escaped = true
              current << char
            elsif quote
              current << char
              quote = nil if char == quote
            elsif char == '"' || char == "'"
              quote = char
              current << char
            elsif char == ","
              tokens << current.strip
              current = +""
            else
              current << char
            end
          end
          tokens << current.strip
          tokens.reject(&:empty?)
        end

        def parse_token(token)
          index = token.index("=")
          return [nil, unquote(token)] unless index

          name = token[0...index].strip
          return [nil, unquote(token)] if name.empty?

          [name, unquote(token[(index + 1)..].strip)]
        end

        def unquote(value)
          text = value.to_s.strip
          if (text.start_with?('"') && text.end_with?('"')) ||
              (text.start_with?("'") && text.end_with?("'"))
            text[1..-2].to_s.gsub(/\\(["'\\])/, '\1')
          else
            text
          end
        end

        # Parse the inside of a macro attribute list into a hash of named
        # attributes (quotes and bare values).
        def attributes(text)
          attrs = {}
          split_tokens(text).each do |token|
            name, value = parse_token(token)
            attrs[name] = value if name
          end
          attrs
        end
      end
    end
  end
end
