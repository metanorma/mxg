# Metanorma next-graph — specification

Status: 2026-12-23. This is the normative spec for the next-generation
Metanorma collection configuration. It has three parts:

1. **Data source definition** (`input.yml`) — the static data declaration.
2. **Workflow and output definition** (`processes.yml`, `output.yml`) — the
   workflow (models, processes) and the artifact definitions
   (views, layouts, profiles, site, outputs).
3. **Graph projection artifact layout** — the on-disk projection of the graph
   and the artifacts written by the workflow.

Machine-readable schemas: `schemas/data-source.schema.json`,
`schemas/processes.schema.json`, `schemas/output.schema.json` (the legacy
hand-maintained set) and `generated/schema/json/{data-source,processes,output,config}.schema.json`
generated from the LML SSOT (`LmlSchemaGenerator`, #33) together with the
LML model definitions (`generated/schema/lml/`), Ruby bindings
(`generated/bindings/ruby/`) and the version manifest
(`generated/schema/manifest.json`). The design record and rationale are in
`README.md`; the model-kind catalogue is `models.yml`. This spec supersedes
earlier collection-design iterations — nothing from them is normative.

Samples (acceptance corpora) — directories in
[metanorma/mxg-pilot-data](https://github.com/metanorma/mxg-pilot-data),
cloned beside this repository (`../mxg-pilot-data/<sample>/`; run a sample
with `bundle exec mxg ../mxg-pilot-data/<sample>/input.yml`):

| sample | directory | what it exercises |
|---|---|---|
| SI Brochure suite | `1-site-manifest/` | flat 68-document data declaration |
| SI Brochure (en) | `2-bipm-si-brochure/` | source file → ceradoc document model → Metanorma HTML |
| SI Brochure (en) include layer | `2-bipm-si-brochure-includes/` | the 13 includes as sources; edoxen → Liquid → ceradoc → bipm document model → Metanorma HTML |
| ISO 10303 SMOL sample | `3-suma-iso-10303/` | nested part descriptors with Relaton records (`relaton:bibdata@1`); `express:schema-manifest@1`, `attach_to`; the collection site + complete-edition PDF through the document-collection pipeline |
| ISO 10303 SMOL all parts | `3-suma-iso-10303-smol-all/` | ten part descriptors (41–47, 49, 50, 51) and schema sets; collection site, PDF and `smol-expectations.yaml` delivery gate |
| ISO 10303 SRL | `3-suma-iso-10303-srl/` | 43 part descriptors from `collection-resources.yml`, schema sets/documents; collection site, complete-edition PDF and `srl-expectations.yaml` delivery gate |
| ISO 10303-2 STEP Vocabulary | `5-iso-10303-2/` | glossarist concept roots, YAML data sources, generic Liquid |
| PDFA site | `4-pdfa-site/` (`NEEDS.md`, `DESIGN.md`) | views, layouts, profiles, outputs, site, aliases |
| IHO S-4 | `6-iho-s4/` | two-level collection: S-4 → Parts A/B/C → individually numbered loose-leaf documents; every level's record is a Relaton `relaton:bibdata@1` data source; one `part` component expanded over the parts; the SPA site and the complete-edition PDF through the document-collection pipeline (`s4-views.yaml`) |

---

## Terminology and the document-graph pipeline

This repository is one layer of the Metanorma document-graph pipeline. The
terms used in this specification are:

- **Authoring syntax** — users author Metanorma document graphs in Selagraph,
  AsciiDoc, Markdown, LaTeX, RST, and other syntaxes Ceradoc supports.
- **Ceradoc** — the multi-syntax processor: it parses the chosen syntax into
  the canonical document model, including the **Metanorma flavor document
  profile** (the document scheme that determines what a Metanorma document
  can and cannot contain). The document profile belongs to the
  Selagraph/Ceradoc layer and is used within Metanorma; MXG does not parse
  Selagraph `profile` blocks and never parses document-profile syntax itself.
- **Metanorma / MXG** — Metanorma is the publishing document/model/graph
  toolchain; MXG consumes the parsed model and document profile and projects
  them into artifacts (sites, PDFs, bindings, interchange formats).
- **LutaML** (`lutaml` / `lutaml-rs`) — the data-model library used to
  declare and serialize the models. It does not own or parse Selagraph
  document-profile syntax.

Two MXG terms are deliberately distinct from the document profile:

- **Config document kind** — the shape of an MXG configuration file:
  `data-source` (`input.yml`), `processes` (`processes.yml`), `output`
  (`output.yml`) or `config` (a composed configuration), chosen from the
  file's declared sections (see Part 2.2).
- **Build profile reference** — `NextGraph::Config::Profile`, a reference to
  a profile in the composed build spec with kind `site`, `theme`, `pdf` or
  `document` (a document-layout build profile). It is not the Metanorma
  flavor document profile.

---

# Part 1 — Data source definition (`input.yml`)

## 1.1 Shape

```yaml
schema_version: "1"
id: si-brochure

namespaces:                      # optional — user namespace bindings
  iho: ./data/

roles: roles.yml                 # optional — text-role → model resolution table

data_sources:
  - {id: si-brochure-fr, file: sources/si-brochure/3.01/si-brochure-fr.adoc}
  - {id: si-brochure-en, file: sources/si-brochure/3.01/si-brochure-en.adoc}
  - {id: si-brochure-resolutions, root: sources/bipm-resolutions/resolutions, kind: edoxen:decision-collection@1}
```

Schema: `schemas/data-source.schema.json`.

## 1.2 Top-level keys

| key | type | meaning |
|---|---|---|
| `schema_version` | `"1"` | version of this config schema |
| `id` | id | collection / descriptor identity |
| `source_root` | path | base directory the data-source locations (`file:` / `root:`) resolve against — absolute or relative to the config file; default: the config file's directory |
| `data_sources` | list of data source | the data declaration (required) |
| `namespaces` | map prefix → base path | user namespace bindings for custom LML schemas (`acme: ./` → `acme:requirement@1` resolves to `<base>v1/requirement.lml`) |
| `roles` | path | text-role → model resolution table (demo `roles.yml`: role name → `schema` + `fields`) |

`source_root` is relative to the config file (or absolute, `~` expands);
data-source locations (`file:` / `root:`) and `roles` are relative to the
config file when no `source_root` is declared, `source_root` when it is. A
location that exists under none of those resolves against the declaring
config file's own directory (a file beside a nested descriptor), then the
sample directory.

## 1.3 A data source

Every entry is a data source — a model. Documents are models too.

| key | required | meaning |
|---|---|---|
| `id` | yes | in-graph identity; unique across the whole collection |
| `file` | one of `file` / `root` | a single source file |
| `root` | one of `file` / `root` | a directory of same-schema files |
| `kind` | when the source cannot self-declare | a kind reference (see §1.4) |
| `attach_to` | no | the clause anchor the model attaches to |
| `attributes` | no | config-declared attributes (`role`, `category`, …) |
| `aliases` | no | citation aliases for cross-document resolution (e.g. `ISO 32000-2`) |

- Exactly one of `file` / `root`.
- `kind` is stated on the entry when the source does not declare it — a
  directory, a header-less format, or a file whose header carries metadata
  but no kind (the SI Brochure adoc: `kind: file:metanorma+adoc` on the
  entry). A source may self-declare instead: a model data file carries
  `$kind: modspec:suite@1`; an LML instance carries its type
  (`instance X < Type { … }`). When both the config and the file state a kind
  they must agree; a contradiction is a typed error.
- A source that neither declares nor is declared is a typed error. Nothing is
  inferred from a filename.
- Config never restates metadata (`docnumber`, titles, language … live in the
  document header).
- No `position` in data sources — ordering is handled on the output side.
- **No YAML anchors / aliases / merge keys.**

## 1.4 Kind references — the model type system

`kind` is the model type of the graph node — what the node is. Once read
into the graph, every source is a model of a type (think file-model types,
MIME-like: a processor ingests only the types its input port declares). A
kind reference has the form:

```
{family}:{type}
{family}:{type}+{syntax}          # file models
{family}:{type}@{version}         # model families: schema version
```

- `family` names the type vocabulary: **`file`** for **file models** (data
  read into the graph as a file), or a model family — `metanorma`, `edoxen`,
  `glossarist`, `express`, `datastruct`, `lml`, `uml`, `xsd`, … — for graph
  models.
- `type` is what the thing is (`document`, `decision-collection`,
  `managed-concept`, `liquid`, `metanorma`, `yaml`, …).
- `+syntax` (file models only) is the base syntax/format the file is
  written in — MIME structured-suffix style (`application/ld+json`):
  `file:liquid+adoc` = a Liquid template over the AsciiDoc syntax;
  `file:metanorma+xml` = a Metanorma document in XML syntax.
- `@version` (model families) pins the model schema; the version token is
  opaque: an integer major (`@1`), a date (`@20161101`), or `major.minor`
  (`@1.0`).

A kind reference is also a **URL** (`https://…`) or a **path** (`./x.lml`)
to a user-defined LML model; a user namespace prefix expands
`acme:requirement@1` via `namespaces`.

### The `file:` family — file models

The syntax-level file types (read into the graph as file models):

| kind | mime | file model |
|---|---|---|
| `file:adoc` | `text/asciidoc` | AsciiDoc source file |
| `file:md` | `text/markdown` | Markdown file |
| `file:yaml` | `application/yaml` | YAML data file |
| `file:json` | `application/json` | JSON data file |
| `file:lml` | `application/vnd.metanorma.lml` | LutaML model (definitions) or instance file |
| `file:xml` | `application/xml` | plain XML file |
| `file:html` | `text/html` | plain HTML file |
| `file:csv` | `text/csv` | CSV table |
| `file:xsd` | `application/xml` | XML Schema file |
| `file:exp` | `application/vnd.metanorma.express` | EXPRESS schema source file |
| `file:xmi` | `application/vnd.omg.xmi+xml` | Enterprise Architect XMI export |
| `file:qea` | `application/vnd.enterprise-architect.qea` | Enterprise Architect QEA file |
| `file:gml` | `application/gml+xml` | GML dictionary file |
| `file:svg` | `image/svg+xml` | SVG image file |
| `file:png` | `image/png` | PNG image file |

The composed file types (`{type}+{syntax}` — the type over the syntax):

| kind | mime | file model |
|---|---|---|
| `file:metanorma+adoc` | `text/vnd.metanorma.asciidoc` | Metanorma document source (.adoc with its include:: tree) |
| `file:metanorma+xml` | `application/vnd.metanorma+xml` | Metanorma XML |
| `file:metanorma+html` | `text/vnd.metanorma.html` | Metanorma HTML |
| `file:liquid+adoc` | `text/vnd.metanorma.liquid+asciidoc` | Liquid template that generates AsciiDoc |
| `file:liquid+md` | `text/vnd.metanorma.liquid+markdown` | Liquid template that generates Markdown |
| `file:liquid+json` | `application/vnd.metanorma.liquid+json` | Liquid template that generates JSON |
| `file:liquid+yaml` | `application/vnd.metanorma.liquid+yaml` | Liquid template that generates YAML |

`models.yml` carries the `mime` field: the media type of each `file:` kind
— the IANA type where one is registered (`text/asciidoc`, `application/yaml`,
`application/gml+xml`, `image/svg+xml`, …), the `vnd.metanorma.*` vendor
type where the file is Metanorma's own (`application/vnd.metanorma+xml`,
`text/vnd.metanorma.asciidoc`, `text/vnd.metanorma.liquid+asciidoc`, …).

`A+B` is one type — there is no per-combination kind: the atoms are
orthogonal and composed with `+`. The composed type is declared at the
source file declaration in `input.yml`:

```yaml
- {id: annex-1-en-template, file: annex-1-en-body.adoc.liquid, kind: file:liquid+adoc}
```

### The model families

Graph models keep a model family with its schema version — `ceradoc:document@1`
(the ceradoc document model: what `ceradoc.parse` / `ceradoc.incorporate`
produce), `metanorma:document@1` (the Metanorma/standoc document model),
`standoc:bipm-standard-document@1`, `metanorma:collection@1`,
`edoxen:decision-collection@1`,
`glossarist:managed-concept@3`, `express:schema@1`, `uml:model@2`,
`xsd:schema@1.1`, … (see `models.yml`).

**A processor ingests only the types its input port declares**: a model
whose type does not match a port's accepted types cannot be ingested — a
validation error.

`kind` is what something is. Every reference spells the key `kind:`; there
is no separate `schema` key.

### Adhoc LML node families (#45)

A user-defined node family is declared as content, not engine code: a
declaration (`NextGraph::AdhocLml::Declaration`) loaded from YAML/JSON or an
LML model source (`models X { class Y { attribute … } }`,
`Declaration.from_lml`) with:

- `kind` — the kind reference `namespace:type@version`;
- `governance` — `authority` (who mints the kind), `maintainer`, `license` and
  `source`;
- `fields` — typed fields (`string | integer | float | boolean | date |
  date_time | time`), `required`, `collection`, `default`, allowed `values`
  and `xml_role` (`element | attribute`), plus optional `xml_namespace` /
  `xml_prefix`.

Governance validation rejects reserved built-in namespaces, requires the
prefix in `namespaces:` when bindings are given, requires an authority, and
enforces versioning: an existing version is immutable (conflict), versions may
not regress, and breaking changes (removed or changed fields, new required
fields) require a new major version. Registration compiles the declaration to
a `Lutaml::Model::Serializable` class with key_value and XML mappings
(JSON/YAML/XML/key_value serialization) and registers a `NodeFamily` via the
`NodeFamilies.register` extension point. Registered adhoc kinds are accepted
by `GraphValidator` next to `models.yml` kinds; a `GraphKinds` catalogue can
carry them through `Registry#apply_to_catalogue`.

## 1.5 Nested descriptors

A data source whose `file:` is a `input.yml` is a **nested descriptor** —
it declares itself with `kind: metanorma:collection@1`:

```yaml
data_sources:
  - {id: iso-10303-41, file: documents/iso-10303-41/input.yml, kind: metanorma:collection@1}
  - {id: activity, file: documents/activity/input.yml, kind: metanorma:collection@1}
```

- The descriptor node is a collection node (`metanorma:collection@1`) in the
  graph; its own `data_sources` are its children.
- Identifiers of a nested descriptor's data sources are **qualified** by the
  descriptor path: `<descriptor-id>/<child-id>` (e.g.
  `pdf-reference/pdf-reference`, `iso-10303-41/document`). The same id may
  therefore repeat in different subtrees.
- A nested descriptor is a `input.yml` in the same schema — the grammar is
  recursive. Its `data_sources` are read the same way; a data source that
  lives beside the descriptor (its Relaton record) resolves against the
  descriptor's directory even when the descriptor declares a `source_root`
  for its documents.
- A collection level's bibliographic record is a data source of its
  descriptor like any other model: a Relaton `relaton:bibdata@1` YAML
  record (`title`, `type`, `docidentifier`, `edition`, `date`, `language`,
  `copyright`) — `s4-bibdata` for the root S-4, `part-a/bibdata` for Part A.
  There is no manifest and no order attribute in the data: ordering is
  handled on the output side.

## 1.6 What each sample declares

The sample directories live in `metanorma/mxg-pilot-data` (see the samples
table above).

| sample | kinds tracked |
|---|---|
| `1-site-manifest` | 68 × `metanorma:document@1` (self-declared adoc headers) |
| `2-bipm-si-brochure` | `file:metanorma+adoc` (si-brochure-en) |
| `3-suma-iso-10303` | nested descriptors (`metanorma:collection@1`) — per part `document` (`file:metanorma+adoc`), `schemas` (`express:schema-manifest@1`, `attach_to: _schemas`) and `bibdata` (`relaton:bibdata@1`); the collection record `smol-bibdata` and the rendering configuration `smol-views` (`file:yaml`) at the root |
| `3-suma-iso-10303-smol-all` | same collection descriptor shape across ten parts (41–47, 49, 50, 51); `smol.bibdata`, `smol-views`, schema-document template |
| `3-suma-iso-10303-srl` | same collection descriptor shape across the 43 SRL parts of `collection-resources.yml`; `srl.bibdata`, `srl-views`, schema-document template |
| `5-iso-10303-2` | document; glossarist concept root (`glossarist:managed-concept@3`); YAML data (`file:yaml`); Liquid templates |
| `4-pdfa-site` | nested descriptors `pdfa-documents` (`attributes: {role: members}`), `pdf-reference` (`attributes: {role: spine}`, `aliases: [ISO 32000-2]`) |
| `6-iho-s4` | two-level nested descriptors (`metanorma:collection@1` root → part descriptors → `file:metanorma+adoc` leaves, ids `part-a/a-100`); every level's bibliographic record is a Relaton model data source — `s4-bibdata` at the root, `part-x/bibdata` in each part (`relaton:bibdata@1`) |

---

# Part 2 — Workflow (`processes.yml`) and output (`output.yml`)

## 2.1 The three layers

1. **Data declaration** (static) — `input.yml` (§1) and the `models:` model
   graph of `processes.yml`. It makes data available with proper metadata in the
   graph; it builds nothing.
2. **Artifact definition** — an `outputs:` entry: what is created as output —
   a process instance over a graph processor method (`files.write`: a model
   port, a `destination` arg).
3. **Workflow** — the process from graph to artifact: a series of **steps**,
   each taking `input`, `args`, producing `output`, using a **processor**.

The workflow is resolved like rake/make — but model-kind aware. A **target**
is the name of a graph node: a data-source model declared in `input.yml`
(id, kind and location `file:`|`root:`) or a target a step produces —
declared in `models:` with its kind and named by the step's `output`. Every
input a step names must already be a target: declared in `input.yml` (a
source file declares its kind and location there) or produced by another
step. From an artifact definition, walk back to the target it requires, find
the step whose `output` is that target, then the targets its input ports
require — back to the data declarations (the build path) — then run the
path forward. The resolution is a `GraphDag` — the target nodes in
dependency order, each with the process that produces it and the target
names it requires; `plan` prints it without execution; `build` runs it
through the `GraphExecutor`, which keeps every built target in the
`GraphStore` (target id → built `GraphModel`).

## 2.2 The two files

`processes.yml` — the workflow:

```yaml
schema_version: "1"
id: si-brochure-processes

models:      [ … ]   # the model graph: the produced targets, each with its kind
processes:   [ … ]   # workflow steps (Graph Process interface)
```

`output.yml` — the output definition:

```yaml
schema_version: "1"
id: si-brochure-output

outputs:     [ … ]   # artifact definitions — process instances over files.write
```

Schemas: `schemas/processes.schema.json`, `schemas/output.schema.json`.
Cross-file input refs are **target names** — a model node id: a data source
declared in `input.yml` or a target a step's `output` names (declared in
`models:`) — resolved against the model graph.

Config validation runs two additive layers over every loaded file (roots,
`include:` targets and nested descriptors):

- `GraphConfigSchema` — the legacy structural check (`mxg:config/*`: unknown
  keys, missing required keys, wrong value kinds, unsupported
  `schema_version`, include/redirect/port shapes), positioned by YAML line.
- the generated LML JSON Schema (`LmlSchemaValidator`) and the
  `schema_version` compatibility policy (`LmlSchemaVersionPolicy`) —
  `mxg:schema/*` diagnostics (`missing-key`, `unknown-key`, `invalid-type`,
  `const`, `pattern`, `min-length`, `max-length`, `min-items`, `max-items`,
  `one-of`, `any-of`, `enum`), carrying the JSON pointer and the YAML origin
  line, never duplicating a legacy diagnostic already reported at the same
  position. The policy is `exact` match on the document's
  `supported_versions` with `compatibility: exact` and `migration: none`;
  an incompatible or missing `schema_version` emits
  `mxg:schema/unsupported-version` / `mxg:schema/missing-version` with the
  document, the supplied and supported versions, the compatibility and
  migration policy, the YAML line and the origin section/id.

The **config document kind** (`data-source`, `processes`, `output`,
`config`) is chosen from the file's declared sections. (This names the shape
of an MXG config file; it is not the Metanorma flavor document profile — see
"Terminology and the document-graph pipeline" above.) Both `script/generate_lml_schema.rb
--check` (LML, JSON Schema, Ruby bindings and manifest) and
`script/generate_ts_bindings.rb --check` (the TypeScript bindings derived
from the same JSON Schemas) are CI cleanliness gates.

### 2.2.1 Execution profiles, diagnostics and sinks (#121)

Root config keys `execution_profile:` (name) and `diagnostics:` (policy
overrides) select diagnostics behavior. `ExecutionProfile` is a LutaML model
with `name`, `on_level` (`fatal|error|warning|info` → `abort|fallback|warn|
report|info|ignore`), `on_category` (rule id, category, wildcard or family),
`warnings_as_errors`, `max_errors`, `console` (`full|summary|quiet`),
`structured` (`precono|json|both|none`) and `suppression` (path to a
`metanorma-validation-suppression/1` file). Resolution precedence is CLI
overrides > project config > built-in profile. Built-ins: `release`
(fatal/error abort, warning warn, info report; default), `strict` (warning
also aborts; equivalent to `--strict`), `preview`/`draft` (fatal abort,
recoverable data errors fallback, warning warn, nonzero exit), `editor`/`lsp`
(never abort document diagnostics, console quiet, structured only), and
`quiet` (release actions, console quiet). `max_errors` exceeding the limit
forces an abort while keeping every diagnostic in the evaluation.

Diagnostic taxonomy categories are `data.*`, `parse.*`, `presentation.*`,
`validate.*` and `internal.*`; flavor rule codes map to
`validate.<flavor_code>`. Severity scale: 0 fatal (abort), 1 error (release
abort, preview fallback, editor report), 2 warning (strict escalates), 3
info. Suppression applies before policy; suppressed diagnostics stay in the
evaluation/payload with policy `suppressed` and an audit entry (rule,
action, reason, original policy/severity).

Source preflight emits typed diagnostics for `data.missing_asset`,
`data.missing_include`, `data.missing_anchor`/`data.broken_xref`,
`data.svg_repaired` (deterministic repaired copy under
`build/diagnostics/repaired_svg/`), `data.invalid_svg`,
`data.invalid_yaml`/`data.invalid_json`/`data.invalid_lml`. Release/strict
abort before artifacts; preview/editor compile sanitized working copies with
visible placeholders/markers (`build/diagnostics/placeholders/`), never raw
stack traces.

Structured sinks: `Diagnostic#to_json` via the LutaML `DiagnosticReport` in
`build/diagnostics.json` and Precono JSONL events in
`build/diagnostics.precono.jsonl` (explicit `--diagnostics-json FILE` /
`--diagnostics-precono FILE` paths). Console defaults to a per-level/rule-id
summary; `full` prints detail, `quiet` suppresses it. Exit codes: 0 no
abort; 1 diagnostic abort/fallback; 2 CLI/config usage; 3 internal error.

## 2.3 `models:` — the model graph (produced targets and kinds)

The model graph declares the targets the workflow produces, each with its
kind. The data-source models — the graph roots — are declared in `input.yml`
only: `id` is the target name, `kind` the model kind, `file:`/`root:` the
location. A node may nest children:

```yaml
models:
  - {id: si-brochure-en-document, kind: ceradoc:document@1}
  - {id: si-brochure-en-html, kind: file:metanorma+html}
```

- Node: `id` (the target name a step's `output` names), `kind`,
  `attributes`, `aliases`, `children`.
- `kind` is what the target is — the model kind. This is what makes the
  graph model-kind aware (make/rake have targets and requires, but no input
  kind, output kind, or produced-target kind); `validate` checks it against
  the processor method's output port (produced targets) and against
  input-port kinds (edges).
- `attributes` carries the config-declared attributes (`role: spine`, …) used
  by views.
- `aliases` carries citation aliases (`ISO 32000-2`).
- A model must already be declared: in `input.yml` (a source file: kind +
  location) or another target (a step's `output`).

## 2.4 The graph first — ceradoc and its includes

The data source model node (`file:metanorma+adoc`) is built from the
file before any workflow step runs: ceradoc parses the adoc and resolves its
`include::` directives, so the node is the whole source file with the include
tree spliced in — its sections, blocks, bibliography, and its native
`needs`/`provides` read out of the content.

`si-brochure-en.adoc`: 13 direct `include::` directives over 62 files
(`sections-en/00-abstract.adoc` … `99-bibliography.adoc`;
`sib-a1-en-body.adoc` `leveloffset=+1` → 45 `sections-a1-en/*` files;
`a2-important-units.adoc`; `a3-photochemical.adoc`; `sib-a4-en-body.adoc`
`leveloffset=+1` → 3 `sections-a4-en/*` files; `a5-sigles.adoc`). After
include resolution: 260 sections, 22 tables, 1 image, 115 bibliography
entries, 36 footnotes, 252 cross-references, 1657 stem elements. `needs`:
148 unique anchor targets (609 references) and 4 bibliography ids;
`provides`: 270 anchors. The 103 anchor needs with no provide in the
document are citations to CGPM/CIPM decisions (`CR2018-1`, `CGPM_MET_26`,
`PV57_5`, …) — the Edoxen DecisionCollection annex content is what
supplies them.

The workflow starts from this graph: each step's `input` ref names a
target, never a file path.

## 2.5 `processes:` — workflow steps (Graph Process interface)

```yaml
processes:
  - id: si-brochure-en-parse
    processor: ceradoc
    method: parse
    input:
      source: si-brochure-en
    output: si-brochure-en-document

  - id: si-brochure-en-compile
    processor: metanorma
    method: html
    input:
      document: si-brochure-en-document
    output: si-brochure-en-html
```

A step declares `id`, `processor`, `method`, `input`, `output`, and
optionally `args` — and nothing else: `needs` and `provides` are native
attributes of the graph node, not declared (§2.5.3). **A step is a step and
an output is an output**: `id` is the step's own identity; `output` names
the target the step produces.

- `id` — the step id: unique among the steps; a target name refers to a
  model and the two never collide.
- `processor` — the processor name (`metanorma`, `ceradoc`, `lutaml`,
  `openapi`, …) — the tool.
- `method` — the method called on that processor (`html`, `parse`, …).
- `input` — map port → target name: the target the port requires — a
  data-source model from `input.yml`, or a target a step produces (its
  `output`). A list is an array of target names (e.g. `includes:`). The
  port's kind is the method's declaration; the step does not repeat it.
- `output` — the target name the step produces (rake/make-style: a target is
  the name of the thing being built) — not the step id. Its kind is the
  method's output port and is declared once in `models:`. A target may be
  composed of several steps (several processes): the steps chain through
  their named outputs, each step with its own id.
- `args` — immutable options, validated by the method's option schema.
  Omitted when empty: no empty maps or lists are encoded.
- Nothing is an input unless it is a target — a data source declared in
  `input.yml` or a step's `output` declared in `models:`.

### 2.5.1 Types come from the processor method

A processor has methods; each method declares its interface — the CWL shape
of a typed process: named **input ports** with the graph kind each accepts,
one **output port** with the graph kind the produced target has, and the
`args` option schema. A step names `processor` + `method`, binds concrete
targets to those ports and names the target its `output` produces, and may
pass `args`. The kind is the method's; the step never restates it.

The processor catalogue `processors.yml` declares every processor and its
methods: each method's input ports with their kinds, its output port with
its kind, and its `args` option schema.

Every processor has its processor class (`CeradocProcessor`,
`LiquidProcessor`, `MetanormaProcessor`, `FilesProcessor`, …) and every
method its process action class (`CeradocParse`, `CeradocIncorporate`,
`LiquidRender`, `MetanormaHtml`, `FilesWrite`, …) — one class per file.
The processor class lists its action classes; `validate` requires an action
class for every process instance (a step or an output). The `GraphExecutor`
runs the action: it passes the process instance, its resolved
`GraphPortValues` and the `GraphWorkspace`; `#call` returns the produced
`GraphModel`, which the executor keeps in the `GraphStore` under the
target's name.

`validate` / `plan` type-check every edge before anything runs: a target
whose kind in `models:` differs from the method's output kind, an input
target whose kind differs from the input-port kind, an unknown port, an
unknown kind, an unknown target, or a cycle is a typed error. The kind is
declared once — in the processor method — and enforced by the checker.

### 2.5.2 The data declaration types the roots

Input kinds are fixed once, at the data declaration: by the data-source
entry's `kind:` (user declaration — used when the file does not declare its
kind), or by the file's own declaration read from its content (`$kind:`,
an LML `instance … < Type`), with user namespaces for custom LML schemas.
From these roots every workflow edge is type-checked.

### 2.5.3 `needs` and `provides` are native attributes of the graph node

Every graph node — input or output — carries the native attributes `needs`
(`metanorma:needs@1`, what it references) and `provides`
(`metanorma:provides@1`, what it anchors), alongside `id`, `kind`,
`content`, `attributes`, `children`, `attach_to`, `provenance`: they are
declared on the graph object interface and answered by every node.

The values are what the node's own content declares: an adoc section's
anchors are its `provides` (a heading's `[[id]]` → clause anchor), its
cross-references are its `needs` (`<<anchor>>` → anchor-ref,
`<<bib,clause=123>>` → bib-ref, …) — the count and the targets are read out
of the document. The workflow step never declares them: a step declares only
`input`, `args`, `output`.

A need with no matching provide is a missing cross-reference in the artifact
— an unresolved diagnostic, never silently dropped.

A container node's provides are the union of its children's provides (a
document-set exposes the anchors its documents provide). In the needs ×
provides join the most specific provider wins: when a container and its
child both provide the same anchor, the need resolves to the child; a
provider that is another matched provider's descendant takes the match.
Renderings (`metanorma:html-set@1` children) do not copy needs/provides —
the document model owns them.

Because every node answers both attributes, **any node can be interrogated**:
ask it what it needs and what it provides. That is the uniform debugging
surface across node kinds — an unresolved need names the missing target, a
provide names the anchor it exposes, and walking the needs × provides join
tells you exactly where a reference breaks in the artifact.

## 2.6 `outputs:` — artifact definitions

```yaml
outputs:
  - id: si-brochure-en-html
    processor: files
    method: write
    input:
      model: si-brochure-en-html   # the port the files.write engine declares
    args:
      destination: si-brochure-en
```

An output is a **process instance** over a graph processor method — the
same Processor interface as a workflow step: `id` (the artifact id),
`processor`, `method`, `input` (map of the method's declared input ports →
target names), `args` (the method's declared args).

The `files` processor is the output engine: its `write` method declares the
`model` input port (the `file:` kinds), the `artifact` output port and the
`destination` arg. `validate` checks an output exactly like a step: the
processor and method exist, every declared input port is bound to a target
whose kind the port ingests, and every arg is declared by the method's args
schema.

## 2.7 Cross-document resolution

- A citation naming a document by its `aliases` (e.g. `ISO 32000-2`) resolves
  to that document across the collection.
- Bibliography entries matching another collection document resolve to it.
- Needs × provides join across the normalized graph; unresolved needs are
  diagnostics.

## 2.8 Processing model — typed graph, contracts, link

next-graph is a model-driven graph processing system, not a build system:
the information units are typed models and the contract between processes
is the typed port, not a file path.

- **Information units** — every node is a model of a kind defined in
  `models.yml` (`GraphKinds`); `validate` rejects a kind the registry does
  not define.
- **Process contracts** — a processor method declares named input ports
  (kinds), one output port (kind), and an `args` schema (types, enum
  values, defaults). `ProcessorMethod#resolve_args` fills the declared
  defaults; `validate` checks every given arg against the declared type and
  every edge against the port kinds.
- **Graph** — `GraphResolver#dag` resolves the requested outputs to a
  `GraphDag`; the `GraphExecutor` runs the action classes in dependency
  order and keeps every built model in the `GraphStore`; the
  `GraphModelGraph` is the built graph.
- **Link** — `GraphLinker` joins the model graph's needs against its
  provides: a resolved need is a `ResolvedNeed` (an `InformationNodeNeed` satisfied by
  an `InformationNodeProvide`: need, provide, source node, provider node); an unmatched
  need is a `GraphUnresolvedNeed` diagnostic; the result is a
  `GraphResolution`.
- **Materialize** — outputs are process instances projecting graph models
  to artifacts (`files.write`).

## 2.9 Config composition — deliverables and modules

A config file is a deliverable or a module: its `include:` list (paths
relative to the file) composes other config files — `input.yml`,
`processes.yml`, `output.yml`, or another deliverable file — by unioning
their declarations (data sources, models, processes, outputs) into one
graph. `output1.yml` and `output2.yml` can include the same shared
`input.yml`; a parent deliverable can include another deliverable's config
as a dependency graph and bind its targets. Duplicate ids, include cycles
and missing files are typed `GraphConfigError`s. The command is
`bundle exec mxg CONFIG...` — the former `build.rb` runner.

Referenceable entities: a need and its provide share the same class object
(`MetanormaProcessor::Anchor`, `MetanormaProcessor::BibEntry`, …) and
kind; `InformationNodeNeed` / `InformationNodeProvide` are roles over that
shared `GraphReference`. `GraphLinker` matches a need to a provide of the
same reference class and id.

## 2.10 Components and expansions — parameterized subgraphs

A workflow shared by the members of a collection (its parts, its schema
sets) is written once as a **component** — a parameterized subgraph with
typed input ports, local models, local steps and named output ports — and
instantiated for each member by an **`expansions:`** declaration. The
member descriptors (the nested `input.yml` files, §1.5) decide the members
and their sources; no per-part workflow blocks are repeated.

```yaml
# components/part-pipeline.yml
schema_version: "1"
id: s4-components

components:
  - id: part
    inputs:
      bibdata:   {kind: relaton:bibdata@1, description: the part's own bibliographic record}
      documents: {kind: [file:metanorma+adoc], description: the part's document sources}
    outputs:
      bibdata: $in.bibdata         # expose the bound input itself
      documents: parsed-documents  # a local target
      html: part-html
    models:
      - {id: parsed-documents, kind: metanorma:document-set@1}
      - {id: part-html, kind: metanorma:html-set@1}
    processes:
      - id: parse-documents
        processor: ceradoc
        method: parse-documents
        input: {sources: $in.documents}
        output: parsed-documents
      # …

# processes.yml
include:
  - components/part-pipeline.yml

expansions:
  - id: parts
    component: part
    members: [part-a, part-b, part-c]
    # bind: {port: value} overrides a port explicitly (values may use $expansion. tokens)
```

- **Instance naming** — every local target and step is qualified
  `<expansion-id>/<member>/<local>` (`parts/part-a/parsed-documents`).
- **References inside a component** — `$in.<port>` is the target bound to
  the component input port; `$expansion.<id>.<port>` is every target of an
  expansion output port (an expansion declared earlier); a local target
  name is the local target itself.
- **Member binding by convention** — an unbound input port `<port>` binds
  by id to the member's own child `<member>/<port>` (the nested
  descriptor's data source of that name); when the member has no child of
  that name, the port binds the member's sources of the port's declared
  kind — the single matching target when exactly one matches, the list
  when several do (`documents` → every `file:metanorma+adoc` source of
  the part).
- **Output ports** — an output port names a local target, or `$in.<port>`
  to expose the bound input itself: `$expansion.parts.bibdata` yields
  every member's record, `$expansion.parts.html` every member's HTML set,
  in member order.
- `validate` type-checks every expanded step and edge exactly like a
  written one (the expansion only produces steps and targets).

## 2.11 Collections — the Metanorma document-collection pipeline

A collection is its descriptor tree plus one rendering configuration; the
runner builds the collection graph and drives
`Metanorma::Document::Collection::Pipeline` (metanorma ≥ 3.6.17,
`lib/metanorma/document/collection/`) to render it. The legacy
`Metanorma::Collection` mechanism (`collection.yml`, `metanorma.yml`,
collection compose/attach/render) is removed from this workspace.

- **Structure and records** — the nested descriptors (§1.5) are the
  collection structure; every level's bibliographic record is a Relaton
  model data source (`relaton:bibdata@1`). The descriptor order is the
  structural order; there is no manifest and no order attribute.
- **`metanorma.collection-graph`** (`metanorma:collection-graph@1`) —
  `Metanorma::Document::Collection::Graph` from the root record
  (`bibdata`, optional), the parts' records (`parts`, optional) and each
  part's parsed document set or document (`documents`). When parts are
  declared the spine is `publication` → `edition` → `part` → `section` →
  `clause` joined by ordered `contains` relations; a leaf document is a
  `section` node whose `payload.ref` is the leaf's target id and a part
  with a single document carries the payload itself. With no parts declared
  the collection is flat: an optional `publication` node and one
  `document` node per document in declaration order (a `contains` relation
  with `role: document`), the title and identifiers (`docidentifier`,
  `docidentifierx`, `docnumber`), queryable document attributes (`doctype`,
  `status`, `edition`, `revdate`, …) and identity aliases (declared
  `aliases:` plus the header identifiers) taken from the document header —
  never from position. Clause nodes are emitted only for structural
  sections (not term definitions), with the number from the document's own
  numbering when it has one, bounded ids (the authored anchor or a
  digest of the qualified path) and `metadata.model_id` — the source
  document model element's id, the fragment locator for clause pages
  (including headings without an authored anchor). Declared `aliases:`
  become bibliography provides on the document node. Identity is
  `urn:collection:<collection>[...]`; node ids carry the locale; a data
  source beside a nested descriptor resolves against that descriptor's
  directory.
- **Structured args** — a processor method's `args` declaration may use
  `type: object` with `properties:` (each a declared Argument, and
  `collection: true` allowed); `Config::Argument` and
  `ProcessorMethodArgument` validate the nested schema recursively and a
  malformed structured arg is a typed `validate` error.
- **The rendering configuration** (`file:yaml`, a `RenderingConfiguration`)
  declares `collection` and `edition` (the graph scope), `views` (queries
  by kind, `ancestor_kinds` and `depth` — e.g. a clause/schema-page view
  selects `kind: clause` with `depth: 3`, the top-level clauses of the
  part documents), `layouts` (envelopes: one per route, or grouped by the
  edition root), `profiles` (site and pdf; the site profile's source is the flavor —
  `source: flavor`, `options: {flavor: iho}` resolves the flavor gem's own
  `data/<flavor>/` package, `source: metanorma-taste` resolves the taste
  package; the pdf profile resolves through `ProfileResolver` to its
  `PdfProfile#path`, with the legacy `stylesheet` option as fallback),
  `outputs` (`site_spa`, `site_static`, `complete_edition`) and `site`
  (base URL, start route). Flavor/taste gems are loaded from the profiles
  and from the documents' `:mn-document-class:`, never hardcoded.
- **`metanorma.compile-documents`** — a source whose `include::` tree stays
  inside the document directory (the compile's include jail) compiles as the
  ORIGINAL file: Asciidoctor resolves those includes itself (the production
  `SourceCompiler` path), and compile errors of the original are reported as
  such. Only an include that leaves the directory compiles from the parse
  step's resolved document model serialized beside the outputs, and only
  after the **fidelity gate**: parse → serialize → parse must give the same
  Ceradoc document model; a document failing the gate is a step error
  naming the constructs that changed (dropped/downgraded element classes,
  paths and lines), never a silent compile (ceradoc#727). A flat source
  compiles as it is. Relative assets resolve against the directory of the
  document the compiled file derives from (`source_path`), never the step
  directory; the preprocess step and the serialized compile copy rebase the
  header's file references (`imagesdir`, the LutaML express index) to
  absolute paths. The compiled leaf carries the parsed presentation model
  as its content — the downstream site and PDF steps emit from that
  resolved document model instead of re-reading the presentation XML per
  emission.
- **`metanorma.collection-site`** (`metanorma:site-spa@1` /
  `metanorma:site-static@1`) — `Pipeline.load(configuration:, graph:)` with
  the leaves' typed Metanorma document models as `payloads` (keyed by the
  leaf's target id, `payload_roots` the assets directories); the model is
  the one the compile step carried, else the leaf's presentation XML is
  loaded into its flavor document root. The whole document root is the
  payload for every leaf, and each selected view entry's page content is a
  **fragment payload** of that node inside the model tree (the sectionsplit
  replacement; no rendered-HTML slicing): a clause or section entry is
  located in its nearest payload ancestor's model tree by authored anchor,
  `metadata.model_id`, number or title, rendered with the ancestor's
  document root as context (flavor labels, citation localities), and
  indexed under its route so cross-entry anchors resolve (an entry's root
  takes precedence over the same node nested in another entry). The
  explicit `payload: sections` arg keeps the legacy sections-only slice.
  `build(output: <name>)` renders entry content from the model with the
  flavor's HTML engine, rewrites cross-document links to `route#anchor`,
  resolves model image assets — relative sources from the payload root,
  model-absolute sources (a header `imagesdir` rebased to an absolute
  path) emitted under a content-addressed site path — so both serializers
  emit the referenced image assets, extracts in-document headings for the
  right-hand contents (a fragment page's h1 clause heading included),
  builds the navigation tree from breadcrumbs (`S-4 > Part > Section`) or
  from the structured `nav` arg (groups in priority order, explicit
  `documents:` order and `where:`/`order:` document attributes, each
  document in its highest-priority group with a document's routable
  sections nested under it), and the serializers emit the site bundle
  (`index.html`, `site-bundle.json`, per-route `data/*.json`, runtime
  assets) or the static pages.
- **`metanorma.collection-pdf`** (`file:metanorma+pdf`) — the same pipeline
  with `serializer_options: {stylesheet:, presentation_xmls:, renderer:}`:
  the view and layout decide the routes and each route's leaf documents. A
  per-entry layout (`one-entry-per-route` / `one-entry-per-file`, the flat
  collection's `{slug}.pdf` deliverable) renders each document as its own
  PDF (`MetanormaProcessor::DocumentPdf`: the document's compiled
  presentation XML through the profile's XSL, identical to the document's
  own PDF output). A `single-publication` or `grouped` layout (the
  whole-publication envelope, an opt-in layout) renders
  `MetanormaProcessor::EditionEnvelope`: the leaves composed through the
  Metanorma document model (`Metanorma::<Flavor>::Document::Root`,
  serialized with `to_xml` — no DOM surgery) — the collection's Relaton
  record as the bibdata title/identifier/edition over the leaf's bibdata,
  a preface carrying the table-of-contents placeholder clause the flavor's
  XSL expands, one clause per part/leaf carrying the leaf model's sections
  (a leaf that is itself a part is that clause; flat leaves sit directly
  under the sections), leaf element ids qualified by the leaf entry id on
  the model (targets and semx-ids following), leaf annexes at the
  document-level annex — rendered by mn2pdf through the profile's XSL.
- **`files.write`** writes the site directory (`_site/`, a directory
  model's contents copied entry by entry into the destination) and the PDF.

See `README.md` §"Collections — the Metanorma document-collection
pipeline" for the S-4 and SMOL examples.

---

# Part 3 — Graph projection artifact layout

## 3.1 The work dir

Everything the pipeline hands between stages is a file under the sample's
build directory:

```
<destination-root>/build/
```

`<destination-root>` is the directory containing the config (or `--out-root`).

## 3.2 Layout

```
<destination-root>/
├─ build/
│  ├─ report.json                  the machine-readable build report
│  ├─ lock.json                    the build lock (pin per build)
│  ├─ registry.json                stale-output registry (owned files)
│  ├─ cache/                       content-addressed target cache
│  ├─ lineage/<output>.json        per-artifact lineage records
│  ├─ targets/<target-name>/       per-target work directory
│  ├─ diagnostics.json             Diagnostic#to_json structured report
│  ├─ diagnostics.precono.jsonl    Precono structured events
│  └─ collection/
│     ├─ diagnostics.json          errors, warnings, unresolved needs
│     └─ emissions/<output>.json   emission summary per site/PDF output
├─ _site/                          a site-spa destination
├─ _site-static/                   a site-static destination
└─ build/pdf/                      a pdf destination (or the configured destination)
```

The build report carries: engine (name/version/schema_version), config paths,
strict flag, status, duration_ms, memory_kb, summary (targets, sources,
built, cached, failed, artifacts, files, diagnostic counts), cache stats
(enabled, hits, misses, uncacheable, entries), per-step records (status,
duration_ms, memory_kb, cache_key), artifacts (id/kind/destination/files with
sha256 and checksum), selection (requested targets, selected DAG nodes and
selected outputs with their reasons, omitted targets and outputs with their
reasons), budget (the `GraphBudget` policy, result, violations and per-target
measurements when `--budget FILE` or a `GraphBudget` is given), diagnostic
summary and error. The lineage record per
artifact carries: artifact checksum/files, engine, projection definition
(configuration path + sha256, collection/edition/view/layout/output/profile,
config document hashes), inputs (target/kind/sha256), node_set (collection
graph nodes with id/kind/title/canonical/aliases/variant/payload_ref, or
model-tree nodes), diagnostics summary. The lock file pins engine, config
document hashes, catalogue hashes, resolved packages (git remote/branch/
revision and gem checksums from `Gemfile.lock`), profiles, target cache keys
and artifact checksums.

## 3.3 `graph.json` — the normalized graph

```json
{
  "schema_version": "1",
  "collection": "si-brochure",
  "nodes": [
    {
      "id": "si-brochure-en",
      "kind": "file:metanorma+adoc",
      "attributes": {},
      "attach_to": null,
      "children": ["…"],
      "needs": {"kind": "metanorma:needs@1", "anchors": [], "bib": []},
      "provides": {"kind": "metanorma:provides@1", "clause": []},
      "provenance": {},
      "content": {"artifact": "…"}
    }
  ],
  "edges": [
    {"type": "contains", "from": "si-brochure", "to": "si-brochure-en"},
    {"type": "resolves", "from": "…", "to": "…", "key": "…"}
  ]
}
```

- Node fields: the Graph object interface — `id, kind, content,
  attributes, children, attach_to, needs, provides, provenance`.
- Edge types: `contains`, `spine`, `cites`, `resolves`, `derived-from`,
  `attaches`.
- `content` is a reference (`{artifact: …}`) to the content-addressed body.

## 3.4 Projection files

The collection pipeline's rendering configuration evaluates the graph to
routes, entries and emissions. The emission summary written per site/PDF
output (`build/collection/emissions/<output>.json`) records the output id,
kind, view, layout and the route/entry/address/link table used by the parity
harness; the projection language's OutputModel carries the same records for
projection-defined outputs. `views.json`, `routes.json`, `pages.json`,
`nav.json`, `anchors.json` and `search.json` are the conceptual projections
of the model.

### 3.4.1 Interop projections (#44)

An interop projection maps the projection OutputModel to external
vocabularies through a declarative mapping (`NextGraph::Interop::Definition`,
lutaml-model YAML/JSON): target vocabularies (SKOS, QUDT, OM, ODRL, CITO,
SPECIF and external namespaces), kind mappings (source kind, or
`source_vocabulary` + type, to one or more target RDF types), property
mappings (typed properties with datatype/language tags or IRI objects),
address and alias translation with stem rules, unit mappings (QUDT/OM with
linear factor/offset conversion), locale tag mapping, URN/DOI identifier
minting and vocabulary federation hooks (external identifiers →
`skos:exactMatch` and friends). The evaluator is deterministic: locale and
edition variants sharing an address merge into one resource, resources are
sorted by IRI and triples are deterministically ordered. Outputs are artifact
kinds of the projection language: `interop-jsonld`, `interop-turtle`,
`interop-ntriples` (`InteropModel`), callable through `Interop.evaluate` /
`Interop.map`, `Interop.emitter` / `Interop.emit_artifact` (typed `Emission`
with bytes, checksum, diagnostics and lineage) and the `interop-map` derive
transform. Diagnostics are typed `mxg:interop/*`. Reference fixtures
(`spec/next_graph/fixtures/interop/`) verify the exact JSON-LD, Turtle and
N-Triples output.

### 3.4.2 Amendment-state fold and Records of Updates (#39)

`NextGraph::Projection::AmendmentFold` (`projection/amendment_fold.rb`)
models loose-leaf update units and derives the edition state and Records of
Updates as projection views:

- **Update records** — `UpdateRecord` (`id`, `address`, `title`, `sequence`,
  `effective_date` ISO date, `kind` `amendment|correction|update`,
  `circular_letter` → `CircularLetterCitation` (`identifier`, `title`,
  `date`, `url`, `citation`), `changes` → `UpdateChange` (`address`,
  `action` `insert|replace|remove`, `id`, `kind`, `title`, `content_hash`,
  `attributes`, `variant`), `amends` node references, `edition`, `status`,
  `source_node`). The `update-record` node kind carries these fields in node
  attributes/relations; `Extractor.from_nodes` accepts real `NodeContract` /
  `Projection::Node` nodes.
- **Fold** — `AmendmentFold::Evaluate.call(base:/records:/nodes:, through:,
  edition:)` validates records (sequence, ISO date, circular letter, change
  actions) and reconstructs the edition state at amendment `through` (or all
  records when omitted): inserts add nodes, replaces overlay fields and merge
  attributes/variant while recording the applied amendment, removals drop
  nodes, `amends` attaches the amendment provenance. `StateNode` carries the
  content fields and `AppliedAmendment` list; `AmendmentState` carries the
  folded nodes and applied records with `state_digest` / `matches?` over node
  content (provenance ignored).
- **Derived artifacts** — `ChangePackageDiff.call(from:, to:)` computes
  `ChangePackage` (`NodeDiff` added/removed/modified with `changed_fields`);
  `RecordsOfUpdatesBuilder.call(records:, edition:, identity:, through:,
  per_page:, route_prefix:)` emits `RecordsOfUpdates` (`records`, `pages` →
  `RouPage` with previous/next paths, `pagination` → `RouPagination`) with
  routes derived from node identity (`records-of-updates/<identity>.html`,
  or `records-of-updates/<identity>/<page>.html` when paginated).
  `Artifacts.call` returns state + RoU + change package together.
- **Projection hook** — the derive transform `fold-amendment-state`
  (`through`, `attribute`, `drop_records`, `per_page`, `identity`,
  `route_prefix`) rewrites entries from the folded state, drops update-record
  entries and contributes the OutputModel `amendments` view (`state`,
  `records_of_updates`, `change_package`, `valid`), plus `mxg:amendment/*`
  diagnostics (invalid record/node, duplicate node/sequence, unknown
  amendment, invalid through, target missing, conflict, invalid pagination,
  circular-letter-missing warning). `DerivedViews.build(nodes:,
  amendment: {…})` evaluates the same view from NodeContracts.

### 3.4.3 Locale variants, script/direction and variant routing (#40)

`NextGraph::Projection::LocaleVariants` (`projection/locale_variants.rb`):

- **Locale variants on shared identity** — `LocaleVariant` (`identity`,
  `node_id`, `address`, `title`, `locale`, `language`, `script`, `direction`
  `ltr|rtl|ttb|btt`, `vertical_layout`, `edition`, `prerelease`, `anchor`,
  `profile`); `Extractor.from_nodes` / `Extractor.from_entries` read locale,
  script/direction and anchor from NodeContracts, projection nodes or
  entries. `LocaleParityEvaluator` groups by identity and checks identical
  anchors, anchor collisions across identities, duplicate
  locale/script/direction variants and required trilingual locales
  (`ParityPolicy`), returning `ParityReport` (`ParityGroup`, `valid?`,
  `complete?`, `green?`).
- **Script/direction capabilities** — `RenderCapability` / `RenderCapabilities`
  declare per-profile `vertical_layout`, `bidi`, `semantic_punctuation`,
  `directions` and `scripts`; `CapabilityChecker` checks each variant's
  required capabilities and emits `CapabilityCheck` render descriptors
  (`html_dir` rtl/ltr, `writing_mode` horizontal-tb/vertical-rl/vertical-lr).
- **Variant routing and hreflang** — `RoutingPolicy` (`route_template`,
  `symbolic_route_template`, `hreflang_field` locale/language,
  `include_script`, `x_default`, `latest_segment`, `prerelease_segment`,
  `default_locale`) drives `VariantRouter`: per-variant `VariantRoute` paths
  and hreflang, `HreflangAlternate` lists per identity/edition/prerelease
  (including `x-default`), and `SymbolicRoute` `latest` /
  `latest-prerelease` selectors per locale/script/direction series when
  editions are present. Unknown placeholders, invalid policy fields and
  route collisions are typed diagnostics.
- **Projection hook** — the derive transform `locale-variant-routing`
  (`required_locales`, `require_identical_anchors`, `policy`,
  `capabilities`, `check_parity`, `check_capabilities`, `route_variants`)
  annotates entries with `variant_route`, `hreflang`, `alternates`,
  `html_dir` and `writing_mode` and contributes the OutputModel
  `locale_variants` view (`parity`, `capabilities`, `routing`), plus
  `mxg:locale/*` diagnostics (invalid variant/capability/policy, missing
  render profile, capability direction/bidi/vertical/punctuation/script,
  route collision, anchor mismatch/collision, duplicate variant,
  parity-missing-locale).

Both hooks are registered derive transforms and are opt-in per projection
definition; the OutputModel report carries `amendments` / `locale_variants`
only when present, so existing outputs are unchanged.

### 3.4.4 Revision pinning (#43)

`NextGraph::Projection::RevisionPin` (`projection/revision_pin.rb`,
`projection/revision_identity.rb`) is a lutaml-model value quoting a statement
against a revision: `address`, `edition`, `revision`, `as_of`, `date_type`,
`amendment`, `relation`, `content_hash`, `kind` (`formula` / `vocabulary`)
and the optional typed identities `formula` → `FormulaPinIdentity` and
`vocabulary` → `VocabularyPinIdentity`. Pins round-trip through their
key_value mapping (hash/JSON/YAML).

- **Typed identities** — `FormulaPinIdentity` names the formula address,
  source node, target symbol and the domain vocabulary/version of its
  evaluation contract (`from_formula`). `VocabularyPinIdentity` names the
  vocabulary, version, symbol, Glossarist concept and source
  (`from_tier`). `RevisionPin.for_formula(formula, ...)` and
  `RevisionPin.for_vocabulary(tier, symbol:, ...)` build pins from the real
  `Formula::FormulaNode` / `Formula::VocabularyTier` models and digest the
  formula / symbol declaration (or tier) with `GraphCanonical`.
- **Revix revisions** — `RevixRevision` (`edition`, `revision`,
  `RevisionDate` dates, `RevisionAmendment` amendments with
  `RevisionClassification`, `relation`) maps to and from pins:
  `pin.revix_revision`, `pin.with_revix(revision)`,
  `RevisionPin.from_revix(revision, address:, content_hash:, ...)`.
  `PinnedReference` binds an anchor to a pin (the pin's own address wins,
  else the anchor).
- **Resolution** — `RevisionPinResolver` resolves node pins by address/id
  (edition and content hash) and formula/vocabulary pins by their typed
  identity against `formulas:`, `vocabularies:` and/or `nodes:` carrying the
  payload. Resolution statuses are `resolved`, `unresolved`
  (`mxg:revision/pin-unresolved`), `edition-mismatch`
  (`mxg:revision/pin-edition-mismatch`, covering edition and vocabulary
  version), `identity-mismatch` (`mxg:revision/pin-identity-mismatch`,
  covering source node/target/vocabulary and vocabulary/symbol/concept/source)
  and `stale` (`mxg:revision/pin-stale`, a warning for a changed content
  hash). A `PinnedReference#resolve` delegates to the same resolver.
- **Projection evaluation** — `Projection::Evaluator.new(..., pins:)` accepts
  `RevisionPin`, `PinnedReference` or hash literals (read through the
  lutaml-model mapping); `validate` rejects other values as
  `mxg:projection/invalid-pin`; `evaluate` resolves the valid pins against
  the projection nodes in the `pin` stage, reports the resolver diagnostics,
  attaches the `revision_pin` derived report to matched entries and records
  the pin reports (`pin`, `status`, `node`) in the lineage `pins`.
- **Change stream reporting** — `ChangeStream#pin_report(pin:, nodes:)`
  reports node pins through the impact analyzer and formula/vocabulary pins
  through the shared `RevisionPinResolver`: `current`, `stale`
  (`mxg:change/pin-stale` warning, covering content-hash, edition and
  identity changes) or `unresolved` (`mxg:change/pin-unresolved` error), with
  the events on the resolved node (and its dependencies) restricted to the
  pin's edition.
- **Agent** — `mxg resolve GRAPH TARGET --pin FILE` (and the
  `Agent::ResolveOperation` request `pin`) resolves a revision pin against
  the graph snapshot — including a typed formula/vocabulary pin carried by a
  node payload — and returns the resolved node, the pin and typed
  diagnostics (`resolved` / `edition-mismatch` / `identity-mismatch` /
  `stale` / `unresolved`).

### 3.4.5 Evaluable formula values at usage (#41)

`NextGraph::Projection::Formula` (`projection/formula.rb`) declares formula
nodes (presentation plus semantic expression tree), numeric semantics
(exact rational arithmetic with optional precision/rounding/guard digits, or
IEEE 754 binary64), the evaluation contract tiers (core operators/constants,
UnitsML quantities, versioned domain vocabulary symbols with Glossarist
concept bindings) and instance bindings as lutaml-model classes.

- **Evaluation** — `Formula::Evaluate.call(formula:, environment:, contract:)`
  evaluates numeric, quantity/unit and boolean formulas deterministically,
  checking declared types, dimensions and unit conversions (Plurimath +
  UnitsML), and returns a typed `Result` with a canonical `FormulaValue`,
  numeric semantics and typed `mxg:formula/*` diagnostics
  (`unbound-symbol`, `binding-type-mismatch`, `binding-dimension-mismatch`,
  `dimension-mismatch`, `type-mismatch`, `division-by-zero`, `unit-error`,
  `evaluation-deferred`, …).
- **Projection hook** — the derive transform `evaluate-formulas`
  (`environment`, `contract`, `attribute`) evaluates every selected entry
  carrying a formula payload (a `formula:` attribute, or the formula fields
  carried directly by a formula node) at usage: the transform's `environment`
  supplies instance bindings (a per-entry `environment` attribute merges over
  it), the formula's declared numeric semantics and contract apply, the typed
  result report is attached to the entry as derived
  `formula_evaluation` data, and the transform contributes the OutputModel
  `formulas` view (`evaluations`, `valid`) with its diagnostics reported on
  the projection.
- **Standalone / agent** — `DerivedViews.build(nodes:/entries:, formulas:
  {environment:, contract:, attribute:})` evaluates the same view from
  NodeContracts or entries; `Agent::EvaluateOperation` (`mxg agent evaluate`)
  evaluates a formula request with instance bindings.
- **Formula node payloads** — `Formula.extract_node(attributes, id:, address:,
  kind:)` is the shared extraction of a `FormulaNode` from a node/entry
  payload (used by the transform and `RevisionPinResolver`).

## 3.5 Target records and artifacts

`build/targets/<target-name>/` holds a target's working outputs. Artifact
files are written to the output's destination (relative to the out root),
recorded in `build/registry.json` with their relative paths and checksums so
a later build can garbage-collect files the current artifacts no longer own.
A step re-runs only when the content hash of its processor, args, and inputs
changes (the content-addressed cache under `build/cache/`); a cached target
is rehydrated without re-running the action and the build remains
byte-identical.

A process target's cache key carries the cache schema, engine/catalogue
digests, the processor method, args, output and build variant, its input
target keys, and the content digest material the action declares for its
input targets' output files (`cache_input_digest`; `metanorma.collection-site`
includes the leaf target output directories, so replacing a leaf's outputs
or cache entry under an unchanged upstream key invalidates the rendered
site). Keys are computed in dependency order as the run proceeds — after
the inputs' outputs exist — so a cold build and the warm build that follows
produce identical target keys. The site freshness state
(`_site/.suma-site-build.json`, `SiteBuild`) keys on the same leaf output
files in addition to the source tree.

Staged EXPRESS-G figure copies (the LutaML plugin's `StagedCopies`) are
orchestrated across build processes with
`METANORMA_LUTAML_STAGED_FIGURES_MANIFEST`: the build sets it to its leg's
manifest under `build/` (`build/staged-figures.manifest`, or a
leg-suffixed manifest for staged shards/isolates/reinflate shards) unless
the caller set it; the plugin records the copies it stages there instead
of removing them at process exit; the executor snapshots each recorded copy
beside the target's outputs (`build/targets/<target>/.staged-figures/`) and
records it on the model (`staged_figures`: destination + snapshot);
preprocess targets carry the `staged-figures-1` cache variant; a cache entry
whose recorded snapshot is gone is invalid and its step re-runs; and a
compile restores missing copies from the snapshots before compiling,
rejecting a stale record whose snapshot is gone. The build consumes the
manifest at its end (success or failure) through the plugin's
`remove_staged_copies(manifest:)`, removing the recorded copies, the
directories staging created when empty and the manifest; repeated cleanup
is safe, and files already in place before the build are never recorded or
removed. The compile render reuse key includes the staged figures' content
digests.

## 3.6 Determinism and collisions

- Same inputs → same bytes: canonical JSON (sorted keys), no timestamps.
- Repeat builds: a warm (cached) build, a clean build and a build verified
  against `build/lock.json` after a clean rebuild produce byte-identical
  artifacts, target cache keys and artifact checksums; two independent
  sample directories with identical inputs produce identical lock `targets` /
  `artifacts` records (no absolute path leaks into them).
- Destination paths are a path (relative to the destination root) or
  `in-place`; a file-level collision (two artifacts emitting the same path) is
  an error.
- Outputs sharing a view are parity-checked (equal route sets); every internal
  href resolves (link check).

### 3.6.1 Cross-artifact parity harness and site output completeness (#19/#23)

`NextGraph::GraphParity` (`graph_parity.rb`) audits built outputs and gates
the build (`mxg build --parity`) and the CLI (`mxg parity CONFIG... [--json]
[--report FILE]`):

- **View parity** — outputs sharing a view carry the same routes and view
  entries; a route or entry present on one side only is
  `mxg:parity/missing-route` / `mxg:parity/missing-entry` (with both outputs
  named), a renamed route/entry is `mxg:parity/renamed-route` /
  `mxg:parity/renamed-entry`; PDF emission entries must appear in the site
  entries; emission links and entry routes resolve
  (`mxg:parity/unresolved-link`, `mxg:parity/unresolved-route`,
  `mxg:parity/unresolved-anchor`, `mxg:parity/unresolved-asset`).
- **PDF outputs** — the artifact's written PDF files exist and start with
  `%PDF-` (`mxg:parity/missing-output`, `mxg:parity/invalid-pdf`), and
  every declared emission route file path is among the written files
  relative to the output destination root (or the registry's recorded
  files): a route without a written file is an orphan route reported as
  `mxg:parity/unwritten-route` with the route and the written files.
  `metanorma.collection-pdf` records a single emitted PDF's path relative to
  its output destination (`relative_path`) and `files.write` places a model
  carrying `relative_path` at that path under the destination, so the
  emission route and the written artifact agree.
- **SPA output audit** — required files (`index.html`, `404.html`,
  `sitemap.xml`, `robots.txt`, `_redirects`), duplicate routes
  (`mxg:parity/duplicate-route`), data chunks exist and parse
  (`mxg:site/missing-file`, `mxg:site/invalid-output`), asset `src`s resolve
  against the page route, the `view_entries` index agrees with routes and
  chunk payloads (`mxg:site/missing-view-entries`,
  `mxg:site/unresolved-view-entry`, `mxg:site/duplicate-view-entry`), chunk
  content HTML internal links and fragments resolve within the chunk or
  across routes and images carry alt text (`mxg:a11y/image-alt`),
  search-index coverage (`mxg:site/search-index-incomplete`), sitemap vs
  routes (`mxg:site/sitemap-mismatch`), redirects
  (`mxg:site/unresolved-redirect`), `start_route`
  (`mxg:site/unresolved-start-route`), variant index and symbolic
  latest/prerelease routing (`mxg:site/missing-variants`,
  `mxg:site/unresolved-variant-route`, `mxg:site/variant-routing`), JSON-LD
  and Open Graph metadata (below) and shell accessibility (doctype, lang,
  title, skip link, image alt).
- **Static-site audit** — required files (`sitemap.xml`, `robots.txt`,
  `404.html`, `index.html`, `assets/search-index.json`), every sitemap
  route has a page file (`mxg:parity/missing-route-file`), search index
  coverage, links and anchors across documents
  (`mxg:parity/unresolved-link`, `mxg:parity/unresolved-anchor`), asset
  `src`s (`mxg:parity/unresolved-asset`), JSON-LD/Open Graph metadata, and
  a11y (`mxg:a11y/doctype`, `missing-language`, `missing-main-landmark`,
  `duplicate-id`, `unlabelled-control`, `image-alt` warning,
  `missing-heading`).
- **Structured metadata** — every audited page and the SPA shell carries
  parseable JSON-LD with `@context` and `@type` (a `WebPage` document's
  `url` matches its route, a `WebSite` document's `url` matches the site
  `base_url`) — `mxg:site/missing-structured-data`,
  `mxg:site/invalid-structured-data` — and Open Graph tags: `og:type`,
  `og:title`, `og:url` matching the page route (or the site base URL),
  `og:image` accompanied by `og:image:alt` — `mxg:site/missing-open-graph`,
  `mxg:site/invalid-open-graph`.
- **Emission records** — builds write `build/collection/emissions/<output>.json`
  (view, layout, routes, entries) so `mxg parity` can re-run over existing
  outputs without rebuilding; `GraphParity` reads the build store records or
  the sidecar files, falling back to probing `site-bundle.json` / the static
  sitemap.

---

# Part 4 — Flavor packages (v1)

A flavor or taste is a data package: a directory rooted at a `flavor.yaml`
manifest carrying the flavor's declaration paths and payload. The package is
read by `NextGraph::FlavorPackage` (`lib/next_graph/flavor_package.rb`) and
discovered by `NextGraph::FlavorPackageLoader`
(`lib/next_graph/flavor_package_loader.rb`); declaration priority is
resolved by `NextGraph::FlavorPrecedence`
(`lib/next_graph/flavor_precedence.rb`).

## 4.1 Package layout

```
flavor.yaml            manifest: id, version, name, authors, license,
                       lifecycle, capabilities, declaration paths, provenance
inputs/                per-format syntax bindings
model/                 composition + component declarations
validation/            model rules
ladl/                  label-style profiles (.lml) + selection.yaml
presentation/          presentation profile
i18n.yaml              locale table index (i18n/<locale>.yaml)
boilerplate/           normative boilerplate + index.yaml
outputs/{site,theme,docx,sts,pdf,epub}/  profiles + assets
assets/                publisher assets (logos, ...)
```

Declaration paths in the manifest resolve relative to the package root.
During migration (`#21`/`#34`), a manifest may declare a current source path
outside the package (e.g. `../../lib/...`) or a canonical additive profile
under `outputs/...`.

## 4.2 Manifest (`flavor.yaml`)

```yaml
schema_version: "1"
id: iho
version: "1.0.0"
name: IHO
authors:
  - International Hydrographic Organization
license: BSD-2-Clause
lifecycle: active
capabilities:
  - site
  - theme
  - pdf
  - labels
  - i18n
  - boilerplate
  - branding
branding:
  name: International Hydrographic Organization
  abbreviation: IHO
  logo: outputs/theme/assets/iho-logo.svg
declarations:
  site: site.yaml
  theme: theme.yaml
  pdf: pdf.xsl
  assets: assets
  ladl: ladl
  label_selection: ladl/selection.yaml
  i18n: i18n.yaml
  boilerplate: boilerplate
  labels:
    - name: iho
      path: ladl/label_style.lml
    - name: s4
      path: ladl/s4_label_style.lml
      extends: iho
provenance:
  source: metanorma-iho
  gem: metanorma-iho
  version: "1.4.24"
  repository: https://github.com/metanorma/metanorma-iho
  path: data/iho
```

| key | required | meaning |
|---|---|---|
| `schema_version` | no (default `"1"`) | manifest schema version; unsupported versions are a diagnostic |
| `id` | yes | package identity (lowercase token) |
| `version` | yes | package version (a string) |
| `name` | yes | human-readable package name |
| `authors` | yes | non-empty list of non-empty author strings |
| `license` | yes | license identifier (e.g. `BSD-2-Clause`) |
| `lifecycle` | yes | `draft`, `experimental`, `active`, `deprecated` or `archived` |
| `capabilities` | yes | non-empty list of capability tokens (e.g. `site`, `theme`, `docx`, `pdf`, `labels`, `i18n`, `boilerplate`, `branding`) |
| `branding` | no | publisher branding (#58): `name`, `abbreviation` (non-empty strings) and `logo` (an asset path relative to the package root that exists; e.g. IHO `outputs/theme/assets/iho-logo.svg`, ISO `outputs/theme/assets/iso-logo.svg`, OIML `assets/oiml-logo_icon-light.svg`); contributes `branding.name` / `branding.abbreviation` / `branding.logo` to `FlavorPrecedence` |
| `declarations` | yes | at least one declaration path; keys: `inputs`, `model`, `validation`, `ladl`, `label_selection`, `presentation`, `i18n`, `boilerplate`, `site`, `theme`, `docx`, `sts`, `pdf`, `epub`, `assets`, `labels` (label profiles: `name`, `path`, optional `extends` naming another label profile of the package) |
| `provenance` | no | source package provenance: `source`, `gem`, `version`, `repository`, `revision`, `path` |

Validation (`FlavorPackage#validation_diagnostics`, `#validate!`) returns
`GraphDiagnostic` errors with codes `mxg:flavor/*` (missing field, invalid
type/id/lifecycle/capability, duplicate capability/label, invalid label
`extends`, invalid/absolute/missing declaration path, missing branding
field/logo path, unsupported schema version). `FlavorPackageError <
GraphConfigError` (`mxg:flavor/error`) carries the diagnostics and the
manifest origin; `FlavorPackage.load(path)` reads a package directory or
manifest file, validates every declared path relative to the package root
and attaches `root` / `manifest_path`. `FlavorPackage#declaration_values`
exposes the declaration paths and `branding` as a `GraphRecord` precedence
layer.

## 4.3 Package data models

- **Label-style selection** (`ladl/selection.yaml`): `NextGraph::FlavorLabelSelection`
  has `schema_version`, `default` (the default label-style name) and `rules`
  in order; a rule has `style` and `match` (`docnumber`, `identifier_part`),
  the first match wins. `style_for(docnumber:, identifier_part:)` resolves
  the style name.
- **Locale indexes** (`i18n.yaml`, `boilerplate/index.yaml`):
  `NextGraph::FlavorLocaleIndex` has `schema_version`, `default_locale` and
  `locales` entries `{locale, path}`. Paths resolve relative to the package
  root; an unknown locale falls back to the default locale.
- The label-style `.lml` profiles, i18n strings and boilerplate are plain
  data files at the declared paths.

## 4.4 Loader, discovery and precedence

`FlavorPackageLoader` loads a package:

- by explicit path: `load_path(path)` (package directory or `flavor.yaml`);
- by config profile: `load_profile(profile)` — `source: flavor` with
  `options.flavor`, `source: metanorma-taste` with `options.taste`,
  `data_dir`/`dir` for an explicit package directory, or a local
  `path`/`file` source; accepts `Config::Profile` and Metanorma's
  `ProfileReference`;
- by string reference: `load_reference` — `flavor:<id>`, `taste:<id>`,
  `path:<path>`, a file path or a bare package id;
- by metadata discovery: `discover(id, source: nil)` scans the configured
  roots (`<root>/flavor.yaml`, `<root>/<id>/flavor.yaml`,
  `<root>/data/<id>/flavor.yaml`, `<root>/*/flavor.yaml`,
  `<root>/data/*/flavor.yaml`) and the owning gems' `data/*/flavor.yaml`
  (`metanorma-<id>`, `metanorma-taste`), matching the manifest's `id`
  rather than the directory name;
- `load_profiles`/`load_configuration` load the packages named by a
  rendering configuration's profiles.

`NextGraph::MetanormaFlavors` resolves v1 packages on its find/load paths
(`find_package`, `package_for_profile`, `load_packages`, `require_flavor`):
discovered packages are registered by manifest id, and flavors whose gem
carries only the Ruby shim (no `flavor.yaml`) keep the existing gem-require
fallback unchanged.

Precedence is `engine < flavor < taste < document < invocation`
(`NextGraph::FlavorPrecedence`). Each layer is a `GraphRecord` tree (or a
hash, or a `FlavorPackage` through `declaration_values`); a higher layer
always wins over lower layers, an undeclared or nil key falls through, and
nested keys resolve by dotted path. `resolve(key)` returns the winning
value, `source(key)` its layer, `resolution(key)` the candidates in
precedence order and the winner, and `merged` the deep merge of all layers.

## 4.5 Migration and reference packages

- `metanorma-iho` `data/iho/flavor.yaml` is the reference package: `site.yaml`,
  `theme.yaml`, `pdf.xsl`, `assets/`, `ladl/` (label `.lml` profiles and
  `selection.yaml`), `i18n.yaml` (`i18n/i18n-<locale>.yaml`) and
  `boilerplate/` (`index.yaml` + per-language `.adoc`). The IHO Ruby shims
  read these package files for label style selection, i18n and boilerplate,
  keeping the legacy `lib/` files as fallback.
- `metanorma-iso` `data/iso/flavor.yaml` declares the current ISO theme,
  assets, DOCX template data, label style, i18n and boilerplate paths plus
  the canonical `outputs/pdf/pdf.xsl` profile importing the ISO stylesheet.
- Package-only proof (`spec/next_graph/flavor_package_only_spec.rb`): the
  IHO and ISO packages are copied into a directory tree with no flavor gem
  source and load, validate, discover by manifest id (manifest `id`, not
  directory name), resolve through a rendering configuration's
  `source: flavor` profile, and yield the theme (with assets and templates),
  label profiles and selection, i18n and boilerplate locale indexes and the
  branding logo from the copy alone. The OIML package spec proves the same
  theme and branding surface.
- Remaining conversion gaps (`#34`): both packages' publication PDF profiles
  (`outputs/pdf/pdf.xsl` for ISO, `pdf.xsl` for IHO) still `xsl:import` the
  flavor's stylesheet from the gem's `lib/metanorma/<flavor>/xsl/` tree, and the
  ISO DOCX template data stays under the gem's `data/iso-dis/` beside the
  package (declared `docx: ../../data/iso-dis`). The flavor gems do not yet
  render HTML/DOCX/PDF from package data only, and the package data is not
  yet the single source of those legacy copies.
- Fleet conversion roster (`flavor-roster.yml`, `NextGraph::FlavorRoster`):
  every flavor and taste target in the agreed conversion order, with status
  (`reference` / `in_progress` / `planned`), owning gem, package path,
  manifest path and capabilities. Validation (lutaml-model round-trip:
  `FlavorRoster.load`, `validation_diagnostics`) checks `schema_version`,
  `updated`, unique refs/order, target kind and status, required gem/package
  fields, base flavors of tastes, and that started targets declare their
  manifest; malformed files raise `FlavorPackageError`.

## 4.6 TypeScript bindings and the projection contract (#48)

`NextGraph::TsBindings` (`lib/next_graph/ts_bindings.rb`,
`lib/next_graph/ts_bindings/`) generates deterministic TypeScript bindings
from the LML SSOT JSON Schemas: the `generated/schema/json/*.schema.json`
output of `NextGraph::LmlSchemaGenerator` (#33) when present, otherwise the
legacy `schemas/*.schema.json`. `script/generate_ts_bindings.rb [--check]`
writes or checks `bindings/typescript/`:

- `<schema>.ts`: exported interfaces/type aliases for the schema `$defs` and
  root document (`<SchemaName>Document`), plus `validateRoot` and
  `validateDocument(value)` returning `Diagnostic[]`
  (`{path, code, message}`, codes `mxg:schema/invalid-type`,
  `mxg:schema/missing-key`, `mxg:schema/unknown-key`, `mxg:schema/const`,
  `mxg:schema/pattern`, `mxg:schema/min-length`, `mxg:schema/min-items`,
  `mxg:schema/one-of`, `mxg:schema/any-of`, `mxg:schema/enum`). Validation
  follows JSON Schema semantics: all keywords apply (`oneOf`/`anyOf` count
  matching branches alongside object keywords), object keywords guard on
  object values, and `additionalProperties: false` reports unknown keys.
- `runtime.ts`: canonical JSON and pure SHA-256 matching
  `GraphCanonical.json`/`digest`, the validation helpers, `NODE_FAMILIES`,
  `COLLECTION_KIND_FAMILIES` and `ARTIFACT_KINDS` injected from the Ruby
  node-family and artifact-kind registries, and `evaluateProjection`.
- `package.ts`: Node-only signed package verification and registry
  resolution (the TypeScript runtime counterpart of `SignedPackage` and
  `PackageRegistry`): `verifyPackage(root, trustPolicy)` (envelope,
  per-file size/SHA-256, payload checksum, lineage digest, unexpected
  files, signed digest, allowed algorithms, trusted key, revocation, key
  validity window at the signing time, HMAC-SHA256 verification, typed
  `mxg:package/*` diagnostics), `verifyPackageIntegrity(root)` (no-policy
  integrity), `directorySha256(dir)` (matching
  `GraphCanonical.directory_sha256`), `resolvePackage(registryRoot, id,
  version, options)` (registry index read, version/constraint selection
  with prerelease/deprecated filtering, stored payload checksum,
  verification against `trustPolicy` or integrity-only, `ResolvedPackage`
  with `release` and `verification`, typed `PackageError` codes
  `mxg:registry/*`/`mxg:package/*`).
- `package_cli.ts`: `verify ROOT [POLICY.json]` and `resolve REGISTRY ID
  [VERSION] [POLICY.json]` print the JSON result and exit non-zero on an
  invalid package or resolution error (`{error: {code, message,
  diagnostics}}`).
- `contract_cli.ts`: runs `evaluateProjection` over a JSON bundle file,
  prints the canonical result, and (with an optional `OUT_DIR` argument)
  writes the serialized output files.
- `index.ts`: re-exports the schema modules as namespaces plus the runtime.

The runtime-neutral projection contract (`NextGraph::ProjectionContract`)
is a `Bundle` document (lutaml-model: `schema_version`,
`definition: Projection::Definition`, `graph` hash, `parameters`, `profiles`).
`ProjectionContract#evaluate` evaluates it with Ruby's
`Projection::Evaluator` over `Metanorma::Document::Collection::Graph.from_hash`
and returns a `Result` report:
`{schema_version, output_model, checksum, diagnostics:[{code,severity}]}`.
The TypeScript `evaluateProjection` evaluates the same bundle with the same
semantics (parameter resolution and constraints, typed query predicates,
variant filters, compose include/exclude/collapse/spine ordering, entry
construction and ancestors, `fold-amendments`/`index-by-kind` derives, emit
routes and path templates, label/present/fidelity bindings, stages and
diagnostic codes) and returns the same report/checksum.

`NextGraph::TsBindings::Parity` evaluates a bundle file on both runtimes
(`node bindings/typescript/contract_cli.ts BUNDLE.json [OUT_DIR]`) and
compares the canonical JSON; `Parity#verify!` raises
`mxg:parity/runtime-mismatch` on a mismatch. Acceptance is the pilot S-4
bundle: Ruby and TypeScript produce identical OutputModels and checksums.

### 4.6.1 Portable serialized output contract

`ProjectionContract::Serializer` (Ruby) and `serializeOutputModel` /
`serializeOutputModelFiles` (TypeScript) define a deterministic serialized
file set derived from the same OutputModel:

- `output-model.json`: canonical JSON of the OutputModel (identical bytes on
  both runtimes).
- `routes.jsonl`: one canonical JSON route record per emission/route, in
  OutputModel order, newline-terminated; empty when there are no routes.
- `site-pages/<route path>`: deterministic minimal HTML pages for emissions
  whose kind starts with `site-`: `<article data-entry-id data-kind
  data-address>` with `<h1>` title and `<ol class="ancestors">` entries whose
  `<li data-id data-kind>` list the ancestor entries; HTML escapes `& < > " '`.
- A manifest `{files: [{path, bytes, sha256}], checksum}` over the files
  sorted by path, where `checksum` is `GraphCanonical`'s directory digest.

`ProjectionContract#evaluate` returns `serialized` (the manifest) in the
`Result` report; `serializeOutputModelFiles`/`contract_cli.ts ... OUT_DIR`
write the same files; `ParityResult` reports `ruby_serialized_checksum` and
`typescript_serialized_checksum`. The parity spec compares the two runtimes'
file sets, manifests and exact file bytes (including an empty-selection case
where only `output-model.json` and an empty `routes.jsonl` are emitted).
Feasibility boundary: full SiteModel, PDF and DOCX serializers remain
Ruby-side; byte parity is guaranteed for this portable OutputModel/route/
site-page surface.

## 4.7 Package registry and lockfiles (#50)

`NextGraph::PackageRegistry` (`lib/next_graph/package_registry.rb`) is a
local filesystem registry. Layout:

```
<root>/registry.json              RegistryIndex (schema_version, packages)
<root>/packages/<id>/<version>/   published package payload (flavor.yaml,
                                  optional mxg-package.json envelope, files)
```

`RegistryIndex` holds sorted `PackageRelease` entries (`id`, `version`,
`kind`, `name`, `lifecycle`, `capabilities`, `checksum_algorithm`,
`checksum`, `manifest_checksum`, `signed`, `path`). `checksum` is
`GraphCanonical.directory_sha256` of the stored payload; `manifest_checksum`
is the canonical digest of the `SignedPackage::Manifest` when the payload
carries `mxg-package.json`. Model classes are lutaml-model serializables
(`RegistryIndex`, `PackageRelease`, `PackageLock`, `LockedPackage`,
`PackageProvenance`, `FileDigest`, `AuditReport`, `AuditEntry`).

Operations:

- `publish(source, manifest:, id:, version:, kind:, lifecycle:,
  trust_policy:)`: reads `flavor.yaml` (`FlavorPackage`) unless a manifest/id
  is supplied, copies the payload into `packages/<id>/<version>/`, records
  the checksum and manifest digest, verifies signatures when a trust policy
  is given, and upserts the index entry. Identical republish is idempotent;
  a different payload for an existing version raises
  `mxg:registry/version-exists`.
- `register(entry, payload_dir:)`: store a prebuilt `PackageRelease`; the
  declared checksum (when present) must equal the payload checksum.
- `resolve(id, version:, include_prerelease:, allow_deprecated:)`:
  selection by semantic version (`^`, `~`, `>=`, `<=`, `>`, `<`, `=` and
  exact versions; absent/`latest`/`*` selects the highest stable,
  non-deprecated version; prereleases excluded unless `include_prerelease`
  or pinned exactly; deprecated versions excluded unless `allow_deprecated`
  or pinned exactly). Returns `ResolvedPackage` (`entry`, `root`,
  `manifest`).
- `verify(id, version:, trust_policy:)`: recomputes the payload checksum,
  compares a signed payload's manifest digest, and optionally runs
  `SignedPackage.verify`; returns `Verification` with typed diagnostics.
- `write_lock(path, ids:, constraints:, trust_policy:)` / `read_lock`:
  `PackageLock` pins `LockedPackage` entries (id, version, kind, lifecycle,
  checksum, manifest_checksum, signed, relative path). Every locked package
  is verified before the lock is written. `resolve_lock(lock, verify: true)`
  resolves the locked payload directories offline without the registry
  index and fails on a checksum, manifest or signature change.
- `audit(trust_policy:)`: `AuditReport` of `AuditEntry` rows with
  verification, lifecycle, prerelease/deprecated flags, signature outcome
  and issue codes, plus summary counts.
- `provenance(id, version:)`: `PackageProvenance` with checksum facts,
  verification, the manifest's upstream `provenance` (`source`, `gem`,
  `version`, `repository`, `revision`, `path`) and the stored payload's
  per-file `{path, bytes, sha256}` digests.

Workflow example:

```ruby
registry = NextGraph::PackageRegistry.new("/path/to/registry")
entry = registry.publish("/path/to/package", trust_policy: policy)
registry.resolve("iho", version: "^1.0.0")            # ResolvedPackage
registry.write_lock("/path/to/mxg-lock.json", ids: ["iho"],
                    constraints: { "iho" => "^1.0.0" }, trust_policy: policy)
offline = NextGraph::PackageRegistry.new("/path/to/copied-store")
offline.resolve_lock("/path/to/mxg-lock.json", trust_policy: policy)
registry.verify("iho", trust_policy: policy)          # Verification
registry.audit(trust_policy: policy).summary
registry.provenance("iho", version: "1.0.0").report
```

Spec coverage exercises the full signed lifecycle: publish/register a signed
payload (envelope auto-detected), verify manifest digests and envelopes,
reject a mutated `manifest_checksum` (`mxg:registry/manifest-mismatch`), a
tampered signature (`mxg:package/signature-invalid`) and a missing envelope
(`mxg:registry/envelope-missing`), resolve only-prerelease/only-deprecated
registries, lock signed packages and resolve them offline against the trust
policy, and fail lock resolution on bad manifest/checksum/signature or
missing payloads (`mxg:registry/payload-missing`). Audit/provenance reports
serialize deterministically via lutaml-model and round-trip.

The registry is local-filesystem only: no network service, authentication,
cross-process locking or per-runtime clients are part of this design; all
state is the local directory tree, and offline lock resolution reads only
the payload store, never the registry index.

### 4.7.1 CLI (`mxg registry`)

`NextGraph::RegistryCommand` (`lib/next_graph/cli/registry_command.rb`,
registered as the Thor subcommand `registry` in `NextGraph::CLI`):

```
mxg registry publish SOURCE --root DIR [--id ID] [--version V] [--kind KIND]
      [--lifecycle LIFECYCLE] [--trust-policy FILE] [--json]
mxg registry resolve ID --root DIR [--version CONSTRAINT]
      [--include-prerelease] [--allow-deprecated] [--json]
mxg registry verify ID [VERSION] --root DIR [--trust-policy FILE] [--json]
mxg registry lock [IDS...] --root DIR --output FILE [--constraint ID=C]...
      [--include-prerelease] [--allow-deprecated] [--trust-policy FILE] [--json]
mxg registry audit --root DIR [--trust-policy FILE] [--json]
```

`--root` defaults to `./mxg-registry` (or `MXG_REGISTRY_ROOT`); `--json`
prints the typed report (`PackageRelease#report`, `ResolvedPackage#report`,
`Verification#report`, `PackageLock#report`, `AuditReport#report`). The
`--trust-policy` file is loaded through `SignedPackage::TrustPolicy`.
`verify` and `audit` print their report and then raise a
`PackageRegistry::Error` carrying the typed diagnostics (exit status 1)
when verification fails.

## 4.8 Fleet conversion (#51)

`NextGraph::FleetConversion` (`lib/next_graph/fleet_conversion.rb`):

- `Discovery#mapping` returns a `ConversionManifest` of `Target` entries
  (`id`, `kind` flavor|taste, `package_id`, `gem`, `name`, `version`,
  `authors`, `license`, `lifecycle`, `capabilities`, `base_flavor`,
  `source`, `source_kind`, `manifest_present`, `manifest_path`,
  `manifest_error`, `declarations: FlavorDeclarations`, `provenance`,
  `samples: [SampleMapping]`) plus `unmapped_samples`. Flavor worktrees are
  `metanorma-*` gem checkouts (including `metanorma-iho-mxg-stack`,
  `metanorma-iso-ceradoc`); when a worktree carries
  `data/<flavor>/flavor.yaml`, the target metadata and declarations come from
  that `FlavorPackage` manifest (`manifest_present: true`, e.g. IHO and
  ISO); otherwise metadata comes from the gemspec/`version.rb` and the source
  is `data/<flavor>`. Taste data directories come from explicit taste roots
  or the `metanorma-taste` worktree's `data/`. `mn-samples-*` repositories
  map to targets by document `:mn-document-class:` or repository suffix;
  their config files (`input.yml`, `processes.yml`, `output.yml`, or
  YAML containing `schema_version` and `data_sources`/`processes`/`outputs`)
  are recorded in `SampleMapping#configs`. Colliding flavor/taste ids are
  disambiguated (`taste-iala`).
- `ConversionPlan` (`FleetConversion.plan(manifest, state:, packages_root:)`)
  reports per target: status, package path, source presence, manifest
  presence/path/declarations, blockers (`source directory missing`,
  `source manifest invalid`, missing metadata), the `STEPS` sequence
  (`ladl i18n boilerplate presentation outputs inputs model validation
  manifest verify`) with statuses and detail, completion percentage, samples
  and config references. With no state, a target carrying a manifest is
  `packaged` and steps covered by its declarations are `done`. Summary
  counts: `targets`, `complete`, `failed`, `pending`, `packaged`,
  `with_blockers`.
- `LayoutMapping` (`lib/next_graph/fleet_conversion/layout_mapping.rb`)
  resolves an existing worktree manifest's flat declarations to canonical
  package layout destinations, read-only:
  `site.yaml`/`site.yml` -> `outputs/site/site.yaml`, other site files ->
  `outputs/site/<name>`; `theme.yaml`/`theme.yml` ->
  `outputs/theme/theme.yaml`; `pdf` files -> `outputs/pdf/<name>`;
  `docx` -> `outputs/docx/<name>`; `sts`/`epub` -> `outputs/sts/` /
  `outputs/epub/`; `assets` directory/files -> `outputs/theme/assets/`;
  `templates` -> `outputs/theme/templates/`; `i18n.yaml` -> `i18n.yaml`
  (other i18n under `i18n/`); `boilerplate`/`presentation`/`inputs`/
  `model`/`validation` under their own directories;
  `ladl`/`label_selection`/`labels` files -> `ladl/<name>` (preserving
  label `name`/`extends`). Declared paths resolve relative to the source
  directory, including external declarations such as `../../lib/...` or
  `../../data/...`. Entries report `field`, `source`, `source_path`,
  `canonical`, `kind` (`file`/`directory`/`missing`), `exists` and label
  metadata; `PlanEntry#layout_mapping` includes them in the conversion plan.
  Existing worktree files are never moved or deleted, and the worktree's
  flat `flavor.yaml` remains valid as a fallback for runtime readers; the
  converted package declares the canonical paths.
- `LegacyLayoutMapping` (`lib/next_graph/fleet_conversion/legacy_layout_mapping.rb`)
  maps a legacy flavor gem's `lib/metanorma/<id>/` resources onto the
  canonical layout: `themes/<id>/*` -> `outputs/theme/*` (its `site.yaml`
  -> `presentation/site.yaml`), `*.lml` -> `ladl/`, `i18n/*` -> `i18n/`,
  boilerplate templates -> `boilerplate/`, `pdf/xsl/*.xsl` and root
  `*.xsl` -> `outputs/pdf/`, `docx/` -> `outputs/docx/`, `sts/` ->
  `outputs/sts/`, `html/` non-code -> `outputs/theme/`, `validate/` ->
  `validation/grammars/`, `validation_policy/` -> `validation/policy/`,
  `validation_profile/` -> `validation/profile/`, root `*.rng` ->
  `inputs/grammars/`, `schema/` -> `inputs/schema/`, style/footnote
  configuration -> `presentation/`, root media ->
  `outputs/theme/assets/`, `config.yaml` -> `model/config.yaml`.
  Ruby/gem code (`.rb`, `Gemfile`, `Rakefile`, `.gemspec`) is never
  copied. Discovery sets `Target#legacy_source` to the legacy directory and
  uses it as `source` when `data/<id>` does not exist, resolving the
  "source directory missing" blocker read-only. When both `data/<id>` and
  the legacy directory exist, `Converter` merges the data payload plans
  with the legacy pairs (data wins on destination, identical-content
  duplicates are skipped); a data-only flavor whose payload carries DOCX
  templates and no theme/label files maps its whole payload preserving
  relative paths under `outputs/docx/`. Converted (non-manifest) packages
  derive their capabilities from the produced declarations;
  `PlanEntry#legacy_mapping` reports the legacy entries.
- `Converter` computes deterministic copy plans per copy step and writes
  `flavor.yaml` from the typed `FlavorPackage` model; step outputs list the
  copied relative paths and an output digest; `verify` runs
  `FlavorPackage.load` (validating declared paths and labels), checks the
  signature envelope integrity when the package is signed and, with a
  `TrustPolicy`, runs full `SignedPackage.verify` (requiring a valid
  signature). Copy plans combine the existing mapping with `LayoutMapping`
  pairs, copying external declared files into canonical package paths and
  digesting `[destination, sha256]` pairs.
- The `sign` step signs the converted package through
  `SignedPackage.sign_directory` when the `Runner` has a `signer`
  (`TrustPolicy#signer` builds the built-in HMAC signer from the policy key
  material), writing `mxg-package.json`; without a signer it is `skipped`.
  The sign input digest covers the payload files (excluding the envelope),
  the signer key id/algorithm and an explicit signing time; the verify input
  digest covers every package file and the trust policy, so payload changes,
  tampered envelopes and policy changes rerun the affected steps.
- `Runner` executes `STEPS` (`ladl i18n boilerplate presentation outputs
  inputs model validation manifest sign verify`) per target into
  `packages_root`, persisting `ConversionState` (`TargetState` id/kind/
  status/detail/package_path/package_checksum/signature/completion and
  `StepState` name/status/detail/input_digest/output_digest/outputs) after
  each step. `TargetSignature` records `valid`, `key_id`, `algorithm`,
  `signed_at`, `manifest_digest`, `payload_sha256` and `lineage_sha256`;
  `TargetState#signed?` and the plan report surface it. Resumption skips a
  done/skipped step when its input digest matches and its recorded outputs
  still match their output digest; changed inputs, missing/tampered outputs,
  failed steps and previously missing sources rerun from the affected step.
  Target status is `complete` or `failed`; `pending` is reported before
  conversion. The runner never deletes source files or code-bearing flavor
  gems; shim retirement is manual.
- `Rollout` (`FleetConversion::Rollout`) pairs `FlavorRoster` with a
  `ConversionState` and reports per entry the roster status, conversion
  status, package path, signature key and complete/signed flags (matching
  state targets by kind and collision ids such as `taste-iala`), with
  complete/signed/failed/pending/unstarted and roster status counts.
- `NextGraph::FleetCommand` (`mxg fleet plan|convert|status|verify|roster`,
  `run` aliases `convert`) runs discovery, the resumable signed conversion,
  optional publishing of complete packages into a `PackageRegistry`,
  verification against a trust policy, and rollout reporting against the
  roster. `mxg fleet verify` exits non-zero on an invalid manifest, an
  unsigned package, a tampered payload or a failing signature. Remaining
  for #51 acceptance: the fleet-wide rollout (roster: 1 reference,
  2 in_progress, 33 planned) and retirement of the code-bearing flavor gems
  once packages land.

## 4.9 Verification wave (#63)

The 2026-12-30 gate's deferred verification across the mxg stack. The wave
is data (`verification-wave.yml`, `NextGraph::VerificationWave::Wave`):
every repository carrying the `feat/mxg-stack` branch (the `MXG-STACK.md`
table plus the `metanorma/mxg` runner), its PR, kind
(`core`/`flavor`/`taste`/`runner`), local worktree path candidates and the
targeted spec globs from #63; the known post-migration flags are listed
under `flags`.

`NextGraph::VerificationWave::Runner` (`lib/next_graph/verification_wave.rb`,
`script/verification_wave.rb`) runs one spec file per process and records
per repository: the resolved worktree path, the current branch and commit,
the bundle state (`bundle check`; `bundle install` only with `--install`;
a missing bundle fails the repository), and per spec file the rspec JSON
summary (examples, failures, pending, errors outside examples, duration,
failure messages). A repository passes only when its branch matches the
declared branch, its bundle is satisfied and every targeted spec file
passed; an unmatched spec glob or a missing worktree fails the repository.
The aggregated `Report` writes `report.json` and `report.md` with per-repo
pass/fail counts and commits. Nothing is fetched, checked out, committed or
pushed. The script accepts `--repo`, `--only PATTERN`, `--limit N`,
`--root DIR`, `--wave FILE`, `--report-dir DIR`, `--json` and exits
non-zero when any repository fails.

## 4.10 Runtime path: XSLT lanes and FO → PDF (#47)

`NextGraph::RuntimePath` (`lib/next_graph/runtime_path.rb`) carries the
runtime-independent document path; the fixture and contract notes live in
`spec/next_graph/fixtures/runtime_path/README.md`.

- `RuntimePath::Xslt.transform(stylesheet, source, lane:, base_uri:,
  params:)` runs a stylesheet on `:leptris` (`Leptris::XML::XSLT.parse` /
  `parse_file`, XSLT 1.0–3.0) or `:portable` (`Moxml::XSLT.compile` over
  the pure-Ruby XSLT 2.0/3.0 lane). `declared_version` reads the
  stylesheet's XSLT version and `lanes` lists the lanes.
- `XsltConformanceCase` (Lutaml model: id, description, lane, stylesheet,
  source, expect, status `supported`|`blocked`, error, issue) and
  `XsltConformanceCaseFile` load `fixtures/runtime_path/xslt/conformance.yml`;
  `XsltConformance#run` returns `XsltCaseResult`s: a supported case passes
  when the output contains `expect`; a blocked case passes (`blocked`) when
  the lane raises the documented `error` (tracked by `issue`) and reports
  `fixed` when it now produces `expect`; anything else is `failed`.
  `report` gives the summary counts (cases/supported/blocked/fixed/failed).
- Fixture stylesheets: `metanorma_style_2.0.xsl` (keys, named template,
  `xsl:function`, grouping, `xsl:number`, attribute set, modes; portable
  lane), `metanorma_style_3.0.xsl` (FLWOR, `xsl:perform-sort`,
  `xsl:sequence`, grouping; Leptris lane), `legacy_xalan_1.0.xsl`
  (`xalan:nodeset` / `java:toUpperCase`; blocked on both lanes) and the
  shared `presentation.xml`.
- `RuntimePath::FlavorXsltAudit` (Lutaml `FlavorStylesheetAudit` entries:
  name, gem, path, sha256, bytes, version, java/xalan/exsl/saxon call
  counts and function names, xsl_functions, leptris_compiled,
  leptris_error, blockers) audits the installed flavor gem XSLT assets
  (`installed`) or a directory tree (`from_roots`): deduplicated by
  content, sorted, with deterministic `digest`, `summary` (stylesheets,
  gems, compiled, compile_failed, declared_versions, with_java/xalan/exsl/
  saxon/xsl_function, runnable_on_native_engine, with_blockers) and
  `report`. Blockers record the native-engine compile failure (including
  the relative-`xsl:import` profile stylesheets) and Java/Xalan/EXSLT/Saxon
  extension dependencies; `blockers` for `xsl:function` reference
  leptris/leptris#2703.
- `RuntimePath::FoPdf`: `FoSummary` (page_masters, page_sequences, blocks,
  tables, lists, footnotes, images, links, page_number_expressions,
  markers, vendor_extensions, writing_modes) is built by
  `FoPdf.summary(fo_xml)` through Moxml/Leptris with typed
  `mxg:runtime/invalid-fo` errors; `FoPdf.render(fo_xml:, output_path:,
  backend:, assets_dir:, fonts:)` renders through a registered
  `FoPdf::Backend` (`name`, `available?`, `render`) — the default
  `:arrolio` `FoPdf::ArrolioFoBackend` runs `Arrolio::Frontend::Fo.compile`
  → `Arrolio::Engine::Paged#layout` → `Arrolio::Renderer::Pdf#render` when
  the arrolio gem is installed and raises `mxg:runtime/backend-unavailable`
  otherwise — and returns a `Result` (`pdf_path`, `pdf_sha256`, `backend`,
  `diagnostics`, `report`), raising `mxg:runtime/pdf-missing` when no file
  is written. `Fixtures/runtime_path/metanorma.fo` is the FO 1.1 interface
  fixture.

## 4.11 Living standard: publication, versioning, query and update (#52)

`NextGraph::LivingStandard` (`lib/next_graph/living_standard.rb`) publishes,
versions, resolves and operates a living-standard graph edition in the
package registry.

- Models (lutaml-model): `PublicationManifest` (schema_version, id, version,
  name, published_at, graph_file, graph_sha256, nodes, relations,
  definition_file, kit_file, previous_version, previous_manifest_digest,
  changes_sha256, lineage_sha256); `ImpactedNode` (id, kind, distance,
  relation_type); `ImpactRecord` (node_id, change_type, kind, impacted
  collection); `ChangeSet` (schema_version, from_version, to_version,
  events collection of `ChangeStream::Event`, impacts collection of
  `ImpactRecord`; added/removed/modified/changed?/to_report).
- `LivingStandard.publish(snapshot:, id:, version:, signer:, trust_policy:,
  registry: nil, packages_root: nil, name:, published_at:, definition:,
  kit:, previous:, lineage_records:, lifecycle:, require_previous:)`
  validates id/version, signer and trust policy, writes `graph.json`
  (`Agent::GraphSnapshot` JSON), the optional `definition.yaml` and
  `kit.yml`, `changes.json` and `publication.json` into a package
  directory, signs with `SignedPackage.sign_directory` (package id
  `id@version`, lineage record with the previous edition as input when
  updating), publishes immutably into `PackageRegistry` (`kind: "graph"`,
  trust policy verification) or writes `packages_root/<id>/<version>`
  (refusing a non-empty existing version directory with
  `mxg:standard/version-exists`) and loads the verified
  `AgentInterface::PublishedGraph`. Errors: `mxg:standard/missing-identity`,
  `missing-signer`, `missing-trust-policy`, `missing-destination`,
  `invalid-previous`.
- The change set between the previous edition and the new snapshot is
  `LivingStandard.change_set` over `NodeContract` values built from the
  snapshot nodes/relations: `ChangeStream.diff` produces the node events
  (added/removed/modified with changed fields and before/after hashes,
  edition, revision, occurred_at, source) and `ChangeStream::ImpactAnalyzer`
  computes the reverse citation cone of each event into `ImpactRecord`s.
  A first publication diffs against an empty snapshot.
- `LivingStandard.update(snapshot:, id:, version:, signer:, trust_policy:,
  registry:, ...)` resolves the latest existing registry release as the
  previous edition (error `mxg:standard/not-found` when none exists) and
  publishes the new edition with `require_previous: true`.
- `LivingStandard.resolve(registry:, id:, trust_policy:, version:,
  include_prerelease:, allow_deprecated:)` resolves through the registry,
  verifies and loads `AgentInterface::PublishedGraph`, reads
  `publication.json`/`changes.json` and returns a `Publication` (id,
  version, root, graph, manifest, changes, verification, release;
  `snapshot`, `graph_sha256`, `manifest_digest`, `signed?`, `definition`,
  `kit`, `to_report`). `versions(registry:, id:)` lists releases in version
  order with manifest metadata; `diff(registry:, id:, from:, to:,
  trust_policy:)` compares two published editions.
- `query(publication, query)`, `evaluate(publication, definition: nil,
  parameters:, profiles:)` and `validate(publication, kit: nil, evidence:,
  now:)` run the `#46` Agent query/evaluate operations and the
  ConformanceRunner over the resolved graph, defaulting to the packaged
  definition/kit; missing ones raise `mxg:standard/missing-definition` /
  `missing-kit`.
- `NextGraph::StandardCommand` (`mxg standard publish|update|resolve|
  versions|diff|query|evaluate|validate`) exposes the flow over the local
  registry: `--trust-policy` supplies the signing key material and
  verification policy (`--signing-key` selects the key, `--published-at`
  the signing/publication time); `validate` exits non-zero with
  `mxg:standard/nonconformant` when a requirement fails.
