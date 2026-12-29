# frozen_string_literal: true

require "json"
require "fileutils"

module NextGraph
  # The content-addressed target cache: one entry per produced target keyed
  # by the digest of its processor method, args, engine version and input
  # keys (which, recursively, makes the key a content hash of the source
  # inputs). A cache hit rehydrates the built GraphModel from the entry
  # (provided the files it references still exist); a miss runs the action
  # and writes the entry when the model can be represented faithfully.
  #
  # Models whose content is a live model object (Ceradoc document, Relativ
  # model, collection graph) are not cacheable unless their action declares
  # that content may be omitted (metanorma.compile-documents: its children
  # reload from their presentation XML downstream).
  class GraphCache
    SCHEMA_VERSION = "1"

    attr_reader :dir, :enabled

    def initialize(dir, enabled: true)
      @dir = dir
      @enabled = enabled
    end

    def enabled?
      @enabled == true
    end

    def entry_path(key)
      File.join(@dir, "#{key}.json")
    end

    # read one cache entry; nil when absent, malformed, or the model's files
    # are gone
    def read(key)
      return nil unless enabled?

      path = entry_path(key)
      return nil unless File.file?(path)

      data = parse_entry(path)
      return nil unless data && data["schema_version"] == SCHEMA_VERSION && data["key"] == key

      model = decode_model(data["model"])
      return nil if model.nil? || !files_exist?(model)

      model
    end

    # write one cache entry; returns true when stored, false when the model
    # cannot be represented
    def write(key, model, allow_content_omission: false)
      return false unless enabled?

      descriptor = encode_model(model, allow_content_omission: allow_content_omission)
      return false if descriptor.nil?

      FileUtils.mkdir_p(@dir)
      payload = {
        "schema_version" => SCHEMA_VERSION,
        "key" => key,
        "target" => model.id,
        "kind" => model.kind,
        "model" => descriptor,
      }
      File.write(entry_path(key), JSON.pretty_generate(payload))
      true
    rescue SystemCallError
      false
    end

    def clear
      return unless File.directory?(@dir)

      Dir.children(@dir).each do |name|
        path = File.join(@dir, name)
        File.delete(path) if File.file?(path)
      end
    end

    private

    def parse_entry(path)
      JSON.parse(File.read(path))
    rescue JSON::ParserError, SystemCallError
      nil
    end

    def files_exist?(model)
      (model.path.nil? || File.exist?(model.path)) &&
        (model.root.nil? || File.exist?(model.root)) &&
        model.children.all? { |child| child.is_a?(GraphObject) ? files_exist?(child) : true }
    end

    # --- encoding --------------------------------------------------------

    def encode_model(model, allow_content_omission:)
      return nil unless model.is_a?(GraphModel)

      children = []
      model.children.each do |child|
        return nil unless child.is_a?(GraphModel)

        encoded = encode_model(child, allow_content_omission: allow_content_omission)
        return nil if encoded.nil?

        children << encoded
      end

      content, content_ok = encode_content(model.content, model.children,
                                          allow_content_omission: allow_content_omission)
      return nil if !content_ok && !allow_content_omission

      content = nil unless content_ok
      emission, emission_ok = encode_emission(model.emission)
      return nil unless emission_ok

      {
        "id" => model.id,
        "kind" => model.kind,
        "path" => model.path,
        "root" => model.root,
        "source_path" => model.source_path,
        "attributes" => GraphCanonical.value(model.attributes),
        "aliases" => model.aliases,
        "attach_to" => model.attach_to,
        "provenance" => encode_provenance(model.provenance),
        "children" => children,
        "content" => content,
        "emission" => emission,
      }
    end

    UNENCODABLE = Object.new
    private_constant :UNENCODABLE

    def encode_content(content, children, allow_content_omission:)
      case content
      when nil, true, false, String, Integer, Float
        [content, true]
      when Array
        if !children.empty? && content.all? { |item| children.any? { |child| child.equal?(item) } }
          [{ "$children" => true }, true]
        else
          encoded = encode_json_value(content)
          encoded.equal?(UNENCODABLE) ? [nil, false] : [encoded, true]
        end
      when GraphRecord
        encoded = encode_json_value(content)
        encoded.equal?(UNENCODABLE) ? [nil, false] : [encoded, true]
      when Hash
        encoded = encode_json_value(content)
        encoded.equal?(UNENCODABLE) ? [nil, false] : [{ "$hash" => encoded }, true]
      else
        [nil, false]
      end
    end

    def encode_json_value(value)
      case value
      when nil, true, false, String, Integer, Float then value
      when Symbol then value.to_s
      when GraphRecord
        pairs = value.map { |key, item| [key.to_s, encode_json_value(item)] }
        return UNENCODABLE if pairs.any? { |_, item| item.equal?(UNENCODABLE) }

        { "$record" => pairs }
      when Array
        values = value.map { |item| encode_json_value(item) }
        values.any? { |item| item.equal?(UNENCODABLE) } ? UNENCODABLE : values
      when Hash
        map = {}
        value.each do |key, item|
          encoded = encode_json_value(item)
          return UNENCODABLE if encoded.equal?(UNENCODABLE)

          map[key.to_s] = encoded
        end
        map
      else
        UNENCODABLE
      end
    end

    def encode_provenance(provenance)
      return nil unless provenance

      {
        "processor" => provenance.processor,
        "method" => provenance.method,
        "step" => provenance.step,
        "source" => provenance.source,
        "output" => provenance.output,
      }.compact
    end

    def encode_emission(emission)
      return [nil, true] if emission.nil?

      encoded = encode_json_value(emission)
      encoded.equal?(UNENCODABLE) ? [nil, false] : [encoded, true]
    end

    # --- decoding --------------------------------------------------------

    def decode_model(descriptor)
      return nil unless descriptor.is_a?(Hash)

      children = Array(descriptor["children"]).filter_map { |child| decode_model(child) }
      content = decode_content(descriptor["content"], children)
      GraphModel.new(
        id: descriptor["id"],
        kind: descriptor["kind"],
        path: descriptor["path"],
        root: descriptor["root"],
        source_path: descriptor["source_path"],
        attributes: GraphRecord.from(descriptor["attributes"] || {}),
        aliases: descriptor["aliases"] || [],
        attach_to: descriptor["attach_to"],
        children: children,
        content: content,
        provenance: decode_provenance(descriptor["provenance"]),
        emission: decode_emission(descriptor["emission"]),
      )
    end

    def decode_content(value, children)
      case value
      when Hash
        return children if value["$children"] == true
        return GraphRecord.new(value["$record"].map { |key, item| [key, decode_json_value(item)] }) if value.key?("$record")
        return decode_json_value(value["$hash"]) if value.key?("$hash")

        decode_json_value(value)
      when Array
        value.map { |item| decode_json_value(item) }
      else
        value
      end
    end

    def decode_json_value(value)
      case value
      when Array
        value.map { |item| decode_json_value(item) }
      when Hash
        if value.key?("$record")
          GraphRecord.new(value["$record"].map { |key, item| [key, decode_json_value(item)] })
        else
          value.each_with_object({}) { |(key, item), map| map[key] = decode_json_value(item) }
        end
      else
        value
      end
    end

    def decode_provenance(data)
      return nil unless data.is_a?(Hash)

      GraphProvenance.new(
        processor: data["processor"], method: data["method"],
        step: data["step"], source: data["source"], output: data["output"],
      )
    end

    def decode_emission(value)
      decode_json_value(value)
    end
  end
end
