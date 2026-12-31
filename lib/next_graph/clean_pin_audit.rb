# frozen_string_literal: true

require "json"
require "open3"

module NextGraph
  # Clean-pin audit for release-gate builds (#92): gate corpora must build
  # from the committed Gemfile/Gemfile.lock pins alone, with no local
  # bundle overrides (BUNDLE_LOCAL__* environment variables or an active
  # .bundle/config path override) and no uncommitted lock bumps. Returns a
  # report with the stack git pins and typed violations; a clean audit is
  # the precondition for recording gate evidence.
  class CleanPinAudit
    Result = Struct.new(:root, :violations, :pins, :warnings,
                        keyword_init: true) do
      def ok?
        violations.empty?
      end

      def report
        {
          "ok" => ok?,
          "root" => root,
          "pins" => pins,
          "violations" => violations,
          "warnings" => warnings,
        }
      end
    end

    LOCAL_ENV_PREFIX = "BUNDLE_LOCAL__"
    LOCAL_CONFIG_KEY = /\A\s*(BUNDLE_LOCAL__\w+|BUNDLE_PATH)\s*[:=]\s*(.+)\z/

    def initialize(root: Dir.pwd, env: ENV.to_h)
      @root = File.expand_path(root.to_s)
      @env = env
    end

    def run
      violations = []
      warnings = []
      check_environment(violations)
      check_bundle_config(violations, warnings)
      lock_path = File.join(@root, "Gemfile.lock")
      lock_text = lock_file_text(lock_path, violations)
      pins = parse_git_pins(lock_text.to_s)
      check_git_state(lock_path, violations)
      Result.new(root: @root, violations: violations, pins: pins,
                 warnings: warnings)
    end

    private

    def check_environment(violations)
      @env.keys.sort.each do |key|
        next unless key.to_s.start_with?(LOCAL_ENV_PREFIX)

        violations << {
          "code" => "local_bundle_env",
          "key" => key.to_s,
          "value" => @env[key].to_s,
          "message" => "local bundle override #{key} is active; " \
                       "run the gate from a clean shell",
        }
      end
    end

    def check_bundle_config(violations, warnings)
      path = File.join(@root, ".bundle", "config")
      return unless File.file?(path)

      File.readlines(path, chomp: true).each do |line|
        match = line.match(LOCAL_CONFIG_KEY) or next
        key = match[1]
        value = match[2].to_s.strip
        next if key == "BUNDLE_PATH" && value.empty?

        violations << {
          "code" => "local_bundle_override",
          "path" => path,
          "key" => key,
          "value" => value,
          "message" => "active .bundle/config carries local override #{key}",
        }
      end
      warnings << {
        "code" => "bundle_config_present",
        "path" => path,
        "message" => ".bundle/config is present; remove local settings for a clean pin build",
      } unless violations.any? { |item| item["path"] == path }
    end

    def lock_file_text(path, violations)
      unless File.file?(path)
        violations << {
          "code" => "missing_lockfile",
          "path" => path,
          "message" => "Gemfile.lock is missing; gate builds require committed pins",
        }
        return nil
      end
      File.read(path)
    end

    def parse_git_pins(text)
      pins = []
      current = nil
      text.each_line do |line|
        if line.start_with?("GIT")
          pins << current if current && current["remote"]
          current = {}
        elsif current
          if (match = line.match(/\A\s+remote:\s+(\S+)/))
            current["remote"] = match[1]
          elsif (match = line.match(/\A\s+revision:\s+(\S+)/))
            current["revision"] = match[1]
          elsif (match = line.match(/\A\s+branch:\s+(\S+)/))
            current["branch"] = match[1]
          elsif line.start_with?("PATH", "GEM", "PLATFORMS", "DEPENDENCIES",
                                 "CHECKSUMS", "BUNDLED")
            pins << current if current["remote"]
            current = nil
          end
        end
      end
      pins << current if current && current["remote"]
      pins.map do |pin|
        pin.merge(
          "repository" => pin["remote"].to_s.sub(%r{\Ahttps?://github\.com/}, "")
            .sub(/\.git\z/, ""),
        )
      end
    rescue StandardError
      []
    end

    def check_git_state(lock_path, violations)
      return unless File.directory?(File.join(@root, ".git"))

      tracked = git("ls-files", "--error-unmatch", "Gemfile.lock")
      unless tracked[:ok]
        violations << {
          "code" => "untracked_lockfile",
          "path" => lock_path,
          "message" => "Gemfile.lock is not tracked in git",
        }
      end
      status = git("status", "--porcelain", "--", "Gemfile", "Gemfile.lock")
      dirty = status[:out].lines.map(&:strip).reject(&:empty?)
      return if dirty.empty?

      violations << {
        "code" => "uncommitted_lock",
        "paths" => dirty.map { |line| line.sub(/\A..\s+/, "") },
        "message" => "Gemfile/Gemfile.lock have uncommitted changes; gate builds " \
                     "require committed pins",
      }
    end

    def git(*args)
      out, err, status = Open3.capture3("git", "-C", @root, *args)
      { ok: status.success?, out: out, err: err }
    rescue StandardError => e
      { ok: false, out: "", err: e.message }
    end
  end
end
