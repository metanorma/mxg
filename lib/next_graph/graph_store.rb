# frozen_string_literal: true

module NextGraph
  # The target store — the models built in a run, keyed by target name:
  # after a target is built (by its processor action, or read from its data
  # source) its GraphModel is kept here, and the actions downstream bind
  # their input ports out of it. A target is built once and stored once.
  class GraphStore
    include Enumerable

    def initialize
      @models = GraphCollection.new
    end

    def <<(model)
      @models << model
      self
    end

    def [](id)
      @models[id]
    end

    def key?(id)
      @models.key?(id)
    end

    def fetch(id)
      self[id] or raise KeyError, "target not built: #{id.inspect}"
    end

    # remove one target model from the store (last-consumer eviction);
    # returns the removed model or nil when the target is not stored
    def delete(id)
      model = self[id]
      return nil if model.nil?

      kept = []
      @models.each { |item| kept << item unless item.equal?(model) }
      @models = GraphCollection.new
      kept.each { |item| @models << item }
      model
    end
    alias remove delete

    def each(&block)
      @models.each(&block)
    end

    def ids
      @models.keys
    end

    def size
      @models.size
    end

    def empty?
      @models.empty?
    end
  end
end
