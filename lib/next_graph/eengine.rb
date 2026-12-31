# frozen_string_literal: true

require "open3"

module NextGraph
  # The eengine binary wrapper: the external EXPRESS comparison engine
  # (`eengine --compare`). `available?` is false when the binary is not on
  # PATH or EENGINE_DISABLED is true, in which case `auto` diffing falls
  # back to the native EXPRESS differ.
  module Eengine
    COMPARING_PATTERN = /Comparing (?:TYPE|ENTITY|FUNCTION|RULE|PROCEDURE)/
    CHANGE_PATTERN = /\b(?:changed|modified|added|removed)\b/

    module_function

    def available?
      return false if ENV["EENGINE_DISABLED"] == "true"

      !binary_path.nil?
    end

    def version
      return nil unless available?

      output, _, status = Open3.capture3(binary_path, "--version")
      status.success? ? output[/Express Engine ([\d.]+)/, 1] : nil
    rescue StandardError
      nil
    end

    # Compare two EXPRESS schemas with eengine.
    #
    # @return [Hash] :success, :xml_path, :has_changes, :output
    def compare(trial_schema, reference_schema, mode: "resource",
                trial_stepmod: nil, reference_stepmod: nil, out_dir: nil)
      raise GraphExecutionError, unavailable_message unless available?

      output, error, status = Open3.capture3(
        *compare_command(trial_schema, reference_schema, mode: mode,
                         trial_stepmod: trial_stepmod,
                         reference_stepmod: reference_stepmod,
                         out_dir: out_dir),
      )
      unless status.success?
        message = error.to_s.strip
        message = "unknown eengine error" if message.empty?
        raise GraphExecutionError, "eengine comparison failed: #{message}"
      end

      parse_output(output)
    end

    def binary_path
      ENV["PATH"].to_s.split(File::PATH_SEPARATOR).each do |dir|
        plain = File.join(dir, "eengine")
        return plain if executable?(plain)

        Dir.glob(File.join(dir, "eengine-*")).sort.each do |path|
          return path if executable?(path)
        end
      end
      nil
    end

    def compare_command(trial_schema, reference_schema, mode:,
                        trial_stepmod: nil, reference_stepmod: nil,
                        out_dir: nil)
      command = [
        binary_path,
        "--compare",
        "-trial_schema", trial_schema,
        "-trial_stepmod", trial_stepmod || ".",
        "-reference_schema", reference_schema,
        "-reference_stepmod", reference_stepmod || ".",
        "-mode", mode,
        "--xml-output",
      ]
      command += ["-out-dir", out_dir] if out_dir
      command
    end

    def parse_output(output)
      xml_path = output[/Writing "(.+\.xml)"/, 1]
      xml_path = File.expand_path(xml_path) if xml_path
      {
        success: true,
        xml_path: xml_path,
        has_changes: detect_changes(output),
        output: output,
      }
    end

    def detect_changes(output)
      output.match?(COMPARING_PATTERN) || output.match?(CHANGE_PATTERN)
    end

    def unavailable_message
      "eengine not found in PATH. Install eengine:\n" \
        "  macOS: https://github.com/expresslang/homebrew-eengine\n" \
        "  Linux: https://github.com/expresslang/eengine-releases"
    end

    def executable?(path)
      File.file?(path) && File.executable?(path)
    end
  end
end
