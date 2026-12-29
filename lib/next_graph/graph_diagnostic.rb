# frozen_string_literal: true

module NextGraph
  # A diagnostic — one validation, configuration, linking or parity finding:
  # its namespaced code, severity (error / warning / info), message, the
  # GraphOrigin (position) when known, an optional remediation and the
  # origin channel it belongs to (mxg for the runner's own diagnostics).
  #
  # Every report path (validate / plan / build / parity) produces these
  # instances; GraphDiagnosticReport serializes them as text, JSON, SARIF or
  # HTML. Errors fail the build; warnings report unless the strict policy is
  # on.
  class GraphDiagnostic
    ERROR = "error"
    WARNING = "warning"
    INFO = "info"
    SEVERITIES = [ERROR, WARNING, INFO].freeze

    DEFAULT_CHANNEL = "mxg"
    ERROR_CODE = "mxg:diagnostic/error"
    WARNING_CODE = "mxg:diagnostic/warning"
    INFO_CODE = "mxg:diagnostic/info"

    attr_reader :code, :severity, :message, :origin, :remediation, :channel,
                :message_ref, :params

    def initialize(severity:, message:, code: nil, origin: nil,
                   remediation: nil, channel: nil, message_ref: nil, params: nil)
      @severity = severity.to_s
      @message = message
      @code = code.to_s.empty? ? self.class.default_code(@severity) : code.to_s
      @origin = origin
      @remediation = remediation
      @channel = channel.to_s.empty? ? DEFAULT_CHANNEL : channel.to_s
      @message_ref = message_ref
      @params = params.nil? ? nil : GraphRecord.from(params)
    end

    def self.default_code(severity)
      case severity.to_s
      when ERROR then ERROR_CODE
      when WARNING then WARNING_CODE
      when INFO then INFO_CODE
      else ERROR_CODE
      end
    end

    def self.error(message, origin: nil, code: nil, remediation: nil,
                   channel: nil, message_ref: nil, params: nil)
      new(severity: ERROR, message: message, origin: origin, code: code,
          remediation: remediation, channel: channel, message_ref: message_ref,
          params: params)
    end

    def self.warning(message, origin: nil, code: nil, remediation: nil,
                     channel: nil, message_ref: nil, params: nil)
      new(severity: WARNING, message: message, origin: origin, code: code,
          remediation: remediation, channel: channel, message_ref: message_ref,
          params: params)
    end

    def self.info(message, origin: nil, code: nil, remediation: nil,
                  channel: nil, message_ref: nil, params: nil)
      new(severity: INFO, message: message, origin: origin, code: code,
          remediation: remediation, channel: channel, message_ref: message_ref,
          params: params)
    end

    # a config/resolution error as a positioned diagnostic
    def self.from_error(error)
      new(severity: ERROR, code: error.code, message: error.detail || error.message,
          origin: error.origin)
    end

    def error?
      @severity == ERROR
    end

    def warning?
      @severity == WARNING
    end

    def info?
      @severity == INFO
    end

    def position
      @origin&.position
    end

    def path
      @origin&.path
    end

    def line
      @origin&.line
    end

    def to_s
      where = position ? "#{position}: " : ""
      "#{@severity}: #{where}#{@message}"
    end
  end
end
