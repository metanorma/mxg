# frozen_string_literal: true

require "fileutils"

module NextGraph
  # The `mxg init` scaffold — writes a minimal valid configuration
  # (input.yml, processes.yml, output.yml and a starter document source)
  # into a directory. Never overwrites an existing file unless force:.
  class ConfigScaffold
    FILES = %w[input.yml processes.yml output.yml document.adoc].freeze

    attr_reader :dir, :id

    def initialize(dir: ".", id: nil)
      @dir = File.expand_path(dir)
      @id = id || default_id
    end

    # write the scaffold files; returns the written paths
    def write(force: false)
      existing = FILES.map { |name| File.join(@dir, name) }.select { |path| File.exist?(path) }
      if !existing.empty? && !force
        raise GraphConfigError,
              "init: refusing to overwrite existing file(s): #{existing.join(', ')} (use --force)"
      end

      FileUtils.mkdir_p(@dir)
      FILES.map do |name|
        path = File.join(@dir, name)
        File.write(path, content(name))
        path
      end
    end

    def content(name)
      case name
      when "input.yml" then input_yaml
      when "processes.yml" then processes_yaml
      when "output.yml" then output_yaml
      when "document.adoc" then document_adoc
      else raise GraphConfigError, "init: unknown scaffold file #{name.inspect}"
      end
    end

    private

    def default_id
      base = File.basename(@dir).downcase.gsub(/[^a-z0-9._-]+/, "-").gsub(/\A[^a-z0-9]+/, "")
      base.empty? ? "sample" : base
    end

    def input_yaml
      <<~YAML
        # mxg configuration — the data sources.
        schema_version: "1"
        id: #{@id}

        data_sources:
          - {id: document, file: document.adoc, kind: file:metanorma+adoc}
      YAML
    end

    def processes_yaml
      <<~YAML
        # mxg configuration — the workflow: models and processes.
        schema_version: "1"
        id: #{@id}-processes

        models:
          - {id: document-parsed, kind: ceradoc:document@1}
          - {id: document-html, kind: file:metanorma+html}

        processes:
          - id: parse-document
            processor: ceradoc
            method: parse
            input:
              source: document
            output: document-parsed

          - id: compile-document
            processor: metanorma
            method: html
            input:
              document: document-parsed
            output: document-html
      YAML
    end

    def output_yaml
      <<~YAML
        # mxg configuration — the artifacts.
        schema_version: "1"
        id: #{@id}-output

        outputs:
          - id: document-html
            processor: files
            method: write
            input:
              model: document-html
            args:
              destination: build
      YAML
    end

    def document_adoc
      <<~ADOC
        = Document

        A minimal document scaffolded by mxg init.
      ADOC
    end
  end
end
