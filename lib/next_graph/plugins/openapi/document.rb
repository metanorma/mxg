# frozen_string_literal: true

module NextGraph
  module Plugins
    class Openapi < Plugin
      # Loads and parses OpenAPI documents through lutaml-openapi. The
      # single entry point for the directive splicer and the plugin's
      # public `parse_document` / `load_document` methods.
      module Document
        class << self
          # Parse an OpenAPI source string into a Lutaml::Openapi::Document.
          def parse(text)
            require "lutaml/openapi"
            ::Lutaml::Openapi.parse(text)
          end

          # Load and parse the OpenAPI document at +path+. Relative paths
          # resolve against +base_dir+ when given, else the working
          # directory.
          def load(path, base_dir: nil)
            parse(::File.read(expand(path, base_dir), encoding: "UTF-8"))
          end

          # Whether lutaml-openapi is loadable in this bundle.
          def available?
            require "lutaml/openapi"
            true
          rescue LoadError
            false
          end

          private

          def expand(path, base_dir)
            base = base_dir.to_s
            ::File.expand_path(path.to_s, base.empty? ? "." : base)
          end
        end
      end
    end
  end
end
