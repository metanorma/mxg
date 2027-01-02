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
    autoload :VariantAxes,         "next_graph/projection/variant_axes"
    autoload :VariantAxis,         "next_graph/projection/variant_axes"
    autoload :VariantValues,       "next_graph/projection/variant_axes"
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
    autoload :Declaration,         "next_graph/projection/declaration"
    autoload :Evaluation,          "next_graph/projection/evaluation"
    autoload :ResultCache,         "next_graph/projection/result_cache"
    autoload :Plan,                "next_graph/projection/plan"
    autoload :RevisionPin,         "next_graph/projection/revision_pin"
    autoload :RevisionPinResolver, "next_graph/projection/revision_pin"
    autoload :RevisionPinResolution, "next_graph/projection/revision_pin"
    autoload :FormulaPinIdentity,  "next_graph/projection/revision_identity"
    autoload :VocabularyPinIdentity, "next_graph/projection/revision_identity"
    autoload :RevisionDate,        "next_graph/projection/revision_identity"
    autoload :RevisionClassification, "next_graph/projection/revision_identity"
    autoload :RevisionAmendment,   "next_graph/projection/revision_identity"
    autoload :RevixRevision,       "next_graph/projection/revision_identity"
    autoload :PinnedReference,     "next_graph/projection/revision_identity"
    autoload :Formula,             "next_graph/projection/formula"
    autoload :Claims,              "next_graph/projection/claims"
    autoload :AmendmentFold,       "next_graph/projection/amendment_fold"
    autoload :LocaleVariants,      "next_graph/projection/locale_variants"
    autoload :DerivedViews,        "next_graph/projection/derived_views"
    autoload :DerivedViewResult,   "next_graph/projection/derived_views"
    autoload :DerivedViewTransform, "next_graph/projection/derived_views"
    autoload :TransformContext,    "next_graph/projection/transforms"
  end
end
