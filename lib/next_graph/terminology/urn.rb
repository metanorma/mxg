# frozen_string_literal: true

module NextGraph
  module Terminology
    # Value object encapsulating URN semantics for terminology datasets.
    #
    # Normalises a URN prefix (stripping any trailing wildcard `:*`) and
    # composes leaf URNs:
    #
    # - `#for_schema(id)`   → `<base>:tech:<id>`
    # - `#for_term(id)`     → `<base>:term:<id>`
    # - `#for_entity(ref)`  → `<base>:tech:<ref>`
    #
    # The wildcard form is preserved via `#wildcard` and `#aliases` so
    # callers can populate `urnAliases` in register.yaml.
    class Urn
      WILDCARD_SUFFIX = ":*"
      TECH_COMPONENT = "tech"
      TERM_COMPONENT = "term"

      attr_reader :base

      def initialize(raw)
        @base = raw.to_s.sub(/#{Regexp.escape(WILDCARD_SUFFIX)}\z/o, "")
      end

      def to_s
        base
      end

      def wildcard
        "#{base}#{WILDCARD_SUFFIX}"
      end

      def aliases
        [wildcard]
      end

      def for_schema(schema_id)
        compose(TECH_COMPONENT, schema_id)
      end

      def for_term(concept_identifier)
        compose(TERM_COMPONENT, concept_identifier)
      end

      def for_entity(full_ref)
        compose(TECH_COMPONENT, full_ref)
      end

      private

      def compose(component, identifier)
        "#{base}:#{component}:#{identifier}"
      end
    end
  end
end
