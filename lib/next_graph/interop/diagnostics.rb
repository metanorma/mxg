# frozen_string_literal: true

module NextGraph
  module Interop
    # The diagnostic factory for interop evaluations: every finding is a
    # typed GraphDiagnostic on the "interop" channel with an mxg:interop/*
    # code, the offending values in params and optional remediation.
    module Diagnostics
      CHANNEL = "interop"

      module_function

      def error(message, code:, params: nil, remediation: nil)
        GraphDiagnostic.error(
          message, code: code, params: params, remediation: remediation,
          channel: CHANNEL,
        )
      end

      def warning(message, code:, params: nil, remediation: nil)
        GraphDiagnostic.warning(
          message, code: code, params: params, remediation: remediation,
          channel: CHANNEL,
        )
      end

      def info(message, code:, params: nil, remediation: nil)
        GraphDiagnostic.info(
          message, code: code, params: params, remediation: remediation,
          channel: CHANNEL,
        )
      end
    end
  end
end
