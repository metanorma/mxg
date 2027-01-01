# frozen_string_literal: true

module NextGraph
  # The config file declarations — every config record is a class with typed
  # attributes, loaded through lutaml-model (the Config classes in
  # lib/next_graph/config/). The loader turns them into the graph classes:
  # GraphInput, Processor, GraphProcess, GraphOutput, GraphTarget,
  # GraphKind.
  module Config
    autoload :Argument,       "next_graph/config/argument"
    autoload :Component,      "next_graph/config/component"
    autoload :DataSource,     "next_graph/config/data_source"
    autoload :Expansion,      "next_graph/config/expansion"
    autoload :File,           "next_graph/config/file"
    autoload :Layout,         "next_graph/config/layout"
    autoload :Method,         "next_graph/config/method"
    autoload :Model,          "next_graph/config/model"
    autoload :Output,         "next_graph/config/output"
    autoload :Originated,     "next_graph/config/originated"
    autoload :Port,           "next_graph/config/port"
    autoload :Process,        "next_graph/config/process"
    autoload :Profile,        "next_graph/config/profile"
    autoload :SelagraphLoader, "next_graph/config/selagraph_loader"
    autoload :Redirect,       "next_graph/config/site"
    autoload :Site,           "next_graph/config/site"
    autoload :View,           "next_graph/config/view"
    autoload :Processor,      "next_graph/config/processor"
    autoload :ProcessorsFile, "next_graph/config/processors_file"
    autoload :Value,          "next_graph/config/value"
  end
end
