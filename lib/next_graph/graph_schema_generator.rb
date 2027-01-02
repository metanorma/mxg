# frozen_string_literal: true

require "json"
require "fileutils"

module NextGraph
  # Generates the configuration JSON Schemas from one model definition
  # (#16): the data-source (input.yml), processes (processes.yml), output
  # (output.yml) and composed config schemas. The property keys mirror the
  # Config classes (lib/next_graph/config/) and the runtime schema check
  # (GraphConfigSchema); `script/generate_schemas.rb --check` fails CI when
  # the committed schemas drift.
  class GraphSchemaGenerator
    SCHEMA_DRAFT = "https://json-schema.org/draft/2020-12/schema"
    BASE_ID = "https://metanorma.org/schema/next-graph"
    NAMES = %w[data-source processes output config].freeze

    class << self
      def schemas
        {
          "data-source" => data_source_schema,
          "processes" => process_schema,
          "output" => output_schema,
          "config" => config_schema,
        }
      end

      def render(name)
        schema = schemas[name.to_s] or
          raise ArgumentError, "unknown schema #{name.inspect}"
        "#{JSON.pretty_generate(schema)}\n"
      end

      # write (or check) the schemas into dir; returns the list of drifted
      # or written names
      def write(dir, check: false)
        changed = []
        schemas.each do |name, schema|
          path = File.join(dir, "#{name}.schema.json")
          content = "#{JSON.pretty_generate(schema)}\n"
          if File.file?(path) && File.read(path) == content
            next
          end

          changed << "#{name}.schema.json"
          File.write(path, content) unless check
        end
        changed
      end

      private

      # --- shared definitions --------------------------------------------

      def id_def
        {
          "type" => "string",
          "pattern" => "^[A-Za-z0-9][A-Za-z0-9._-]*$",
        }
      end

      def target_ref_def
        {
          "type" => "string",
          "minLength" => 1,
          "description" => "A target — a model node id: a data-source model declared in input.yml " \
                           "(id, kind, location) or a target a step produces (its `output`, declared in models: " \
                           "with its kind), or an expansion token ($in.<port>, $expansion.<id>.<port>).",
        }
      end

      def kind_ref_def
        {
          "description" => "A kind reference — the model type of the node: {family}:{type} optional " \
                           "+{syntax} (a file model, e.g. file:metanorma+xml, file:liquid+adoc = a liquid " \
                           "template over the adoc syntax, file:yaml), optional @version for model families " \
                           "(metanorma:document@1); or a URL/path to a user-defined LML model.",
          "anyOf" => [
            {
              "type" => "string",
              "pattern" => "^[a-z][a-z0-9-]*:[a-z][a-z0-9-]*(?:\\+[a-z][a-z0-9-]*)?(?:@[0-9][0-9A-Za-z.-]*)?$",
            },
            {
              "type" => "string",
              "pattern" => "^(https?://|/|\\.)",
            },
          ],
        }
      end

      def processor_name_def
        {
          "description" => "A processor name — the tool (metanorma, ceradoc, lutaml, …).",
          "type" => "string",
          "pattern" => "^[a-z][a-z0-9-]*$",
        }
      end

      def method_name_def
        {
          "description" => "A method of the processor (compile, parse, …).",
          "type" => "string",
          "pattern" => "^[a-z][a-z0-9-]*$",
        }
      end

      def input_map_def
        {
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
        }
      end

      def data_source_def
        {
          "type" => "object",
          "required" => ["id"],
          "additionalProperties" => false,
          "properties" => {
            "id" => { "$ref" => "#/$defs/id" },
            "file" => {
              "type" => "string",
              "minLength" => 1,
              "description" => "A single source file.",
            },
            "root" => {
              "type" => "string",
              "minLength" => 1,
              "description" => "A directory of same-schema files.",
            },
            "attach_to" => {
              "type" => "string",
              "description" => "The clause anchor the model attaches to.",
            },
            "attributes" => {
              "type" => "object",
              "description" => "Config-declared attributes (role, category, …).",
            },
            "aliases" => {
              "type" => "array",
              "items" => { "type" => "string" },
              "description" => "Citation aliases for cross-document resolution (e.g. ISO 32000-2).",
            },
            "kind" => {
              "$ref" => "#/$defs/kind_ref",
              "description" => "Required when the source cannot self-declare (a directory, a header-less " \
                               "format); optional otherwise and must agree with the file's own declaration.",
            },
          },
          "oneOf" => [
            { "required" => ["file"] },
            { "required" => ["root"] },
          ],
        }
      end

      def model_node_def
        {
          "type" => "object",
          "required" => ["id", "kind"],
          "additionalProperties" => false,
          "properties" => {
            "id" => { "$ref" => "#/$defs/id" },
            "kind" => { "$ref" => "#/$defs/kind_ref" },
            "attributes" => { "type" => "object" },
            "aliases" => {
              "type" => "array",
              "items" => { "type" => "string" },
            },
            "children" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/model_node" },
            },
          },
        }
      end

      def process_def
        {
          "type" => "object",
          "required" => ["id", "processor", "method", "output"],
          "additionalProperties" => false,
          "properties" => {
            "id" => { "$ref" => "#/$defs/id" },
            "processor" => { "$ref" => "#/$defs/processor_name" },
            "method" => { "$ref" => "#/$defs/method_name" },
            "input" => { "$ref" => "#/$defs/input_map" },
            "args" => { "type" => "object" },
            "output" => { "$ref" => "#/$defs/target_ref" },
          },
        }
      end

      def output_def
        {
          "type" => "object",
          "required" => ["id", "processor", "method"],
          "additionalProperties" => false,
          "properties" => {
            "id" => { "$ref" => "#/$defs/id" },
            "processor" => { "$ref" => "#/$defs/processor_name" },
            "method" => { "$ref" => "#/$defs/method_name" },
            "input" => { "$ref" => "#/$defs/input_map" },
            "args" => { "type" => "object" },
          },
        }
      end

      def port_declaration_def
        {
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
        }
      end

      def component_def
        {
          "type" => "object",
          "required" => ["id"],
          "additionalProperties" => false,
          "properties" => {
            "id" => { "$ref" => "#/$defs/id" },
            "inputs" => {
              "type" => "object",
              "additionalProperties" => { "$ref" => "#/$defs/port_declaration" },
            },
            "outputs" => {
              "type" => "object",
              "additionalProperties" => {
                "type" => "string",
                "minLength" => 1,
              },
            },
            "models" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/model_node" },
            },
            "processes" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/process" },
            },
          },
        }
      end

      def expansion_def
        {
          "type" => "object",
          "required" => ["id", "component"],
          "additionalProperties" => false,
          "properties" => {
            "id" => { "$ref" => "#/$defs/id" },
            "component" => { "$ref" => "#/$defs/id" },
            "members" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/id" },
            },
            "bind" => { "type" => "object" },
          },
        }
      end

      def include_def
        {
          "type" => "array",
          "items" => { "type" => "string", "minLength" => 1 },
          "description" => "Config files composed into this one (relative to this file): maps merge, lists append.",
        }
      end

      def execution_profile_def
        {
          "type" => "string",
          "minLength" => 1,
          "description" => "Execution profile name: release (default), strict, preview, draft, editor, lsp or quiet.",
        }
      end

      def diagnostics_def
        {
          "type" => "object",
          "additionalProperties" => false,
          "properties" => {
            "name" => { "type" => "string" },
            "on_level" => {
              "type" => "object",
              "additionalProperties" => { "type" => "string" },
            },
            "on_category" => {
              "type" => "object",
              "additionalProperties" => { "type" => "string" },
            },
            "warnings_as_errors" => { "type" => "boolean" },
            "max_errors" => { "type" => "integer", "minimum" => 1 },
            "console" => { "type" => "string", "enum" => %w[full summary quiet] },
            "structured" => { "type" => "string", "enum" => %w[precono json both none] },
            "suppression" => { "type" => "string" },
          },
          "description" => "The declarative execution profile overrides: level/category policy actions, warnings_as_errors, max_errors and sink configuration.",
        }
      end

      def strict_def
        {
          "type" => "boolean",
          "description" => "Strict diagnostic policy: warnings fail the build as errors.",
        }
      end

      def object_def(properties, required: [], description: nil)
        {
          "type" => "object",
          "required" => required,
          "additionalProperties" => false,
          "properties" => properties,
          "description" => description,
        }.compact
      end

      def string_prop(description = nil)
        { "type" => "string", "description" => description }.compact
      end

      def view_def
        object_def(
          {
            "name" => string_prop,
            "description" => string_prop,
            "query" => {
              "type" => "object",
              "description" => "The typed node query (kind, ids, ancestor_kinds, depth, predicates, variant fields).",
            },
          },
          required: ["name"],
          description: "A named view: a typed query over the collection graph.",
        )
      end

      def layout_def
        object_def(
          {
            "name" => string_prop,
            "strategy" => string_prop("one-entry-per-route | one-entry-per-file | grouped | single-publication"),
            "group_by" => string_prop("parent | root"),
            "path_template" => string_prop,
          },
          required: ["name"],
          description: "A layout: the strategy mapping view entries to routes/files.",
        )
      end

      def profile_def
        object_def(
          {
            "name" => string_prop,
            "kind" => string_prop("site | theme | pdf | document"),
            "version" => string_prop,
            "source" => string_prop,
            "options" => { "type" => "object" },
          },
          required: ["name"],
          description: "A profile reference.",
        )
      end

      def redirect_def
        object_def(
          {
            "from" => string_prop,
            "to" => string_prop,
            "status" => { "type" => "integer" },
          },
          required: %w[from to],
        )
      end

      def site_def
        object_def(
          {
            "base_url" => string_prop,
            "base_path" => string_prop,
            "start_route" => string_prop,
            "routing_policy" => { "type" => "object" },
            "redirects" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/redirect" },
            },
            "nav_override" => string_prop,
            "search" => { "type" => "object" },
            "feeds" => { "type" => "object" },
            "metadata" => { "type" => "object" },
            "edit_url" => string_prop,
          },
          description: "The site block: base URL, start route, routing policy, redirects, metadata.",
        )
      end

      def variant_def
        properties = %w[edition locale script language stage amendment amendment_state direction]
                     .each_with_object({}) { |field, map| map[field] = string_prop }
        object_def(
          properties,
          description: "Variant axes (edition, locale, script, language, stage, amendment/amendment_state, direction).",
        )
      end

      def parameter_def
        object_def(
          {
            "name" => string_prop,
            "type" => string_prop("string | integer | boolean | enum | variant"),
            "default" => string_prop,
            "values" => {
              "type" => "array",
              "items" => string_prop,
            },
            "description" => string_prop,
          },
          required: ["name"],
          description: "A typed projection parameter with optional default and enum constraints.",
        )
      end

      def transform_def
        object_def(
          {
            "name" => string_prop,
            "parameters" => { "type" => "object" },
          },
          required: ["name"],
          description: "A named registered derive transform with typed parameters.",
        )
      end

      def projection_def
        object_def(
          {
            "schema_version" => string_prop,
            "name" => string_prop,
            "description" => string_prop,
            "parameters" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/parameter" },
            },
            "select" => { "type" => "object" },
            "compose" => { "type" => "object" },
            "derive" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/transform" },
            },
            "label" => { "type" => "object" },
            "present" => { "type" => "array", "items" => { "type" => "object" } },
            "emit" => { "type" => "array", "items" => { "type" => "object" } },
            "fidelity" => { "type" => "object" },
          },
          required: ["name"],
          description: "A projection language definition: select → compose → derive → label → present → emit.",
        )
      end

      def common_defs
        {
          "id" => id_def,
          "kind_ref" => kind_ref_def,
          "target_ref" => target_ref_def,
          "processor_name" => processor_name_def,
          "method_name" => method_name_def,
          "input_map" => input_map_def,
        }
      end

      def root_properties(extra)
        {
          "schema_version" => { "const" => SCHEMA_VERSION },
          "id" => { "$ref" => "#/$defs/id" },
          "strict" => { "$ref" => "#/$defs/strict" },
          "execution_profile" => { "$ref" => "#/$defs/execution_profile" },
          "diagnostics" => { "$ref" => "#/$defs/diagnostics" },
          "include" => { "$ref" => "#/$defs/include" },
          "views" => {
            "type" => "array",
            "items" => { "$ref" => "#/$defs/view" },
          },
          "layouts" => {
            "type" => "array",
            "items" => { "$ref" => "#/$defs/layout" },
          },
          "profiles" => {
            "type" => "array",
            "items" => { "$ref" => "#/$defs/profile" },
          },
          "parameters" => {
            "type" => "array",
            "items" => { "$ref" => "#/$defs/parameter" },
          },
          "transforms" => {
            "type" => "array",
            "items" => { "$ref" => "#/$defs/transform" },
          },
          "projections" => {
            "type" => "array",
            "items" => { "$ref" => "#/$defs/projection" },
          },
          "site" => { "$ref" => "#/$defs/site" },
          "variants" => { "$ref" => "#/$defs/variant" },
        }.merge(extra)
      end

      def common_root_defs(extra = {})
        {
          "strict" => strict_def,
          "execution_profile" => execution_profile_def,
          "diagnostics" => diagnostics_def,
          "include" => include_def,
          "view" => view_def,
          "layout" => layout_def,
          "profile" => profile_def,
          "redirect" => redirect_def,
          "site" => site_def,
          "variant" => variant_def,
          "parameter" => parameter_def,
          "transform" => transform_def,
          "projection" => projection_def,
        }.merge(extra)
      end

      # --- schemas ---------------------------------------------------------

      def data_source_schema
        {
          "$schema" => SCHEMA_DRAFT,
          "$id" => "#{BASE_ID}/data-source.schema.json",
          "title" => "Metanorma collection data source definition (input.yml)",
          "description" => "The static data declaration. Every entry is a data source — a model; documents are " \
                           "models too. Paths are relative to the config file. No YAML anchors/aliases/merge keys.",
          "type" => "object",
          "required" => ["schema_version", "id", "data_sources"],
          "additionalProperties" => false,
          "properties" => root_properties(
            "source_root" => {
              "type" => "string",
              "minLength" => 1,
              "description" => "Base directory the data-source locations (file:/root:) resolve against — " \
                               "absolute or relative to the config file; defaults to the config file's directory.",
            },
            "data_sources" => {
              "type" => "array",
              "minItems" => 1,
              "items" => { "$ref" => "#/$defs/data_source" },
            },
          ),
          "$defs" => common_root_defs(
            "data_source" => data_source_def,
            "kind_ref" => kind_ref_def,
            "id" => id_def,
          ),
        }
      end

      def process_schema
        {
          "$schema" => SCHEMA_DRAFT,
          "$id" => "#{BASE_ID}/processes.schema.json",
          "title" => "Metanorma collection workflow — processes (processes.yml)",
          "description" => "The workflow over the normalized graph: the model graph (`models:` — the targets the " \
                           "workflow produces, each with its kind; the data-source models are declared in input.yml: " \
                           "id = target name, kind + location), the process steps (Graph Process interface: id, " \
                           "processor, method, input, args, output), reusable components and expansions.",
          "type" => "object",
          "required" => ["schema_version", "id"],
          "additionalProperties" => false,
          "properties" => root_properties(
            "models" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/model_node" },
            },
            "processes" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/process" },
            },
            "components" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/component" },
            },
            "expansions" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/expansion" },
            },
          ),
          "$defs" => common_root_defs(
            "model_node" => model_node_def,
            "process" => process_def,
            "component" => component_def,
            "expansion" => expansion_def,
            "port_declaration" => port_declaration_def,
            "kind_ref" => kind_ref_def,
            "processor_name" => processor_name_def,
            "method_name" => method_name_def,
            "input_map" => input_map_def,
            "target_ref" => target_ref_def,
            "id" => id_def,
          ),
        }
      end

      def output_schema
        {
          "$schema" => SCHEMA_DRAFT,
          "$id" => "#{BASE_ID}/output.schema.json",
          "title" => "Metanorma collection output definition (output.yml)",
          "description" => "The artifact definitions over the graph: each output is a process instance over a " \
                           "graph processor method — a processor + method, the method's declared input ports bound " \
                           "to targets, and the method's args (the files.write engine: model port → destination arg).",
          "type" => "object",
          "required" => ["schema_version", "id"],
          "additionalProperties" => false,
          "properties" => root_properties(
            "outputs" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/output" },
            },
          ),
          "$defs" => common_root_defs(
            "output" => output_def,
            "id" => id_def,
            "processor_name" => processor_name_def,
            "method_name" => method_name_def,
            "input_map" => input_map_def,
            "target_ref" => target_ref_def,
          ),
        }
      end

      # the composed build spec (#15): one config file may declare any of
      # sources, components, expansions, models, processes and outputs
      def config_schema
        {
          "$schema" => SCHEMA_DRAFT,
          "$id" => "#{BASE_ID}/config.schema.json",
          "title" => "Metanorma collection composed build specification",
          "description" => "One schema-versioned configuration model composed with include: sources (data_sources), " \
                           "components, expansions, models, processes, outputs and the strict diagnostic policy. " \
                           "Composes with include (maps merge, lists append).",
          "type" => "object",
          "required" => ["schema_version", "id"],
          "additionalProperties" => false,
          "properties" => root_properties(
            "source_root" => {
              "type" => "string",
              "minLength" => 1,
            },
            "data_sources" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/data_source" },
            },
            "models" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/model_node" },
            },
            "processes" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/process" },
            },
            "components" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/component" },
            },
            "expansions" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/expansion" },
            },
            "outputs" => {
              "type" => "array",
              "items" => { "$ref" => "#/$defs/output" },
            },
          ),
          "$defs" => common_root_defs(
            "data_source" => data_source_def,
            "model_node" => model_node_def,
            "process" => process_def,
            "output" => output_def,
            "component" => component_def,
            "expansion" => expansion_def,
            "port_declaration" => port_declaration_def,
            "kind_ref" => kind_ref_def,
            "processor_name" => processor_name_def,
            "method_name" => method_name_def,
            "input_map" => input_map_def,
            "target_ref" => target_ref_def,
            "id" => id_def,
          ),
        }
      end
    end
  end
end
