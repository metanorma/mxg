# frozen_string_literal: true

require "thor"

module NextGraph
  # The command-line interface (Thor): point at the config file(s) and run
  # the model composition graph.
  #
  #   bundle exec mxg CONFIG... [--out-root DIR] [--target NAME...] [--check]
  #
  # A CONFIG is a deliverable/output file (e.g. output1.yml) or an input.yml.
  # A file's `include:` list composes other config files relative to it —
  # the same input.yml can be included by several deliverables.
  class CLI < Thor::Group
    namespace "mxg"
    desc <<~DESC
      Model composition graph — validate, resolve and build a composed
      configuration. Points at the config file(s): a deliverable/output
      file (e.g. output1.yml) or an input.yml. A config file's `include:`
      list composes other config files relative to it, so output1.yml and
      output2.yml can include the same shared input.yml.
    DESC

    argument :configs, type: :array, required: true,
                       desc: "config file(s): deliverable/output yml or input.yml"

    class_option :out_root, type: :string,
                            desc: "output root directory (default: the config directory)"
    class_option :target, type: :array,
                          desc: "targets to build: artifact id or target name (default: all artifacts)"
    class_option :check, type: :boolean,
                         desc: "validate and print the plan, then stop"

    def build
      Build.new(configs,
                out_root: options[:out_root],
                targets: options[:target]).run(check_only: options[:check])
    end
  end
end
