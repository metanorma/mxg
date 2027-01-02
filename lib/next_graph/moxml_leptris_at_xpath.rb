# frozen_string_literal: true

# Moxml's Leptris adapter answers an empty `at`/`at_xpath` by re-running
# the expression on the Ruby XPath engine (moxml 0.6.89): its native
# first-only face returns nil for "no match", the same answer as "the
# native engine cannot run this expression", so `at_xpath` treats a miss
# as a gate rejection and falls back to the Ruby engine. isodoc guards
# with `x.at(ns("//...")) or next` throughout the presentation stage
# (document type/language init, per-section asset lookups), and on a
# large document every miss walks the context in Ruby: measured on the
# 14.8MB PDF Reference semantic XML, an empty `at` cost 1.0s on a
# chapter and 2.5s on the document.
#
# Evaluate the node-set form instead: an empty node-set is a native
# answer. Only a nil from the gate evaluation (an expression the native
# engine cannot run) falls back to the stock lane, so the result is
# unchanged — the first node of the set, or the scalar.
module NextGraph
  module MoxmlLeptrisAtXPathEmpty
    def at_xpath(node, expression, namespaces = {}, context: nil)
      namespaces = normalize_xpath_namespaces(namespaces)
      result = native_xpath(node, expression, namespaces, context: context)
      return super(node, expression, namespaces, context: context) if result.nil?

      case result
      when ::Leptris::XML::NodeSet, Moxml::NodeSet, Moxml::LazyBulkRows, Array
        result.empty? ? nil : result[0]
      else
        result
      end
    end
  end
end

begin
  require "moxml"
  Moxml.new(:leptris) # the adapter is autoloaded; load it before patching
  adapter = Moxml::Adapter::Leptris
  unless adapter.singleton_class.include?(NextGraph::MoxmlLeptrisAtXPathEmpty)
    adapter.singleton_class.prepend(NextGraph::MoxmlLeptrisAtXPathEmpty)
  end
rescue LoadError, NameError
  # a build without the leptris adapter keeps the stock moxml lane
end
