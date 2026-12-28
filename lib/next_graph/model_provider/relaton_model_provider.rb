# frozen_string_literal: true

require "lutaml/model"

module NextGraph
  # RelatonModelProvider — Relaton's LutaML bibliographic models.
  class RelatonModelProvider < ModelProvider
    class << self
      def provider_name
        "relaton"
      end

      def kinds
        [
          "relaton:bibitem@1",
          "relaton:bibdata@1",
          "relaton:bibliographic-item@1"
        ]
      end

      def model_class(kind)
        require "relaton"

        case kind
        when "relaton:bibitem@1"
          Relaton::Bib::Bibitem
        when "relaton:bibdata@1"
          Relaton::Bib::Bibdata
        when "relaton:bibliographic-item@1"
          Relaton::Bib::Item
        else
          raise GraphResolutionError, "relaton provider has no model for kind #{kind}"
        end
      end

      def load(kind, path, format: :yaml)
        klass = model_class(kind)
        source = File.read(path)
        case format
        when :xml
          klass.from_xml(source)
        else
          klass.from_yaml(source)
        end
      end
    end
  end
end
