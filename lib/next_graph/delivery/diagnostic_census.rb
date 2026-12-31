# frozen_string_literal: true

require "leptris"

module NextGraph
  module Delivery
    # Diagnostic-row census over metanorma .err.html error reports: rows
    # grouped by CATEGORY and RULE.
    #
    # A gate keyed on a literal code string breaks when the codes migrate;
    # the stable identity of a diagnostic row is category + rule, so the
    # census keys on both. The err.html writer emits one
    # `<h2 id="...">Category</h2>` per category, each followed by a table
    # whose data rows are six cells - Line, ID, Error (the rule code),
    # Message, Context, Severity.
    class DiagnosticCensus
      # The Error cell's position within a data row.
      RULE_CELL_INDEX = 2

      # The categories of one census: category => (rule => row count).
      attr_reader :categories

      class << self
        # Parse one err.html given as a file path or an HTML string.
        def count(path_or_html)
          html = File.file?(path_or_html) ? File.read(path_or_html) : path_or_html
          new(RowTally.new(html).tally)
        end

        # The census of every err.html under a rendered site, summed: the
        # site-level figure an expectations gate asserts against.
        def count_site(site_dir)
          Dir.glob(File.join(site_dir, "**", "*.err.html")).sort
             .reduce(new) { |sum, path| sum.merge(count(path)) }
        end
      end

      def initialize(categories = {})
        @categories = categories
          .transform_values { |rules| rules.transform_values(&:to_i).freeze }
          .freeze
      end

      # the census as the nested mapping the report publishes
      def census
        @categories
      end

      # Rows counted for one rule; an unreported rule counts zero.
      def rule_count(category, rule)
        @categories.dig(category, rule) || 0
      end

      # Every row counted for one category.
      def total(category)
        @categories.fetch(category, {}).values.sum
      end

      # Rows counted overall.
      def rows
        @categories.values.sum { |rules| rules.values.sum }
      end

      # The union census: counts of both sides summed.
      def merge(other)
        merged = other.categories.merge(@categories) do |_category, theirs, ours|
          theirs.merge(ours) { |_rule, a, b| a + b }
        end
        self.class.new(merged)
      end

      # One err.html document's category/rule row tally, read through the
      # HTML parser (Leptris; no Nokogiri).
      class RowTally
        def initialize(html)
          @doc = Leptris::XML.parse_html(html)
        end

        def tally
          rows = Hash.new { |hash, category| hash[category] = Hash.new(0) }
          @doc.css("h2").each do |heading|
            rules_of(heading).each do |rule|
              rows[heading.text.to_s.strip][rule] += 1
            end
          end
          rows
        end

        private

        # The rule code of every data row in the heading's table.
        def rules_of(heading)
          table = heading.xpath("following-sibling::table[1]").first
          return [] unless table

          table.css("tr").filter_map { |row| rule_of(row) }
        end

        # The Error cell of a row: the third of Line/ID/Error/Message/
        # Context/Severity (the ID cell renders as a `th`).
        def rule_of(row)
          rule = row.xpath("td|th")[RULE_CELL_INDEX]&.text&.strip
          rule.nil? || rule.empty? ? nil : rule
        end
      end
    end
  end
end
