# frozen_string_literal: true

require "date"
require "json"
require "yaml"

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # Model loading and data rendering API for the `lutaml.*` processor
      # actions: each processor method is a thin adapter over these family
      # functions, so the plugin family owns the engine calls.
      module ModelApi
        GML_NAMESPACE = 'xmlns:gml="http://www.opengis.net/gml"'
        GML_32_NAMESPACE = 'xmlns:gml="http://www.opengis.net/gml/3.2"'
        DATA_FILE_EXTENSIONS = %w[.lml .yaml .yml .json .xml].freeze

        # Load one model by processor method kind:
        #   :express, :diagram, :ea_xmi, :ea_uml, :gml_dictionary,
        #   :xsd, :jsonschema.
        def load_model(kind, path: nil, content: nil)
          case kind.to_sym
          when :express then load_express(path)
          when :diagram then load_diagram(path: path, content: content)
          when :ea_xmi then load_ea_xmi(path)
          when :ea_uml then load_ea_uml(path)
          when :gml_dictionary then load_gml_dictionary(path)
          when :xsd then load_xsd(path)
          when :jsonschema then load_jsonschema(path)
          else
            raise ArgumentError, "unknown LutaML model kind: #{kind.inspect}"
          end
        end

        # Render a LutaML data instance (LML, YAML, JSON or XSD-bound XML)
        # through a Liquid template. Returns the rendered String.
        def render_data(definitions_path:, instances_path:, template:,
                        format: "adoc", context: "lutaml_data",
                        location: nil, base_dir: nil)
          data = load_data_instances(definitions_path, instances_path,
                                     location: location)
          render_data_template(template, context, data,
                               base_dir: base_dir ||
                                 File.dirname(definitions_path))
        end

        private

        def require_path!(path, kind)
          return path unless path.nil? || path.to_s.empty?

          raise ArgumentError, "lutaml.#{kind}: model has no file"
        end

        def load_express(path)
          require "expressir"
          repository = ::Expressir::Express::Parser.from_file(
            require_path!(path, "express")
          )
          schema = Array(repository.schemas).first
          raise ArgumentError, "lutaml.express: no schema in #{path}" unless schema

          schema
        end

        def load_diagram(path: nil, content: nil)
          require "lutaml/lml"
          if path
            ::Lutaml::Lml.parse(File.new(path, encoding: "UTF-8"))
          elsif content
            ::Lutaml::Lml.parse(content.to_s)
          else
            raise ArgumentError, "lutaml.diagram: source has no file or content"
          end
        end

        def load_ea_xmi(path)
          require "lutaml/model"
          require "lutaml/uml"
          require "ea"
          require "ea/xmi"
          ::Ea::Xmi::Parser.parse(require_path!(path, "ea-xmi"))
        end

        def load_ea_uml(path)
          require "lutaml/model"
          require "lutaml/uml"
          require "ea"
          path = require_path!(path, "ea-uml")
          if File.extname(path).downcase == ".lur"
            require "lutaml/uml_repository"
            ::Lutaml::UmlRepository::Repository.from_file(path).document
          else
            ::Ea.to_uml(path)
          end
        end

        def load_gml_dictionary(path)
          require "ogc/gml"
          xml = File.read(require_path!(path, "gml-dictionary"),
                          encoding: "UTF-8")
            .gsub(GML_NAMESPACE, GML_32_NAMESPACE)
          ::Ogc::Gml::Dictionary.from_xml(xml)
        end

        def load_xsd(path)
          require "lutaml/model"
          require "lutaml/xml/schema"
          path = require_path!(path, "xsd")
          ::Lutaml::Xml::Schema::Xsd.parse(
            File.read(path, encoding: "UTF-8"),
            location: File.dirname(path),
          )
        end

        def load_jsonschema(path)
          require "lutaml/jsonschema"
          schema_set = ::Lutaml::Jsonschema::SchemaSet.load_from_files(
            require_path!(path, "jsonschema")
          )
          schema = schema_set.schemas.values.first
          raise ArgumentError, "lutaml.jsonschema: no schema in #{path}" unless schema

          schema
        end

        def load_data_instances(definitions_path, instances_path, location: nil)
          xsd = File.extname(definitions_path).downcase == ".xsd"
          if xsd
            unless File.extname(instances_path).downcase == ".xml"
              raise ArgumentError,
                    "XSD definitions require an XML instance file"
            end
            return load_xml_instances(
              definitions_path, instances_path,
              location: location || File.dirname(definitions_path)
            )
          end

          load_lml_instances_from(definitions_path, instances_path)
        end

        def load_xml_instances(definitions_path, instances_path, location:)
          loader = xml_data_loader
          loader.new.load(definitions_path, instances_path,
                          location: location)
        rescue loader::Error => e
          raise ArgumentError, "lutaml.data: #{e.message}"
        end

        # Load the plugin's XML data loader and the sibling model classes it
        # references without loading the plugin's document preprocessors.
        def xml_data_loader
          %w[
            metanorma/plugin/lutaml/ractor_store
            metanorma/plugin/lutaml/xml_data_binding_guard
            metanorma/plugin/lutaml/xml_data_substitution
            metanorma/plugin/lutaml/xml_data_value_check
            metanorma/plugin/lutaml/xml_data_view
            metanorma/plugin/lutaml/xml_data_loader
          ].each { |file| require file }
          ::Metanorma::Plugin::Lutaml::XmlDataLoader
        rescue LoadError => e
          raise ArgumentError,
                "lutaml.data: metanorma-plugin-lutaml is not available " \
                "(#{e.message})"
        end

        def load_lml_instances_from(definitions_path, instances_path)
          require "lutaml/lml"
          compiler = ::Lutaml::Lml::ModelCompiler.new
          compiler.compile(File.new(definitions_path, encoding: "UTF-8"))
          instances = case File.extname(instances_path).downcase
                      when ".lml"
                        load_lml_file_instances(instances_path, compiler)
                      when ".json"
                        load_structured_instances(instances_path, compiler) do |path|
                          JSON.parse(File.read(path, encoding: "UTF-8"))
                        end
                      when ".yaml", ".yml"
                        load_structured_instances(instances_path, compiler) do |path|
                          YAML.safe_load(
                            File.read(path, encoding: "UTF-8"),
                            permitted_classes: [Date, Time], aliases: true,
                          )
                        end
                      else
                        raise ArgumentError,
                              "lutaml.data: unsupported instances file " \
                              "#{File.basename(instances_path)}"
                      end
          instances.to_h
        end

        def load_lml_file_instances(path, compiler)
          require "lutaml/lml"
          doc = ::Lutaml::Lml.parse_document(File.new(path, encoding: "UTF-8"))
          root = doc.instance
          return [] unless root

          [[root.type.to_s, compiler.hydrate(doc)]]
        rescue StandardError => e
          raise ArgumentError,
                "lutaml.data: failed to parse LutaML instances in " \
                "`#{path}`: #{e.message}"
        end

        def load_structured_instances(path, compiler)
          data = yield(path)
          entries = data.is_a?(Array) ? data : [data]
          entries.map do |entry|
            build_structured_entry(path, compiler, entry)
          end
        rescue ArgumentError
          raise
        rescue StandardError => e
          raise ArgumentError,
                "lutaml.data: failed to load data instances in " \
                "`#{path}`: #{e.message}"
        end

        def build_structured_entry(path, compiler, entry)
          type = entry.delete("type")
          unless type
            raise ArgumentError,
                  "lutaml.data: instance in `#{path}` is missing the " \
                  "`type` key"
          end

          type_name = demodulize(type)
          klass = compiler.compiled_classes[type_name]
          unless klass
            raise ArgumentError,
                  "lutaml.data: unknown type `#{type}` in `#{path}`"
          end

          [type_name, klass.from_hash(entry)]
        end

        def demodulize(name)
          name.to_s.split("::").last
        end

        def render_data_template(template, context, data, base_dir:)
          require "liquid"
          require "metanorma-plugin-lutaml"

          document = Document.new(
            Context.new(
              base_dir: base_dir,
              docfile: File.join(base_dir.to_s.empty? ? "." : base_dir,
                                 "document.adoc"),
            )
          )
          rendered, errors =
            ::Metanorma::Plugin::Lutaml::Utils.render_liquid_string(
              template_string: template.to_s,
              contexts: { context.to_s => deep_stringify(data) },
              document: document,
              include_path: base_dir,
            )
          unless errors.empty?
            raise ArgumentError,
                  "lutaml.data: template render error: " \
                  "#{errors.first.message}"
          end

          rendered
        end

        # Liquid resolves variable lookups by string keys; the compiled
        # LML models hash with symbols.
        def deep_stringify(value)
          case value
          when Hash
            value.transform_keys(&:to_s)
              .transform_values { |v| deep_stringify(v) }
          when Array
            value.map { |v| deep_stringify(v) }
          else
            value
          end
        end
      end

      include ModelApi
    end
  end
end
