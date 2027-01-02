# frozen_string_literal: true

require "metanorma-plugin-lutaml"

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # Pure port of the plugin's XMI partial-load registry: the klass and
      # enum table macros of plateau-scale documents load only the package
      # slice each macro needs instead of materializing the whole XMI tree.
      #
      # The legacy registry lives in the plugin-lutaml gem's
      # xmi_partial_load_registry.rb, which also defines an Asciidoctor
      # preprocessor class at load time. The mxg model front end never loads
      # Asciidoctor, so this module carries the pure slicing/prepare support
      # and replaces the gem's constant in the plugin namespace.
      module XmiPartialLoadRegistry
        MACRO_REGEXP = /lutaml_(?:klass|enum)_table::([^\[<]+)\[([^\]]*)\]/
        MIN_SOURCE_BYTES = 2 * 1024 * 1024
        WHOLE_LOAD_REGEXP = /\A:lutaml-ea-xmi-load:\s*whole\s*$/

        STATE_KEY = :lutaml_plugin_xmi_partial_load_state

        class << self
          # Rewrites (xmi_path, name_path) to the partial-load form of the
          # macro's class: [path, bare name, slice token]. The token is nil
          # when no slice was prepared, in which case the macro whole-loads
          # the source unchanged.
          def rewrite(xmi_path, name_path)
            return [xmi_path, name_path, nil] if qea_source?(xmi_path)

            registry = state[:registry]
            return [xmi_path, name_path, nil] unless registry

            entry = registry[xmi_path]
            return whole_load_fallback(xmi_path, name_path) unless entry

            group_key = entry[name_path] || entry[bare_name(name_path)]
            return whole_load_fallback(xmi_path, name_path) unless group_key

            [xmi_path, bare_name(name_path), [xmi_path, group_key]]
          end

          def qea_source?(path)
            path.to_s.downcase.end_with?(".qea")
          end

          def slice_string(token)
            state[:slices][token]
          end

          def slice_bytes(token)
            state[:slices][token]&.bytesize
          end

          def slice?(xmi_path)
            registry = state[:registry]
            return false unless registry

            entry = registry[xmi_path]
            !entry.nil? && entry.any?
          end

          def reset!
            ::Metanorma::Plugin::Lutaml::RactorStore.reset!(STATE_KEY)
            ::Metanorma::Plugin::Lutaml::XmiCache.xmi_parse_cache
              .clear_slices
          end

          def prepare(document, lines)
            unless enabled?(document, lines)
              reset!
              return
            end

            groups = collect_groups(document, lines)
            if groups.empty?
              # A fragment of a larger document must not wipe the slices
              # prepared for the enclosing document.
              reset! if document.attributes["docfile"]
              return
            end

            reset!
            registry = {}
            state[:docfile] = document.attributes["docfile"]
            state[:registry] = registry
            slices = state[:slices]
            groups.each do |path, entries|
              next if qea_source?(path)
              next unless File.size(path) >= MIN_SOURCE_BYTES

              slice_groups = {}
              macro_keys = {}
              entries.each do |key, value|
                if value.is_a?(Array)
                  slice_groups[key] = value
                else
                  (macro_keys[value] ||= []) << key
                end
              end
              ::Ea::Xmi::Slicer.slices(path, slice_groups).each do |group_key, xml|
                token = [path, group_key]
                slices[token] = xml
                macro_keys[group_key]&.each do |k|
                  (registry[path] ||= {})[k] = group_key
                end
              end
            end
            state[:registry] = nil if registry.empty?
          end

          # Replaces the gem's autoloaded XmiPartialLoadRegistry constant
          # with this pure module, so the gem's pure XmiCache/XmiParseCache
          # resolve the registry without loading the Asciidoctor preprocessor
          # file.
          def install!
            mod = ::Metanorma::Plugin::Lutaml
            if mod.autoload?(:XmiPartialLoadRegistry).nil? &&
                mod.const_defined?(:XmiPartialLoadRegistry, false) &&
                mod.const_get(:XmiPartialLoadRegistry, false).equal?(self)
              return
            end

            # const_set replaces an autoload entry without triggering it.
            mod.const_set(:XmiPartialLoadRegistry, self)
          end

          private

          def state
            ::Metanorma::Plugin::Lutaml::RactorStore.fetch(STATE_KEY) do
              { registry: nil, slices: {}, docfile: nil, whole_load_warned: [] }
            end
          end

          def enabled?(document, lines)
            return false if
              document.attributes["lutaml-ea-xmi-load"] == "whole"
            return false if lines.any? { |l| l.match?(WHOLE_LOAD_REGEXP) }

            true
          end

          def whole_load_fallback(xmi_path, name_path)
            notify_whole_load_fallback(xmi_path, name_path)
            [xmi_path, name_path, nil]
          end

          def notify_whole_load_fallback(xmi_path, name_path)
            return unless whole_load_risk?(xmi_path)

            warned = [xmi_path, name_path]
            return if state[:whole_load_warned].include?(warned)

            state[:whole_load_warned] << warned
            message =
              "[metanorma-plugin-lutaml] lutaml-ea-xmi-load is partial " \
              "by default, but no slice was prepared for class " \
              "\"#{bare_name(name_path)}\" (#{name_path}) in " \
              "#{xmi_path}: #{document_label} whole-loads the " \
              "#{megabytes(xmi_path)} MB source, the memory-death path " \
              "on plateau-scale corpora. Check the macro's name and " \
              "package options, or set :lutaml-ea-xmi-load: whole to " \
              "acknowledge the whole load."
            if defined?(::Metanorma::Util) &&
                ::Metanorma::Util.respond_to?(:log)
              ::Metanorma::Util.log(message, :warn)
            else
              Kernel.warn(message)
            end
          end

          def whole_load_risk?(xmi_path)
            File.file?(xmi_path) && File.size(xmi_path) >= MIN_SOURCE_BYTES
          end

          def document_label
            docfile = state[:docfile]
            docfile ? "document #{docfile}" : "the document"
          end

          def megabytes(xmi_path)
            (File.size(xmi_path).to_f / (1024 * 1024)).round(1)
          end

          # Slices are grouped per package, not per class: the tables of
          # classes in one package share most of their closure.
          def collect_groups(document, lines)
            groups = Hash.new { |h, k| h[k] = {} }
            lines.each do |line|
              MACRO_REGEXP.match(line) do |m|
                path = ::Metanorma::Plugin::Lutaml::Utils.relative_file_path(
                  document, m[1].strip
                )
                package = m[2][/&?(?:^|,)package="([^"]+)"/, 1]
                name = m[2][/&?(?:^|,)name="([^"]+)"/, 1]
                next if name.nil?

                key = package ? "#{package}::#{name}" : name
                group_key = package || "_"
                (groups[path][group_key] ||= []) << [package, name]
                groups[path][key] = group_key
              end
            end
            groups
          end

          def bare_name(name_path)
            name_path.to_s.split("::").last
          end
        end
      end
    end
  end
end
