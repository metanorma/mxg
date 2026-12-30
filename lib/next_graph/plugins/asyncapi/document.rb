# frozen_string_literal: true

module NextGraph
  module Plugins
    class Asyncapi < Plugin
      # Loads and parses AsyncAPI documents through lutaml-asyncapi. The
      # single entry point for the directive splicer and the plugin's
      # public `parse_document` / `load_document` methods; the gem is
      # required lazily, so the family loads even where it is absent.
      module Document
        class << self
          # Parse an AsyncAPI source string into a
          # Lutaml::Asyncapi::Document.
          def parse(text)
            require_asyncapi!
            ::Lutaml::Asyncapi.parse(text)
          end

          # Load and parse the AsyncAPI document at +path+. Relative
          # paths resolve against +base_dir+ when given, else the working
          # directory.
          def load(path, base_dir: nil)
            parse(::File.read(expand(path, base_dir), encoding: "UTF-8"))
          end

          # Whether lutaml-asyncapi is loadable in this bundle.
          def available?
            require_asyncapi!
            true
          rescue ::LoadError
            false
          end

          private

          def require_asyncapi!
            require "lutaml/asyncapi"
          rescue ::LoadError => e
            raise ::LoadError,
                  "asyncapi plugin requires lutaml-asyncapi (#{e.message})"
          end

          def expand(path, base_dir)
            base = base_dir.to_s
            ::File.expand_path(path.to_s, base.empty? ? "." : base)
          end
        end
      end
    end
  end
end
