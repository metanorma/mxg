# frozen_string_literal: true

require "open3"
require "pathname"

module NextGraph
  module Terminology
    # The dataset-never-committed gate: the ISO 10303-2 concept dataset is
    # derived data, generated in-pipeline from the EXPRESS schemas and never
    # committed. The gate fails when any path under the given dataset
    # locations is tracked by git (staged or committed); untracked and
    # gitignored files pass.
    class DatasetGate
      GATE_NAME = "dataset"

      attr_reader :paths, :repo_root

      def initialize(paths:, repo_root: Dir.pwd)
        @paths = Array(paths).map(&:to_s)
        @repo_root = File.expand_path(repo_root)
      end

      # @return [GateReport]
      def check
        raise Error, "dataset-gate: no dataset path given" if paths.empty?

        root = Pathname.new(repo_root)
        inside = []
        outside = []
        paths.each do |path|
          absolute = Pathname.new(File.expand_path(path, repo_root))
          relative = relative_to(absolute, root)
          relative ? inside << relative : outside << path
        end

        tracked = inside.flat_map { |relative| tracked_files(relative) }.uniq.sort
        violations = []
        unless outside.empty?
          violations << "dataset path outside the repository: #{outside.join(', ')}"
        end
        unless tracked.empty?
          violations << "derived dataset files are committed: #{tracked.join(', ')}"
        end

        GateReport.new(
          gate: GATE_NAME,
          passed: violations.empty?,
          tracked: tracked,
          violations: violations,
        )
      end

      private

      def relative_to(absolute, root)
        return nil unless absolute.to_s.start_with?("#{root}/")

        absolute.relative_path_from(root).to_s
      end

      def tracked_files(relative)
        stdout, stderr, status = Open3.capture3(
          "git", "-C", repo_root, "ls-files", "--", relative,
        )
        unless status.success?
          raise Error, "dataset-gate: git ls-files failed: #{stderr.strip}"
        end

        stdout.split("\n").map(&:strip).reject(&:empty?)
      end
    end
  end
end
