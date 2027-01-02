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
      @index = nil
    end

    def <<(item)
      @items << item
      if @index
        value = item.public_send(@key)
        @index[value] = item unless @index.key?(value)
      end
      self
    end

    def [](id)
      index[id]
    end

    def key?(id)
      index.key?(id)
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

    private

    # O(1) lookup by the collection's key, built on first lookup and kept
    # current on append: validation, DAG construction, key derivation and
    # model graph building look items up per node, so a linear scan made
    # them quadratic in the number of targets.
    def index
      @index ||= @items.each_with_object({}) do |item, map|
        value = item.public_send(@key)
        map[value] = item unless map.key?(value)
      end
    end
  end
end
