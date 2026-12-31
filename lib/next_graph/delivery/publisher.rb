# frozen_string_literal: true

require "fileutils"
require "open3"
require "pathname"
require "time"

module NextGraph
  module Delivery
    # Publish a merged SRL _site/ to the wg12-ci repository checkout: a
    # matching branch (created as an orphan when absent) is checked out,
    # the working contents replaced by the merged site, and the result
    # committed and pushed. The merged site's build-info.json is retained
    # for the post-receive hook.
    #
    # Guard rails: a main/master branch is refused (the published site is
    # never main), staging is by explicit path (never a stage-all), and
    # the commit carries the site's own authorship (no fabricated identity).
    class Publisher
      PROTECTED_BRANCHES = %w[main master].freeze

      Result = Struct.new(:branch, :commit, :changed, :pushed, keyword_init: true)

      def initialize(site_dir:, ci_repo:, branch:, source_repo: "wg12-step",
                     source_commit: nil)
        @site_dir = Pathname.new(File.expand_path(site_dir.to_s))
        @ci_repo = Pathname.new(File.expand_path(ci_repo.to_s))
        @branch = branch.to_s
        @source_repo = source_repo
        @source_commit = source_commit
      end

      def publish
        validate!
        prepare_branch
        replace_working_tree
        copied = copy_site
        warn_missing_build_info
        staged = stage_explicit(copied)
        return Result.new(branch: @branch, commit: current_head,
                          changed: false, pushed: false) if staged.empty?

        commit(staged)
        push
        Result.new(branch: @branch, commit: current_head, changed: true,
                   pushed: true)
      end

      private

      def validate!
        raise Error, "merged site dir not found: #{@site_dir}" unless @site_dir.directory?
        unless (@ci_repo / ".git").exist?
          raise Error, "wg12-ci checkout not found at #{@ci_repo} (missing .git)"
        end
        if @branch.empty?
          raise Error, "publish requires a branch name"
        end
        if PROTECTED_BRANCHES.include?(@branch)
          raise Error, "refusing to publish to protected branch #{@branch.inspect}"
        end
      end

      # Check out the matching branch (existing, or an orphan when absent).
      def prepare_branch
        git("fetch", "origin", allow_failure: true)
        if remote_branch_exists?
          run_git("checkout", @branch) ||
            git("checkout", "-b", @branch, "origin/#{@branch}")
          git("pull", "origin", @branch, allow_failure: true)
        else
          git("checkout", "--orphan", @branch)
          git("rm", "-rf", "--cached", ".", allow_failure: true)
        end
      end

      def remote_branch_exists?
        _out, _err, status = git_result(
          "ls-remote", "--exit-code", "--heads", "origin", @branch
        )
        status.success?
      end

      # Replace the checkout's working contents (preserve .git/).
      def replace_working_tree
        @ci_repo.children.each do |child|
          next if child.basename.to_s == ".git"

          FileUtils.rm_rf(child)
        end
      end

      def copy_site
        copied = []
        @site_dir.children.each do |child|
          target = @ci_repo / child.basename
          if child.directory?
            FileUtils.cp_r(child, target)
            copied.concat(relative_files_under(target))
          else
            FileUtils.cp(child, target)
            copied << child.basename.to_s
          end
        end
        copied
      end

      def relative_files_under(dir)
        Dir.glob("#{dir}/**/*").select { |path| File.file?(path) }
           .map { |path| Pathname.new(path).relative_path_from(@ci_repo).to_s }
      end

      def warn_missing_build_info
        return if (@ci_repo / "build-info.json").exist?

        warn "[mxg] WARN: build-info.json missing from merged site; " \
             "downstream hook may not report status"
      end

      # Stage the copied files by explicit path; returns the staged list.
      def stage_explicit(paths)
        paths = paths.uniq.sort
        return [] if paths.empty?

        git("add", "--", *paths)
        out, _err, _status = git_result("diff", "--cached", "--name-only")
        out.split("\n").reject(&:empty?).sort
      end

      def commit(paths)
        timestamp = Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
        message = <<~MESSAGE.chomp
          Publish SRL site from #{@branch}

          Source: #{@source_repo} branch #{@branch} @ #{@source_commit}
          Generated: #{timestamp}
          Pipeline: mxg delivery publish
        MESSAGE
        git("commit", "-m", message)
      end

      def push
        git("push", "-u", "origin", @branch)
      end

      def current_head
        git("rev-parse", "HEAD").strip
      end

      def git(*args, allow_failure: false)
        out, err, status = git_result(*args)
        unless status.success? || allow_failure
          raise Error, "git #{args.join(' ')} failed: #{err.strip}"
        end

        out
      end

      def run_git(*args)
        _out, _err, status = git_result(*args)
        status.success?
      end

      def git_result(*args)
        Open3.capture3("git", "-C", @ci_repo.to_s, *args)
      end
    end
  end
end
