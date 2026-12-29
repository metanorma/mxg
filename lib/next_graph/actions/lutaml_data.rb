# frozen_string_literal: true

require "json"
require "liquid"
require "yaml"

module NextGraph
  # lutaml.data — LutaML data (definitions + instances) rendered through a
  # Liquid template. Definitions are an LML model or an XSD schema; the
  # instances are an LML instance, YAML, JSON, or XML document bound
  # against an XSD schema. The loaded data is exposed to the template under
  # the `context` arg (default `lutaml_data`).
  class LutamlData < GraphProcessAction
    method_name "data"

    DEFAULT_CONTEXT = "lutaml_data"

    def call
      definitions = inputs.fetch("definitions")
      instances = inputs.fetch("instances")
      definitions_path = definitions.path or
        raise GraphActionError, "lutaml.data: definitions model has no file"
      instances_path = instances.path or
        raise GraphActionError, "lutaml.data: instances model has no file"
      format = (process.args["format"] || "adoc").to_s
      context_name = (process.args["context"] || DEFAULT_CONTEXT).to_s

      data = load_data(definitions_path, instances_path)
      template = ::Liquid::Template.parse(
        File.read(template_path, encoding: "UTF-8"),
      )
      text = template.render(context_name => deep_stringify(data))

      out = File.join(
        step_dir,
        File.basename(instances_path, File.extname(instances_path)) +
          ".#{format}",
      )
      File.write(out, text)
      kind = target_kind || (format == "md" ? "file:md" : "file:metanorma+adoc")
      GraphModel.new(id: result_id, kind: kind, content: text, path: out,
                     provenance: provenance)
    end

    private

    def template_path
      raw = process.args["template"]
      if raw.nil? || raw.to_s.empty?
        raise GraphActionError, "lutaml.data: no template arg"
      end

      base = workspace&.sample || "."
      path = File.expand_path(raw.to_s, base)
      return path if File.file?(path)

      raise GraphActionError, "lutaml.data: template not found: #{raw}"
    end

    def load_data(definitions_path, instances_path)
      if File.extname(definitions_path).downcase == ".xsd"
        load_xml_data(definitions_path, instances_path)
      else
        load_lml_data(definitions_path, instances_path)
      end
    end

    def load_xml_data(definitions_path, instances_path)
      unless File.extname(instances_path).downcase == ".xml"
        raise GraphActionError,
              "lutaml.data: XSD definitions require an XML instance file"
      end

      loader_class = xml_data_loader_class
      location = process.args["location"]
      location = if location
                   File.expand_path(location.to_s,
                                    workspace&.sample || ".")
                 else
                   File.dirname(definitions_path)
                 end
      loader_class.new.load(
        definitions_path, instances_path, location: location,
      )
    rescue GraphActionError
      raise
    rescue StandardError => e
      raise GraphActionError, "lutaml.data: #{e.message}"
    end

    # Load the plugin's XML data loader and the sibling model classes it
    # references without loading the plugin's document preprocessors.
    def xml_data_loader_class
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
      raise GraphActionError,
            "lutaml.data: metanorma-plugin-lutaml is not available (#{e.message})"
    end

    def load_lml_data(definitions_path, instances_path)
      require "lutaml/lml"

      compiler = ::Lutaml::Lml::ModelCompiler.new
      compiler.compile(File.new(definitions_path, encoding: "UTF-8"))
      case File.extname(instances_path).downcase
      when ".lml"
        load_lml_instances(instances_path, compiler)
      when ".yaml", ".yml"
        load_structured_instances(instances_path, compiler) do |path|
          YAML.safe_load(File.read(path, encoding: "UTF-8"),
                         permitted_classes: [Date, Time], aliases: true)
        end
      when ".json"
        load_structured_instances(instances_path, compiler) do |path|
          JSON.parse(File.read(path, encoding: "UTF-8"))
        end
      else
        raise GraphActionError,
              "lutaml.data: unsupported instances file #{instances_path}"
      end
    end

    def load_lml_instances(path, compiler)
      document = ::Lutaml::Lml.parse_document(
        File.new(path, encoding: "UTF-8"),
      )
      root = document.instance
      return {} unless root

      { root.type.to_s => compiler.hydrate(document) }
    end

    def load_structured_instances(path, compiler)
      data = yield path
      entries = data.is_a?(Array) ? data : [data]
      entries.each_with_object({}) do |entry, result|
        unless entry.is_a?(Hash) && entry["type"]
          raise GraphActionError,
                "lutaml.data: instance in #{path} is missing the `type` key"
        end

        type = entry["type"].to_s
        attributes = entry.reject { |key, _| key == "type" }
        klass = compiler.compiled_classes[type.split("::").last]
        unless klass
          raise GraphActionError,
                "lutaml.data: unknown type `#{type}` in #{path}"
        end

        result[type] = klass.from_hash(attributes)
      end
    end

    # Liquid resolves variable lookups by string keys; the compiled LML
    # models hash with symbols.
    def deep_stringify(value)
      case value
      when Hash
        value.each_with_object({}) do |(key, item), result|
          result[key.to_s] = deep_stringify(item)
        end
      when Array
        value.map { |item| deep_stringify(item) }
      else
        value
      end
    end
  end
end
