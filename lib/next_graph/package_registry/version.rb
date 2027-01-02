# frozen_string_literal: true

module NextGraph
  class PackageRegistry
    # Semantic-version parsing, comparison and constraint matching for
    # registry resolution: exact versions, `latest`/`*`, caret (`^`), tilde
    # (`~`) and comparison operators (`>=`, `<=`, `>`, `<`, `=`).
    module Version
      Parsed = Struct.new(:major, :minor, :patch, :prerelease, :build,
                          keyword_init: true)

      PATTERN = /\A(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:-([0-9A-Za-z.-]+))?(?:\+([0-9A-Za-z.-]+))?\z/.freeze

      module_function

      def parse(version)
        match = PATTERN.match(version.to_s.strip)
        return nil unless match

        Parsed.new(
          major: match[1].to_i,
          minor: match[2].to_i,
          patch: match[3].to_i,
          prerelease: match[4],
          build: match[5],
        )
      end

      def prerelease?(version)
        parsed = parse(version)
        !parsed.nil? && !parsed.prerelease.to_s.empty?
      end

      # semantic-version precedence; unparseable versions fall back to string
      # comparison so the ordering stays total and deterministic
      def compare(left, right)
        a = parse(left)
        b = parse(right)
        return left.to_s <=> right.to_s if a.nil? || b.nil?

        core = [a.major, a.minor, a.patch] <=> [b.major, b.minor, b.patch]
        return core unless core.zero?

        compare_prerelease(a.prerelease, b.prerelease)
      end

      def compare_prerelease(left, right)
        left_text = left.to_s
        right_text = right.to_s
        return 0 if left_text == right_text
        return 1 if left_text.empty?
        return -1 if right_text.empty?

        left_parts = left_text.split(".")
        right_parts = right_text.split(".")
        [left_parts.size, right_parts.size].min.times do |index|
          result = compare_identifier(left_parts[index], right_parts[index])
          return result unless result.zero?
        end
        left_parts.size <=> right_parts.size
      end

      def compare_identifier(left, right)
        left_numeric = left.match?(/\A\d+\z/)
        right_numeric = right.match?(/\A\d+\z/)
        return left.to_i <=> right.to_i if left_numeric && right_numeric
        return -1 if left_numeric
        return 1 if right_numeric

        left <=> right
      end

      def satisfies?(version, constraint)
        text = constraint.to_s.strip
        return true if text.empty? || text == "*" || text == "latest"

        candidate = parse(version)
        return version.to_s == text if candidate.nil?

        operator, operand = split_operator(text)
        return version.to_s == text if operator.nil?

        base = parse(operand)
        return version.to_s == text if base.nil? && operator == "="
        return false if base.nil?

        case operator
        when "=" then compare(version, operand).zero?
        when ">=" then compare(version, operand) >= 0
        when "<=" then compare(version, operand) <= 0
        when ">" then compare(version, operand) > 0
        when "<" then compare(version, operand) < 0
        when "^" then caret_match?(candidate, base)
        when "~" then tilde_match?(candidate, base)
        else false
        end
      end

      def caret_match?(candidate, base)
        return false if compare_parsed(candidate, base) < 0

        upper = if base.major > 0
                  Parsed.new(major: base.major + 1, minor: 0, patch: 0)
                elsif base.minor > 0
                  Parsed.new(major: 0, minor: base.minor + 1, patch: 0)
                else
                  Parsed.new(major: 0, minor: 0, patch: base.patch + 1)
                end
        compare_parsed(candidate, upper) < 0
      end

      def tilde_match?(candidate, base)
        return false if compare_parsed(candidate, base) < 0

        upper = Parsed.new(major: base.major, minor: base.minor + 1, patch: 0)
        compare_parsed(candidate, upper) < 0
      end

      def compare_parsed(left, right)
        core = [left.major, left.minor, left.patch] <=> [right.major, right.minor, right.patch]
        return core unless core.zero?

        compare_prerelease(left.prerelease, right.prerelease)
      end

      def split_operator(text)
        match = text.match(/\A(\^|~|>=|<=|>|<|=)\s*(.+)\z/)
        return [nil, text] unless match

        [match[1], match[2].strip]
      end
    end
  end
end
