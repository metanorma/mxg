# frozen_string_literal: true

module NextGraph
  module ExpressCorpus
    # Value object encapsulating the URN semantics of an EXPRESS corpus
    # (ISO 10303 datasets): normalizes a URN base (stripping any trailing
    # wildcard `:*`) and composes leaf URNs:
    #
    # - `#for_schema(id)`   → `<base>:tech:<id>`
    # - `#for_term(id)`     → `<base>:term:<id>`
    # - `#for_entity(ref)`  → `<base>:tech:<ref>`
    #
    # The wildcard form is preserved via `#wildcard` and `#aliases`.
    class Urn
      WILDCARD_SUFFIX = ":*"
      TECH_COMPONENT = "tech"
      TERM_COMPONENT = "term"

      attr_reader :base

      def initialize(raw)
        @base = strip_wildcard(raw.to_s)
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

      # A URN base with any wildcard and any trailing `:tech` component
      # stripped, so a base that already carries `:tech` never doubles it.
      def self.strip_tech(value)
        value.to_s
          .delete_suffix(WILDCARD_SUFFIX)
          .delete_suffix(":#{TECH_COMPONENT}")
      end

      private

      def strip_wildcard(value)
        value.sub(/#{Regexp.escape(WILDCARD_SUFFIX)}\z/o, "")
      end

      def compose(component, identifier)
        "#{base}:#{component}:#{identifier}"
      end
    end
  end
end
