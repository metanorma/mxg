# frozen_string_literal: true

module NextGraph
  # The projection language v1 (#13/#29): a typed pipeline from the model
  # graph to an OutputModel — select → compose → derive → label → present →
  # emit. Every stage is declared data (lutaml-model configuration classes);
  # the evaluator is pure:
  #   (graph, definition, parameter bindings, profiles)
  #     → OutputModel + Diagnostics + Lineage.
  module Projection
    autoload :Definition,          "next_graph/projection/definition"
    autoload :Query,               "next_graph/projection/query"
    autoload :Predicate,           "next_graph/projection/query"
    autoload :Parameter,           "next_graph/projection/parameter"
    autoload :TransformDeclaration, "next_graph/projection/definition"
    autoload :Compose,             "next_graph/projection/definition"
    autoload :ProfileBinding,      "next_graph/projection/definition"
    autoload :Emit,                "next_graph/projection/definition"
    autoload :Fidelity,            "next_graph/projection/definition"
    autoload :Node,                "next_graph/projection/node"
    autoload :Entry,               "next_graph/projection/output_model"
    autoload :Emission,            "next_graph/projection/output_model"
    autoload :Route,               "next_graph/projection/output_model"
    autoload :OutputModel,         "next_graph/projection/output_model"
    autoload :Result,              "next_graph/projection/output_model"
    autoload :Evaluator,           "next_graph/projection/evaluator"
    autoload :Transforms,          "next_graph/projection/transforms"
  end
end
