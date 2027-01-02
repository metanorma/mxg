# frozen_string_literal: true

module NextGraph
  # Converts EXPRESS schema identifiers into human-readable display names.
  #
  # Naming is profile-driven: the profile declares the suffixes stripped
  # from the identifier (with their parenthesised labels) and the acronyms
  # preserved during title-casing. The ISO 10303 profile reproduces the
  # historical behavior — ARM/MIM/BOM labels and the ISO acronym set; the
  # generic profile strips nothing and applies plain title-casing.
  module SchemaNaming
    # Lowercase function words (ISO title-case convention).
    LOWERCASE_WORDS = %w[a an and as for in of on or the to].freeze

    class << self
      # Produce a human-readable display name from a schema identifier.
      #
      #   SchemaNaming.display_name("topology_schema")
      #   # => "Topology"
      #   SchemaNaming.display_name("Activity_method_assignment_mim")
      #   # => "Activity Method Assignment (MIM)"
      def display_name(schema_id, profile: nil)
        profile_obj = SchemaProfile.fetch(profile)
        base, label = decompose(schema_id.to_s, profile_obj.suffix_labels)
        title_cased = title_case(base, profile_obj)
        label ? "#{title_cased} (#{label})" : title_cased
      end

      # Produce a prefixed display name with the schema category
      # ("Resource: Topology", "Module: Activity (ARM)").
      def prefixed_name(schema_id, path: nil, profile: nil)
        profile_obj = SchemaProfile.fetch(profile)
        type = profile_obj.classify(id: schema_id, path: path)
        prefix = category_prefix(type)
        "#{prefix}: #{display_name(schema_id, profile: profile_obj)}"
      end

      # The category prefix of a schema type.
      def category_prefix(type)
        SchemaCategory.for_type(type).prefix
      end

      private

      # Split a schema id into [base_without_suffix, suffix_label_or_nil].
      def decompose(schema_id, suffix_labels)
        suffix_labels.each do |suffix, label|
          if schema_id.end_with?(suffix)
            return [schema_id.delete_suffix(suffix), label]
          end
        end
        [schema_id, nil]
      end

      # Title-case a snake_case identifier, preserving acronyms. Collapses
      # runs of underscores (leading, trailing, consecutive) into single
      # word separators.
      def title_case(name, profile_obj)
        words = name.tr("_", " ").split
        words.each_with_index.map do |word, index|
          capitalize_word(word, profile_obj: profile_obj, first: index.zero?)
        end.join(" ")
      end

      # Capitalise one word, preserving acronyms and lowercasing function
      # words (except when first in the name).
      def capitalize_word(word, profile_obj:, first: false)
        lower = word.downcase
        return word.upcase if profile_obj.acronyms.include?(lower)
        return word.upcase if profile_obj.acronym_patterns.any? { |re| re.match?(lower) }
        return word.downcase if LOWERCASE_WORDS.include?(lower) && !first

        word.capitalize
      end
    end
  end
end
