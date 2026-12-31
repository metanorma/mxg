# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "tmpdir"

# The config/resolver memo (#36): Build reuses the parsed config and the
# resolved graph while every config file (roots, includes, nested
# descriptors, catalogue/kinds and sibling candidates) is unchanged; any
# size/mtime/content change invalidates the entry.
RSpec.describe "GraphResolver config memo (#36)" do
  before { NextGraph::GraphResolver.clear_memo! }
  after { NextGraph::GraphResolver.clear_memo! }

  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def write_config(dir)
    input = write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: memo
      data_sources:
        - {id: data-a, file: a.yaml, kind: file:yaml}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: memo-processes
      models:
        - {id: out-a, kind: file:metanorma+adoc}
      processes:
        - id: render-a
          processor: datastruct
          method: data2text
          input:
            data: data-a
          output: out-a
    YAML
    write(dir, "output.yml", <<~YAML)
      schema_version: "1"
      id: memo-output
      outputs:
        - id: out-a
          processor: files
          method: write
          input:
            model: out-a
          args:
            destination: out-a
    YAML
    write(dir, "a.yaml", "title: A\nvalue: 1\n")
    input
  end

  it "reuses the parsed config and resolved graph across Builds when unchanged" do
    Dir.mktmpdir("mxg-config-memo") do |dir|
      input = write_config(dir)
      first = NextGraph::Build.new([input], cache: false)
      second = NextGraph::Build.new([input], cache: false)

      expect(second.resolver).to equal(first.resolver)
      expect(second.resolver.targets.keys.sort).to eq(%w[data-a out-a])
      stats = NextGraph::GraphResolver.memo_stats
      expect(stats["hits"]).to be >= 1
      expect(stats["misses"]).to eq(1)
    end
  end

  it "invalidates on a config content change (including same-size edits)" do
    Dir.mktmpdir("mxg-config-memo-change") do |dir|
      input = write_config(dir)
      first = NextGraph::GraphResolver.for([input])
      expect(NextGraph::GraphResolver.for([input])).to equal(first)

      File.write(input, <<~YAML)
        schema_version: "1"
        id: memx
        data_sources:
          - {id: data-a, file: a.yaml, kind: file:yaml}
      YAML
      changed = NextGraph::GraphResolver.for([input])
      expect(changed).not_to equal(first)
      expect(changed.config_document_paths).to include(File.expand_path(input))
      stats = NextGraph::GraphResolver.memo_stats
      expect(stats["hits"]).to be >= 1
      expect(stats["misses"]).to be >= 2
    end
  end

  it "invalidates when an included config file changes" do
    Dir.mktmpdir("mxg-config-memo-include") do |dir|
      base = write(dir, "base.yml", <<~YAML)
        schema_version: "1"
        id: base
        parameters:
          - {name: edition, type: string, default: "1"}
      YAML
      input = write(dir, "build.yml", <<~YAML)
        schema_version: "1"
        id: build
        include:
          - base.yml
        data_sources:
          - {id: data-a, file: a.yaml, kind: file:yaml}
      YAML
      write(dir, "a.yaml", "title: A\n")
      first = NextGraph::GraphResolver.for([input])
      expect(first.parameters.first.default).to eq("1")
      expect(NextGraph::GraphResolver.for([input])).to equal(first)

      File.write(base, <<~YAML)
        schema_version: "1"
        id: base
        parameters:
          - {name: edition, type: string, default: "2"}
      YAML
      changed = NextGraph::GraphResolver.for([input])
      expect(changed).not_to equal(first)
      expect(changed.parameters.first.default).to eq("2")
    end
  end

  it "invalidates when a sibling processes.yml appears" do
    Dir.mktmpdir("mxg-config-memo-sibling") do |dir|
      input = write(dir, "input.yml", <<~YAML)
        schema_version: "1"
        id: memo
        data_sources:
          - {id: data-a, file: a.yaml, kind: file:yaml}
      YAML
      write(dir, "a.yaml", "title: A\n")
      first = NextGraph::GraphResolver.for([input])
      expect(first.processes.size).to eq(0)

      write(dir, "processes.yml", <<~YAML)
        schema_version: "1"
        id: memo-processes
        models:
          - {id: out-a, kind: file:metanorma+adoc}
        processes:
          - id: render-a
            processor: datastruct
            method: data2text
            input:
              data: data-a
            output: out-a
      YAML
      changed = NextGraph::GraphResolver.for([input])
      expect(changed).not_to equal(first)
      expect(changed.processes.keys).to eq(["render-a"])
    end
  end

  it "invalidates when a nested descriptor changes" do
    Dir.mktmpdir("mxg-config-memo-nested") do |dir|
      descriptor = write(dir, "member/input.yml", <<~YAML)
        schema_version: "1"
        id: member
        data_sources:
          - {id: doc, file: doc.yaml, kind: file:yaml}
      YAML
      write(dir, "member/doc.yaml", "title: member\n")
      input = write(dir, "input.yml", <<~YAML)
        schema_version: "1"
        id: memo
        data_sources:
          - {id: member, file: member/input.yml, kind: metanorma:collection@1}
      YAML
      first = NextGraph::GraphResolver.for([input])
      expect(first.inputs.keys).to include("member/doc")
      expect(NextGraph::GraphResolver.for([input])).to equal(first)

      File.write(descriptor, <<~YAML)
        schema_version: "1"
        id: member
        data_sources:
          - {id: doc, file: doc.yaml, kind: file:yaml}
          - {id: extra, file: extra.yaml, kind: file:yaml}
      YAML
      write(dir, "member/extra.yaml", "title: extra\n")
      changed = NextGraph::GraphResolver.for([input])
      expect(changed).not_to equal(first)
      expect(changed.inputs.keys).to include("member/extra")
    end
  end
end
