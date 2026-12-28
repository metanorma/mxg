# frozen_string_literal: true

require "moxml"
require "metanorma-utils"
require "metanorma/converter/regex"
require "metanorma/cleanup/xref"

module NextGraph
  class MetanormaProcessor < Processor
    # Parses a Metanorma cross-reference target through Metanorma's own
    # compound-location cleanup: a plain target names one anchor; a
    # compound target (for example `a;to:through!b`) names a location for
    # each anchor it references. The tree is Moxml (no Nokogiri).
    class XrefTargets
      include Metanorma::Standoc::Xref

      def initialize(target)
        @target = target
        @log = self
      end

      def to_a
        document = Moxml.new(:leptris).parse("<root><xref/></root>")
        document.root.elements.first["target"] = @target
        xref_compound_cleanup(document)
        xref_compound_wrapup(document)
        targets = document.xpath("//location/@target").map(&:text)
        targets.empty? ? [@target] : targets
      end

      # Metanorma's Xref module reports invalid compound connectives to a
      # log; the graph only resolves the parsed target set.
      def add(*); end
    end
  end
end
