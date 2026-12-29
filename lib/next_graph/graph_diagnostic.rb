# frozen_string_literal: true

module NextGraph
  # A diagnostic — one validation or config diagnostic: its severity
  # (error/warning), the message and the GraphOrigin (position) when known.
  class GraphDiagnostic
    ERROR = "error"
    WARNING = "warning"

    attr_reader :severity, :message, :origin

    def initialize(severity:, message:, origin: nil)
      @severity = severity.to_s
      @message = message
      @origin = origin
    end

    def self.error(message, origin: nil)
      new(severity: ERROR, message: message, origin: origin)
    end

    def self.warning(message, origin: nil)
      new(severity: WARNING, message: message, origin: origin)
    end

    # a config/resolution error as a positioned diagnostic
    def self.from_error(error)
      new(severity: ERROR, message: error.detail || error.message,
          origin: error.origin)
    end

    def error?
      @severity == ERROR
    end

    def warning?
      @severity == WARNING
    end

    def position
      @origin&.position
    end

    def to_s
      where = position ? "#{position}: " : ""
      "#{@severity}: #{where}#{@message}"
    end
  end
end
