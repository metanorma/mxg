# frozen_string_literal: true

module NextGraph
  # The LML SSOT model catalogue (#33): the annotations layered over the
  # lutaml-model declarations (lib/next_graph/config, lib/next_graph/projection)
  # that describe how each model is projected into LML, JSON Schema and the
  # generated Ruby bindings.
  #
  # The model structure itself — attributes, types, collections, wire mappings
  # and defaults — is read from the lutaml-model classes through
  # Lutaml::Model::Lml (one LML document per model). This module only declares
  # what the classes cannot express today: required keys, regex constraints,
  # references to the shared value types, schema-level constraints (e.g. the
  # data-source file/root exclusivity) and the document roots.
  module LmlSchema
    SCHEMA_DRAFT = "https://json-schema.org/draft/2020-12/schema"
    BASE_ID = "https://metanorma.org/schema/next-graph"

    # The root model the configuration documents are projected from.
    MODEL_ROOTS = ["NextGraph::Config::File"].freeze

    KIND_REF_PATTERN = "^[a-z][a-z0-9-]*:[a-z][a-z0-9-]*(?:\\+[a-z][a-z0-9-]*)?(?:@[0-9][0-9A-Za-z.-]*)?$"
    KIND_REF_URL_PATTERN = "^(https?://|/|\\.)"
    PROCESSOR_NAME_PATTERN = "^[a-z][a-z0-9-]*$"
    METHOD_NAME_PATTERN = "^[a-z][a-z0-9-]*$"

    # LML pattern literals are slash-delimited; escape "/" for the LML source
    # while the JSON Schema $defs keep the canonical ECMA patterns.
    KIND_REF_LML_PATTERN = KIND_REF_PATTERN.gsub("/", "\\/").freeze
    KIND_REF_URL_LML_PATTERN = KIND_REF_URL_PATTERN.gsub("/", "\\/").freeze

    # The shared value definitions (not lutaml models): id, kind/method/target
    # references, the input map, the port declaration and the variant axes.
    SPECIAL_DEFINITIONS = {
      "id" => {
        "type" => "string",
      },
      "kind_ref" => {
        "description" => "A kind reference — the model type of the node: {family}:{type} optional " \
                         "+{syntax} (a file model, e.g. file:metanorma+xml, file:liquid+adoc = a liquid " \
                         "template over the adoc syntax, file:yaml), optional @version for model families " \
                         "(metanorma:document@1); or a URL/path to a user-defined LML model.",
        "anyOf" => [
          {
            "type" => "string",
            "pattern" => KIND_REF_PATTERN,
          },
          {
            "type" => "string",
            "pattern" => KIND_REF_URL_PATTERN,
          },
        ],
      },
      "target_ref" => {
        "type" => "string",
        "minLength" => 1,
        "description" => "A target — a model node id: a data-source model declared in input.yml " \
                         "(id, kind, location) or a target a step produces (its `output`, declared in models: " \
                         "with its kind), or an expansion token ($in.<port>, $expansion.<id>.<port>).",
      },
      "processor_name" => {
        "description" => "A processor name — the tool (metanorma, ceradoc, lutaml, …).",
        "type" => "string",
        "pattern" => PROCESSOR_NAME_PATTERN,
      },
      "method_name" => {
        "description" => "A method of the processor (compile, parse, …).",
        "type" => "string",
        "pattern" => METHOD_NAME_PATTERN,
      },
      "input_map" => {
        "type" => "object",
        "additionalProperties" => {
          "oneOf" => [
            { "$ref" => "#/$defs/target_ref" },
            {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/target_ref" },
            },
          ],
        },
      },
      "port_declaration" => {
        "type" => "object",
        "additionalProperties" => false,
        "properties" => {
          "kind" => {
            "oneOf" => [
              { "$ref" => "#/$defs/kind_ref" },
              {
                "type" => "array",
                "items" => { "$ref" => "#/$defs/kind_ref" },
              },
            ],
          },
          "optional" => { "type" => "boolean" },
          "description" => { "type" => "string" },
        },
      },
      "variant" => {
        "type" => "object",
        "additionalProperties" => false,
        "properties" => (%w[edition locale script language stage amendment amendment_state direction])
                       .each_with_object({}) { |field, map| map[field] = { "type" => "string" } },
        "description" => "Variant axes (edition, locale, script, language, stage, amendment/amendment_state, direction).",
      },
    }.freeze

    # Per-model annotations. `required` lists attribute names, `patterns` maps
    # attribute name to an LML regex literal, `refs` maps attribute name to a
    # shared $defs name, `property_overrides` replaces the generated property
    # schema for an attribute, and `constraints` are merged into the model
    # definition (e.g. the data-source location oneOf).
    MODEL_ANNOTATIONS = {
      "Config::File" => {
        def_name: "file",
        definition: "One config file — input.yml, processes.yml, output.yml, or a deliverable/output file: " \
                    "any subset of the declarations, plus `include:` references to other config files that " \
                    "compose into this one.",
        refs: { "id" => "id" },
        property_overrides: {
          "source_root" => { "type" => "string", "minLength" => 1 },
          "includes" => {
            "type" => "array",
            "items" => { "type" => "string", "minLength" => 1 },
            "description" => "Config files composed into this one (relative to this file): maps merge, lists append.",
          },
          "variants" => { "$ref" => "#/$defs/variant" },
        },
      },
      "ExecutionProfile" => {
        def_name: "execution_profile",
        definition: "The declarative execution profile and diagnostic policy block: on_level / on_category " \
                    "actions, warnings_as_errors, max_errors and console/structured sink configuration.",
        property_overrides: {
          "on_level" => { "type" => "object", "additionalProperties" => { "type" => "string" } },
          "on_category" => { "type" => "object", "additionalProperties" => { "type" => "string" } },
          "console" => { "type" => "string" },
          "structured" => { "type" => "string" },
        },
      },
      "Config::DataSource" => {
        def_name: "data_source",
        definition: "A data-source entry of input.yml — the data declaration: its id (the target name), " \
                    "its model kind, its location (file: or root:), its config attributes and its citation aliases.",
        required: %w[id],
        patterns: { "kind" => KIND_REF_LML_PATTERN },
        refs: { "id" => "id", "kind" => "kind_ref" },
        property_overrides: {
          "file" => { "type" => "string", "minLength" => 1, "description" => "A single source file." },
          "root" => { "type" => "string", "minLength" => 1, "description" => "A directory of same-schema files." },
          "attach_to" => { "type" => "string", "description" => "The clause anchor the model attaches to." },
          "config_attributes" => { "type" => "object", "description" => "Config-declared attributes (role, category, …)." },
          "aliases" => {
            "type" => "array",
            "items" => { "type" => "string" },
            "description" => "Citation aliases for cross-document resolution (e.g. ISO 32000-2).",
          },
        },
        constraints: [
          { "oneOf" => [{ "required" => ["file"] }, { "required" => ["root"] }] },
        ],
      },
      "Config::Model" => {
        def_name: "model_node",
        definition: "A model node of processes.yml `models:` — the produced target and its kind, optionally " \
                    "with nested child targets.",
        required: %w[id kind],
        patterns: { "kind" => KIND_REF_LML_PATTERN },
        refs: { "id" => "id", "kind" => "kind_ref" },
      },
      "Config::Process" => {
        def_name: "process",
        definition: "A workflow step of processes.yml `processes:` — its own id, the processor and method it " \
                    "calls, the targets its input ports require, its args, and the target its `output` names.",
        required: %w[id processor processor_method output],
        patterns: {
          "processor" => PROCESSOR_NAME_PATTERN,
          "processor_method" => METHOD_NAME_PATTERN,
        },
        refs: {
          "id" => "id",
          "processor" => "processor_name",
          "processor_method" => "method_name",
          "output" => "target_ref",
        },
        property_overrides: {
          "input" => { "$ref" => "#/$defs/input_map" },
          "args" => { "type" => "object" },
        },
      },
      "Config::Output" => {
        def_name: "output",
        definition: "An output definition of output.yml `outputs:` — a process instance over a processor " \
                    "method: the artifact id, the processor and method, the target its input ports bind and its args.",
        required: %w[id processor processor_method],
        patterns: {
          "processor" => PROCESSOR_NAME_PATTERN,
          "processor_method" => METHOD_NAME_PATTERN,
        },
        refs: {
          "id" => "id",
          "processor" => "processor_name",
          "processor_method" => "method_name",
        },
        property_overrides: {
          "input" => { "$ref" => "#/$defs/input_map" },
          "args" => { "type" => "object" },
        },
      },
      "Config::Component" => {
        def_name: "component",
        definition: "A reusable graph component — a parameterized subgraph with typed input ports, local models " \
                    "and processes, and named output ports that point at local target names.",
        required: %w[id],
        refs: { "id" => "id" },
        property_overrides: {
          "inputs" => {
            "type" => "object",
            "additionalProperties" => { "$ref" => "#/$defs/port_declaration" },
          },
          "outputs" => {
            "type" => "object",
            "additionalProperties" => { "type" => "string", "minLength" => 1 },
          },
        },
      },
      "Config::Expansion" => {
        def_name: "expansion",
        definition: "An expansion of a component over member descriptor ids. For each member, an instance id " \
                    "equals the member id; component input ports bind either from shared `bind` values or from " \
                    "child targets `<member>/<port>`.",
        required: %w[id component],
        refs: { "id" => "id", "component" => "id" },
        property_overrides: {
          "members" => {
            "type" => "array",
            "items" => { "$ref" => "#/$defs/id" },
          },
          "bind" => { "type" => "object" },
        },
      },
      "Config::View" => {
        def_name: "view",
        definition: "A view declaration of the composed build spec (#15): a named typed query over the " \
                    "collection graph (the rendering configuration's view).",
        required: %w[name],
        property_overrides: {
          "query" => {
            "type" => "object",
            "description" => "The typed node query (kind, ids, ancestor_kinds, depth, predicates, variant fields).",
          },
        },
      },
      "Config::Layout" => {
        def_name: "layout",
        definition: "A layout declaration of the composed build spec (#15): the strategy mapping view entries " \
                    "to output envelopes (one-entry-per-route, one-entry-per-file, grouped, single-publication) " \
                    "and its path template.",
        required: %w[name],
      },
      "Config::Profile" => {
        def_name: "profile",
        definition: "A profile reference of the composed build spec (#15): the profile name, kind " \
                    "(site / theme / pdf / document), version, source and options.",
        required: %w[name],
        property_overrides: {
          "options" => { "type" => "object" },
        },
      },
      "Config::Site" => {
        def_name: "site",
        definition: "The site block of the composed build spec (#15): base URL, start route, routing policy, " \
                    "redirects, metadata and search settings.",
        property_overrides: {
          "routing_policy" => { "type" => "object" },
          "search" => { "type" => "object" },
          "feeds" => { "type" => "object" },
          "metadata" => { "type" => "object" },
        },
      },
      "Config::Redirect" => {
        def_name: "redirect",
        definition: "A static redirect of the site block: from → to with status.",
        required: %w[from to],
      },
      "Projection::Parameter" => {
        def_name: "parameter",
        definition: "A typed projection parameter (#22): a name, a type (string | integer | boolean | enum | variant), " \
                    "an optional default and enum constraints.",
        required: %w[name],
        property_overrides: {
          "type" => { "type" => "string", "description" => "string | integer | boolean | enum | variant" },
          "allowed_values" => {
            "type" => "array",
            "items" => { "type" => "string" },
          },
          "description" => { "type" => "string" },
        },
      },
      "Projection::TransformDeclaration" => {
        def_name: "transform",
        definition: "A named registered transform declaration (derive stage): the transform name and its " \
                    "typed parameters (validated against the transform's parameter schema).",
        required: %w[name],
        property_overrides: {
          "parameters" => { "type" => "object" },
        },
      },
      "Projection::Definition" => {
        def_name: "projection",
        definition: "The projection language definition: select → compose → derive → label → present → emit.",
        required: %w[name],
        refs: {
          "select" => "query",
          "compose" => "compose",
          "label" => "profile_binding",
          "fidelity" => "fidelity",
        },
      },
      "Projection::Query" => {
        def_name: "query",
        definition: "The typed query model behind select: node kind, identity set, ancestry/depth, metadata, " \
                    "predicates and variant predicates.",
        # Like the legacy schema, the nested projection objects accept extra
        # keys (the loader does not reject them); the generated model still
        # documents and types every known field.
        additional_properties: true,
        property_overrides: {
          "metadata" => { "type" => "object" },
        },
      },
      "Projection::Predicate" => {
        def_name: "predicate",
        definition: "A typed predicate over a node field or metadata (`metadata.<key>`, `variant.<field>`, " \
                    "id, kind, title, address, …). No arbitrary expression language: field + operator + value(s).",
        additional_properties: true,
      },
      "Projection::Compose" => {
        def_name: "compose",
        definition: "The compose stage: ordered spine traversal, include/exclude kinds, derived context " \
                    "(ancestors / address / title) and subtree collapse.",
        additional_properties: true,
      },
      "Projection::ProfileBinding" => {
        def_name: "profile_binding",
        definition: "A profile binding: a profile reference for label (LADL label style) or present " \
                    "(presentation profile per output kind).",
        additional_properties: true,
      },
      "Projection::Emit" => {
        def_name: "emit",
        definition: "The emit stage: artifact kind + layout + destination (+ optional profile and path " \
                    "template); one emit per artifact kind emitted from the same entries.",
        additional_properties: true,
      },
      "Projection::Fidelity" => {
        def_name: "fidelity",
        definition: "A projection's fidelity contract: what node identities, anchors, links, text and " \
                    "semantics it preserves, and what reshaping it allows — parity is declared rather than assumed.",
        additional_properties: true,
      },
    }.freeze

    # The document schemas: the root model (Config::File) projected onto the
    # keys each document accepts and requires. `properties` lists Config::File
    # attribute names; the generator maps them to their key_value wire names.
    DOCUMENTS = {
      "data-source" => {
        title: "Metanorma collection data source definition (input.yml)",
        description: "The static data declaration. Every entry is a data source — a model; documents are " \
                     "models too. Paths are relative to the config file. No YAML anchors/aliases/merge keys.",
        properties: %w[
          schema_version id strict execution_profile diagnostics includes source_root
          data_sources views layouts profiles parameters transforms projections site variants
        ],
        required: %w[schema_version id data_sources],
        min_items: { "data_sources" => 1 },
      },
      "processes" => {
        title: "Metanorma collection workflow — processes (processes.yml)",
        description: "The workflow over the normalized graph: the model graph (`models:` — the targets the " \
                     "workflow produces, each with its kind; the data-source models are declared in input.yml: " \
                     "id = target name, kind + location), the process steps (Graph Process interface: id, " \
                     "processor, method, input, args, output), reusable components and expansions.",
        properties: %w[
          schema_version id strict execution_profile diagnostics includes models processes
          components expansions views layouts profiles parameters transforms projections site variants
        ],
        required: %w[schema_version id],
      },
      "output" => {
        title: "Metanorma collection output definition (output.yml)",
        description: "The artifact definitions over the graph: each output is a process instance over a " \
                     "graph processor method — a processor + method, the method's declared input ports bound " \
                     "to targets, and the method's args (the files.write engine: model port → destination arg).",
        properties: %w[
          schema_version id strict execution_profile diagnostics includes outputs views layouts
          profiles parameters transforms projections site variants
        ],
        required: %w[schema_version id],
      },
      "config" => {
        title: "Metanorma collection composed build specification",
        description: "One schema-versioned configuration model composed with include: sources (data_sources), " \
                     "components, expansions, models, processes, outputs and the strict diagnostic policy. " \
                     "Composes with include (maps merge, lists append).",
        properties: %w[
          schema_version id strict execution_profile diagnostics includes source_root data_sources
          components expansions models processes outputs views layouts profiles site variants
          parameters transforms projections
        ],
        required: %w[schema_version id],
      },
    }.freeze

    COMPATIBILITY = "exact"
    MIGRATION = "none"
    SUPPORTED_VERSION = NextGraph::SCHEMA_VERSION

    class << self
      # "NextGraph::Config::DataSource" -> "Config::DataSource"
      def short_name(full_name)
        full_name.to_s.delete_prefix("NextGraph::")
      end

      def file_stem(short_name)
        short_name.to_s.split("::").map { |part| underscore(part) }.join("/")
      end

      def model_def_name(short_name)
        annotation(short_name).fetch(:def_name) do
          underscore(short_name.to_s.split("::").last)
        end
      end

      def annotation(short_name)
        MODEL_ANNOTATIONS.fetch(short_name.to_s, {})
      end

      def lml_path(short_name)
        "schema/lml/#{file_stem(short_name)}.lml"
      end

      def schema_path(document)
        "schema/json/#{document}.schema.json"
      end

      def model_short_names
        MODEL_ANNOTATIONS.keys
      end

      def version_policies
        DOCUMENTS.each_key.each_with_object({}) do |document, policies|
          policies[document] = {
            "schema_version" => SUPPORTED_VERSION,
            "supported_versions" => [SUPPORTED_VERSION],
            "compatibility" => COMPATIBILITY,
            "migration" => MIGRATION,
          }
        end
      end

      private

      def underscore(value)
        value.to_s
             .gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2')
             .gsub(/([a-z\d])([A-Z])/, '\1_\2')
             .tr("-", "_")
             .downcase
      end
    end
  end
end
