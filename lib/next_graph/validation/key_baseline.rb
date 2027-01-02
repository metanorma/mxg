# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  module Validation
    # One entry of a committed ratchet baseline: its stable identity key.
    class KeyEntry < Lutaml::Model::Serializable
      attribute :key, :string

      key_value do
        map "key", to: :key
      end
    end

    # The committed baseline file of the svgmap and mapping-drift gates:
    # `entries: [{key: ...}]`. A baseline floors the standing violations;
    # only a key absent from it fails the gate.
    class KeyBaseline < Lutaml::Model::Serializable
      attribute :entries, KeyEntry, collection: true

      key_value do
        map "entries", to: :entries, value_map: EMPTY
      end

      def self.from_keys(keys)
        new(entries: Array(keys).map { |key| KeyEntry.new(key: key) })
      end

      def self.load(path)
        from_yaml(File.read(path))
      rescue SystemCallError => e
        raise Error, "baseline cannot be read: #{path}: #{e.message}"
      rescue Psych::SyntaxError => e
        raise Error, "invalid baseline #{path}: #{e.problem} (line #{e.line})"
      end

      def keys
        Array(entries).map(&:key)
      end
    end
  end
end
