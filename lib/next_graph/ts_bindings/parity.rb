# frozen_string_literal: true

require "json"
require "open3"

module NextGraph
  module TsBindings
    # The cross-runtime parity harness (#48): evaluates the same projection
    # contract bundle with the Ruby reference (ProjectionContract →
    # Projection::Evaluator) and with the generated TypeScript runtime under
    # node, comparing the canonical JSON of the two contract results.
    class Parity
      class Error < GraphError
        DEFAULT_CODE = "mxg:parity/runtime-mismatch"
      end

      attr_reader :bundle_path, :bindings_dir, :node

      def initialize(bundle_path:, bindings_dir: TsBindings::DEFAULT_OUT_DIR,
                     node: "node")
        @bundle_path = File.expand_path(bundle_path)
        @bindings_dir = File.expand_path(bindings_dir)
        @node = node
      end

      def self.available?
        _out, _err, status = Open3.capture3("node", "--version")
        status.success?
      rescue StandardError
        false
      end

      def ruby_result
        @ruby_result ||= ProjectionContract.load(bundle_path).evaluate
      end

      def typescript_result
        @typescript_result ||= JSON.parse(run_typescript)
      rescue JSON::ParserError => e
        raise Error.new("typescript contract output is not JSON: #{e.message}")
      end

      def run_typescript
        cli = File.join(@bindings_dir, "contract_cli.ts")
        unless File.file?(cli)
          raise Error.new("typescript contract runner not found: #{cli}")
        end

        stdout, stderr, status = Open3.capture3(@node, cli, @bundle_path)
        unless status.success?
          raise Error.new("typescript contract runner failed: #{stderr.to_s.strip}")
        end
        stdout
      end

      def result
        ParityResult.new(ruby_result: ruby_result,
                         typescript_result: typescript_result)
      end

      def verify!
        outcome = result
        raise Error.new(outcome.mismatch_message) unless outcome.match?

        outcome
      end
    end
  end
end
