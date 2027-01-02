# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "stringio"
require "tmpdir"

RSpec.describe "NextGraph ceradoc.parse-documents Ractor execution" do
  def write(dir, relative, content)
    path = File.join(dir, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
    path
  end

  def write_project(dir)
    write(dir, "docs/a.adoc", <<~ADOC)
      = Doc A
      :docidentifier: A-1

      == Section A

      See <<b>> and <<a>>.

      [[a]]
      Anchor A.
    ADOC
    write(dir, "docs/b.adoc", <<~ADOC)
      = Doc B
      :docidentifier: B-1

      == Section B

      include::inc.adoc[]
    ADOC
    write(dir, "docs/inc.adoc", "Included text with [[b]] anchor.\n")
    write(dir, "input.yml", <<~YAML)
      schema_version: "1"
      id: demo
      data_sources:
        - {id: a, file: docs/a.adoc, kind: file:metanorma+adoc}
        - {id: b, file: docs/b.adoc, kind: file:metanorma+adoc}
    YAML
    write(dir, "processes.yml", <<~YAML)
      schema_version: "1"
      id: demo-processes
      models:
        - {id: parsed, kind: metanorma:document-set@1}
      processes:
        - id: parse-documents
          processor: ceradoc
          method: parse-documents
          input:
            sources: [a, b]
          output: parsed
    YAML
    write(dir, "output.yml", "schema_version: \"1\"\nid: demo-output\noutputs: []\n")
    File.join(dir, "input.yml")
  end

  def run_parse(input)
    quiet do
      build = NextGraph::Build.new([input], cache: false, retain: :all,
                                   targets: ["parsed"])
      build.run
      build
    end
  end

  def quiet
    original = $stdout
    $stdout = StringIO.new
    yield
  ensure
    $stdout = original
  end

  def child_signature(model)
    model.children.map do |child|
      [
        child.id,
        child.path,
        child.source_path,
        child.aliases,
        child.attributes.to_json,
        child.needs.map { |need| [need.reference.class.name, need.reference.id, need.clause] },
        child.provides.map { |provide| [provide.reference.class.name, provide.reference.id, provide.clause] },
        child.content.to_yaml,
      ]
    end
  end

  it "gives the same document set in source order sequentially and in Ractors" do
    Dir.mktmpdir("mxg-parse-ractor") do |dir|
      input = write_project(dir)
      previous = ENV["MXG_RACTOR_WORKERS"]
      previous_parse = ENV["MXG_RACTOR_PARSE"]
      begin
        ENV["MXG_RACTOR_WORKERS"] = "0"
        sequential = run_parse(input).executor.store["parsed"]

        ENV.delete("MXG_RACTOR_WORKERS")
        ENV["MXG_RACTOR_PARSE"] = "1"
        parallel = run_parse(input).executor.store["parsed"]

        expect(child_signature(parallel)).to eq(child_signature(sequential))
        expect(parallel.children.map(&:id)).to eq(["parsed/a", "parsed/b"])
        expect(parallel.children.flat_map(&:needs).map(&:label))
          .to include("b", "a")
        expect(parallel.children.flat_map(&:provides).map(&:id))
          .to include("a", "b")
      ensure
        if previous.nil?
          ENV.delete("MXG_RACTOR_WORKERS")
        else
          ENV["MXG_RACTOR_WORKERS"] = previous
        end
        if previous_parse.nil?
          ENV.delete("MXG_RACTOR_PARSE")
        else
          ENV["MXG_RACTOR_PARSE"] = previous_parse
        end
      end
    end
  end

  it "keeps the sequential path by default and when the pool is disabled" do
    Dir.mktmpdir("mxg-parse-sequential") do |dir|
      input = write_project(dir)
      previous = ENV["MXG_RACTOR_WORKERS"]
      previous_parse = ENV["MXG_RACTOR_PARSE"]
      begin
        ENV.delete("MXG_RACTOR_PARSE")
        ENV["MXG_RACTOR_WORKERS"] = "0"
        build = run_parse(input)
        model = build.executor.store["parsed"]
        expect(model.children.map(&:id)).to eq(["parsed/a", "parsed/b"])
        expect(model.children.map { |child| child.attributes["relative_path"] })
          .to eq(["a.adoc", "b.adoc"])
      ensure
        if previous.nil?
          ENV.delete("MXG_RACTOR_WORKERS")
        else
          ENV["MXG_RACTOR_WORKERS"] = previous
        end
        if previous_parse.nil?
          ENV.delete("MXG_RACTOR_PARSE")
        else
          ENV["MXG_RACTOR_PARSE"] = previous_parse
        end
      end
    end
  end
end
