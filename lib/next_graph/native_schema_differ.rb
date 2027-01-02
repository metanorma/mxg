# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # The native EXPRESS schema differ: compares two EXPRESS schema source
  # files through Expressir's structural SchemaCompare and semantic
  # ChangeClassification, producing the same Expressir::Changes::
  # SchemaChange model the eengine XML converter produces.
  class NativeSchemaDiffer
    KINDS = {
      constants: "CONSTANT",
      types: "TYPE",
      entities: "ENTITY",
      subtype_constraints: "SUBTYPE_CONSTRAINT",
      functions: "FUNCTION",
      rules: "RULE",
      procedures: "PROCEDURE",
    }.freeze

    attr_reader :trial_path, :reference_path

    def initialize(trial_path, reference_path)
      @trial_path = trial_path
      @reference_path = reference_path
    end

    # The classified structural deltas of the reference → trial pair as
    # [collection, Expressir delta] pairs.
    def deltas
      @deltas ||= build_deltas
    end

    def changed?
      deltas.any?
    end

    # The schema id the change file names: the trial file basename minus a
    # trailing numeric edition suffix.
    def schema_name
      @schema_name ||= self.class.schema_name(trial_path)
    end

    def self.schema_name(path)
      File.basename(path, ".exp").sub(/_\d+\z/, "")
    end

    # Build (or update, when an existing change schema is given) the
    # Expressir::Changes::SchemaChange for this pair.
    def to_schema_change(version:, existing_change_schema: nil)
      require "expressir"
      require "expressir/changes"

      change = existing_change_schema ||
        Expressir::Changes::SchemaChange.new(schema: schema_name)
      change.add_or_update_version(version.to_i, nil, change_sections)
      change
    end

    private

    def build_deltas
      require "expressir"

      base = parse_first(reference_path)
      revised = parse_first(trial_path)
      Expressir::Express::SchemaCompare::COLLECTIONS.flat_map do |collection|
        pair = Expressir::Express::SchemaCompare
          .collection_deltas(base, revised, collection)
        Expressir::Express::ChangeClassification.apply(pair, base)
        pair.sort_by { |delta| [delta.path, delta.op.to_s] }
            .map { |delta| [collection, delta] }
      end
    end

    def parse_first(path)
      repository = Expressir::Express::Parser.from_file(path)
      repository.schemas.first or
        raise GraphExecutionError,
              "native schema differ: no schema in #{path}"
    end

    def change_sections
      additions = []
      deletions = []
      modifications = {}
      modification_order = []
      deltas.each do |collection, delta|
        kind = KINDS.fetch(collection)
        segments = delta.path.split(".")
        if segments.size == 2
          apply_item_delta(segments[1], kind, delta.op, additions, deletions,
                           modifications, modification_order)
        else
          apply_attribute_delta(kind, segments[1], segments[2..].join("."),
                                delta.op, modifications, modification_order)
        end
      end
      {
        additions: additions,
        modifications: modification_order.map do |key|
          item_change(key[0], key[1], *modifications[key])
        end,
        deletions: deletions,
      }
    end

    def apply_item_delta(name, kind, op, additions, deletions, modifications,
                         modification_order)
      case op
      when :added
        additions << item_change(kind, name, "#{kind} #{name} added")
      when :removed
        deletions << item_change(kind, name, "#{kind} #{name} removed")
      when :changed
        add_modification(modifications, modification_order, [kind, name],
                         "#{kind} #{name} modified")
      end
    end

    def apply_attribute_delta(kind, entity_name, attribute_name, op,
                              modifications, modification_order)
      text = attribute_description(kind, entity_name, attribute_name, op)
      add_modification(modifications, modification_order,
                       [kind, entity_name], text)
    end

    def add_modification(modifications, order, key, description)
      order << key unless modifications.key?(key)
      (modifications[key] ||= []) << description
    end

    def attribute_description(kind, entity_name, attribute_name, op)
      action = case op
               when :added then "added"
               when :removed then "removed"
               else "modified"
               end
      "#{kind} #{entity_name}: Attribute #{attribute_name} #{action}"
    end

    def item_change(kind, name, *descriptions)
      Expressir::Changes::ItemChange.new(type: kind, name: name,
                                         description: descriptions)
    end
  end
end
