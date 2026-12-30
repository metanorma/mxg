# frozen_string_literal: true

require_relative "../source_processor"

module NextGraph
  module Plugins
    class Glossarist < Plugin
      module Model
        # Source-text preprocessing for the model front end.
        #
        # One instance is kept per source parse (stored in the context's
        # plugin state by the family's preprocess_source), so the directive
        # processor's state — registered datasets, rendered concepts,
        # heading depth, existing bibliography anchors — spans the document
        # and its includes.
        class Source
          def initialize(document)
            @document = document
          end

          def process(text)
            processor.process(text)
          end

          private

          def processor
            @processor ||= SourceProcessor.new(@document)
          end
        end
      end
    end
  end
end
