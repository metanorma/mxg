# frozen_string_literal: true

module NextGraph
  module Plugins
    class Lutaml < Plugin
      # Error/warning sink for the pure mxg LutaML code: Metanorma's logger
      # when the host loaded it, Kernel.warn otherwise.
      module Logging
        private

        def log_message(message, severity = :error)
          if defined?(::Metanorma::Util) &&
              ::Metanorma::Util.respond_to?(:log)
            ::Metanorma::Util.log(message, severity)
          else
            Kernel.warn(message)
          end
        end
      end
    end
  end
end
