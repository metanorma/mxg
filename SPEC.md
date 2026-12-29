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
`schemas/processes.schema.json`, `schemas/output.schema.json`. The design record and rationale are in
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
| ISO 10303 SRL | `3-suma-iso-10303/` | nested part descriptors with Relaton records (`relaton:bibdata@1`); `express:schema-manifest@1`, `attach_to`; the collection site + complete-edition PDF through the document-collection pipeline |
| ISO 10303-2 STEP Vocabulary | `5-iso-10303-2/` | glossarist concept roots, YAML data sources, generic Liquid |
| PDFA site | `4-pdfa-site/` (`NEEDS.md`, `DESIGN.md`) | views, layouts, profiles, outputs, site, aliases |
| IHO S-4 | `6-iho-s4/` | two-level collection: S-4 → Parts A/B/C → individually numbered loose-leaf documents; every level's record is a Relaton `relaton:bibdata@1` data source; one `part` component expanded over the parts; the SPA site and the complete-edition PDF through the document-collection pipeline (`s4-views.yaml`) |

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
sha256 and checksum), diagnostic summary and error. The lineage record per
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

## 3.5 Target records and artifacts

`build/targets/<target-name>/` holds a target's working outputs. Artifact
files are written to the output's destination (relative to the out root),
recorded in `build/registry.json` with their relative paths and checksums so
a later build can garbage-collect files the current artifacts no longer own.
A step re-runs only when the content hash of its processor, args, and inputs
changes (the content-addressed cache under `build/cache/`); a cached target
is rehydrated without re-running the action and the build remains
byte-identical.

## 3.6 Determinism and collisions

- Same inputs → same bytes: canonical JSON (sorted keys), no timestamps.
- Destination paths are a path (relative to the destination root) or
  `in-place`; a file-level collision (two artifacts emitting the same path) is
  an error.
- Outputs sharing a view are parity-checked (equal route sets); every internal
  href resolves (link check).
