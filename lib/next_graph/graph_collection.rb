# frozen_string_literal: true

module NextGraph
  # A graph collection — an ordered collection of graph objects keyed by one
  # of their attributes (the default: `id`; a processor collection is keyed
  # by `name`). A class, not a hash.
  class GraphCollection
    include Enumerable

    def initialize(key: :id)
      @key = key
      @items = []
    end

    def <<(item)
      @items << item
      self
    end

    def [](id)
      @items.find { |item| item.public_send(@key) == id }
    end

    def key?(id)
      !self[id].nil?
    end

    def keys
      @items.map { |item| item.public_send(@key) }
    end

    def values
      @items
    end

    def each(&block)
      @items.each(&block)
    end
    alias each_value each

    def size
      @items.size
    end

    def empty?
      @items.empty?
    end

    def map(&block)
      @items.map(&block)
    end
  end
end
