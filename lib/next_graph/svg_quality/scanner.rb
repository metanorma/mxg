# frozen_string_literal: true

module NextGraph
  module SvgQuality
    # Deep module behind the SVG-quality seam: takes paths in, returns
    # Report / BatchReport out. Owns validator construction and per-file
    # result capture; file discovery, sorting, filtering and presentation
    # stay in the caller.
    #
    # The progress adapter is injected: any object responding to
    # #call(index, total, report); NullProgress is the default no-op.
    class Scanner
      # metanorma-standoc ships the operative metanorma profile by path;
      # when that gem is not in the bundle, eikogram-svg's bundled
      # metanorma-sample profile is the fallback (never its bare engine
      # name).
      STANDOC_PROFILE_PATH =
        "lib/metanorma/standoc/svg_conform_profile/metanorma.yml".freeze
      SAMPLE_PROFILE_NAME = "metanorma-sample".freeze

      def self.default_profile
        standoc = standoc_profile
        return standoc if standoc

        require "eikogram/svg/conform"
        File.join(Eikogram::Svg::Conform::Profile::PROFILES_DIR,
                  "#{SAMPLE_PROFILE_NAME}.yml")
      end

      def self.standoc_profile
        spec = Gem::Specification.find_by_name("metanorma-standoc")
        path = File.join(spec.gem_dir, STANDOC_PROFILE_PATH)
        File.file?(path) ? path : nil
      rescue Gem::MissingSpecError, LoadError, ArgumentError
        nil
      end

      attr_reader :profile, :progress

      def initialize(profile: nil, progress: NullProgress.new)
        @profile = profile || self.class.default_profile
        @progress = progress
      end

      def scan(paths)
        validator = build_validator
        reports = paths.each_with_index.map do |path, index|
          scan_one(validator, path, index, paths.size)
        end
        BatchReport.new(reports)
      end

      def scan_file(path)
        result = build_validator.validate_file(path.to_s, profile: profile)
        Report.from_result(path.to_s, result)
      end

      # Default no-op progress adapter.
      class NullProgress
        def call(_index, _total, _report); end
      end

      private

      def build_validator
        require "eikogram/svg/conform"

        Eikogram::Svg::Conform::Validator.new
      end

      def scan_one(validator, path, index, total)
        result = validator.validate_file(path.to_s, profile: profile)
        report = Report.from_result(path.to_s, result)
        progress.call(index, total, report)
        report
      end
    end
  end
end
