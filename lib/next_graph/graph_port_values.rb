# frozen_string_literal: true

module NextGraph
  # The port → model bindings of a running process (or output): the resolved
  # graph models bound to the method's input ports. A class, not a hash.
  class GraphPortValues
    def initialize(pairs = [])
      @pairs = pairs
    end

    def [](port)
      pair = @pairs.find { |p, _| p == port }
      pair && pair[1]
    end

    def fetch(port)
      value = self[port]
      raise KeyError, "port not bound: #{port.inspect}" if value.nil?

      value
    end

    def key?(port)
      @pairs.any? { |p, _| p == port }
    end

    def each(&block)
      @pairs.each { |p, v| block.call(p, v) }
    end
  end
end
