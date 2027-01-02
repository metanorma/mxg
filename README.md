# mxg — next-generation Metanorma collection composition

`mxg` is the reference runner for a composed collection configuration: the
data source definition (`input.yml`), the workflow (`processes.yml`) and the
output definition (`output.yml`) drive the Metanorma document-collection
pipeline (`Metanorma::Document::Collection`, metanorma ≥ 3.6.17) — a
collection's site and publication PDF are graph outputs like any other.
The legacy `Metanorma::Collection` mechanism (`collection.yml`,
`metanorma.yml`, the collection compose/render steps) is gone from the
runner: nothing can fall back to it.

The pilot corpora the runner was developed against —
`1-site-manifest/`, `2-bipm-si-brochure/`, `2-bipm-si-brochure-includes/`,
`3-suma-iso-10303/`, `3-suma-iso-10303-smol-all/`, `3-suma-iso-10303-srl/`,
`4-pdfa-site/`, `5-iso-10303-2/` and `6-iho-s4/` — live
in [metanorma/mxg-pilot-data](https://github.com/metanorma/mxg-pilot-data);
clone it beside this repository (the commands below address the cases as
`../mxg-pilot-data/<case>/...`) and run a case with
`bundle exec mxg ../mxg-pilot-data/6-iho-s4/input.yml`.

The normative spec is `SPEC.md`; machine-readable schemas are in
`schemas/data-source.schema.json`, `schemas/processes.schema.json` and
`schemas/output.schema.json`. `COLLECTION-MODEL.md` is the reference for the
Metanorma document-collection model (`Metanorma::Document::Collection`) the
runner drives.

Terminology boundary: users author Metanorma document graphs in Selagraph,
AsciiDoc, Markdown, LaTeX, RST and other syntaxes; Ceradoc parses the chosen
syntax into the canonical document model, including the Metanorma flavor
**document profile** (the document scheme that determines what a Metanorma
document can and cannot contain); Metanorma/MXG consumes that parsed model
and profile and projects it into artifacts. The document profile belongs to
the Selagraph/Ceradoc layer, not to MXG: the shape of an MXG configuration
file is a **config document kind** (`data-source`, `processes`, `output`,
`config`), and `Config::Profile` (`site`/`theme`/`pdf`/`document`) is a
build profile reference. LutaML (`lutaml`/`lutaml-rs`) is the data-model
library and does not parse Selagraph document-profile syntax. See SPEC.md,
"Terminology and the document-graph pipeline".

The pilot corpora (in metanorma/mxg-pilot-data) are:

| directory | what it demonstrates |
|---|---|
| `1-site-manifest/` | a flat list of 68 documents from the SI Brochure suite |
| `2-bipm-si-brochure/` | SI Brochure en: source file → document model (ceradoc) → Metanorma XML → Metanorma HTML |
| `2-bipm-si-brochure-includes/` | SI Brochure en, the include layer: the 13 includes declared as sources; edoxen → Liquid → ceradoc → bipm document model → XML → HTML |
| `3-suma-iso-10303/` | nested part descriptors (ISO 10303 Parts 41–43), each with its Relaton record, document and `express:schema-manifest@1` schema source (`attach_to: _schemas`); the parts' documents and schema clause sets expanded from components; the collection site and complete-edition PDF through the document-collection pipeline (`smol-views.yaml`) |
| `3-suma-iso-10303-smol-all/` | SMOL all-parts collection: the ten part descriptors 41–47, 49, 50, 51 with schema sets and schema documents, the collection site and delivery expectations (`smol-expectations.yaml`) |
| `3-suma-iso-10303-srl/` | full SRL collection: 43 part descriptors from `collection-resources.yml`, schema sets and schema documents, SPA/static site, complete-edition PDF and delivery expectations (`srl-expectations.yaml`) |
| `4-pdfa-site/` | source-repository descriptors (`pdfa-documents`, `pdf-reference`); `NEEDS.md` and `DESIGN.md` — views, layouts, profiles, outputs, site, aliases |
| `5-iso-10303-2/` | glossarist concept roots, YAML data sources, generic Liquid templates (STEP Vocabulary); `processes.yml` — `glossarist.concepts`, `datastruct.data2text`, the ceradoc → metanorma XML → HTML chain |
| `6-iho-s4/` | a two-level collection of loose-leaf documents: S-4 → Parts A/B/C (nested `metanorma:collection@1` descriptors) → individually numbered Metanorma documents; every level's bibliographic record is a Relaton `relaton:bibdata@1` data source (`s4-bibdata`, `part-a/bibdata`, …); one `part` component expands over the parts; the collection graph drives the SPA site (left nav S-4 > Parts > Sections, right in-document contents, cross-document anchors routed) and the single complete-edition PDF (`s4-views.yaml`) |

The real source checkouts are `~/src/mn/bipm-si-brochure`,
`~/src/wt/iso-10303-mn-main`, `~/src/mn/mn-samples-pdfa`,
`~/src/pdf-association/spec-pdf-core`; the Edoxen data is
`~/src/edoxen/bipm-resolutions/resolutions` (`edoxen-model/models/*.lutaml`
is the LML model; `bipm-resolutions/resolutions/*.yaml` are the
`DecisionCollection` files). The IHO S-4 slice in `6-iho-s4/` is
self-contained (two booklets per part); its source of truth is
`metanorma/iho-s-4` (Ed 4.10.0, `~/src/wt/iho-s4-collection-graph`).

The ISO 10303 corpus truth is `metanorma/iso-10303` branch `mn/main`.
The `3-suma-iso-10303*` cases read the `~/src/wt/iso-10303-mn-main`
worktree (branch `feat/mxg-stack-mn-main`, `origin/mn/main` plus the
trailing-newline fix `196376eec1`). `main` is the Bitbucket mirror and
diverges by policy: it is not used and is never merged. The stale
`~/src/mn/iso-10303` checkout is not a build source.

The accepted syntax reference is the modspec demos the owner wrote:
`~/src/mn/collection-demo/modspec-demo/` (`adoc|markdown-{inline,ref,external,side-by-side}`,
`express-schema`, `user-schema`, `needs-provides`, `roles.yml`).

## Input definition (data source config) — settled

A collection's `input.yml`:

```yaml
schema_version: "1"
id: si-brochure
source_root: ~/src/mn/bipm-si-brochure     # where the source files live (optional)

data_sources:
  - {id: si-brochure-fr, file: sources/si-brochure/3.01/si-brochure-fr.adoc}
  - {id: si-brochure-en, file: sources/si-brochure/3.01/si-brochure-en.adoc}
  - {id: si-brochure-resolutions, root: sources/bipm-resolutions/resolutions, kind: edoxen:decision-collection@1}
```

- **`source_root`** declares where the source files live — in the config
  file, not on the command line: absolute or relative to the config file
  (`~` expands). `file:` / `root:` locations resolve against it, then
  against the config file's own directory (a file beside the config, e.g.
  a Liquid template, needs no `source_root`).

- **Every entry is a data source — a model.** Documents are models too: both
  are treated the same. There is no separate `documents:` key and no
  vocabulary-keyed (`edoxen:`) top-level key.
- Entry shape: `id` (in-graph identity) + source (`file:` a single file, or
  `root:` a directory of same-kind files) + `kind:` (a kind reference
  CURIE `namespace:name@version`).
- `kind:` is stated on the entry when the source does not declare it — a
  directory, a header-less format, and the SI Brochure adoc (its header
  carries `:docnumber:`, `:doctype:`, `:language:`, `:edition:`, titles, …,
  not a kind) — `{id: si-brochure-en, file: …, kind: file:metanorma+adoc}`.
  A source can self-declare instead: a model data file carries
  `$kind: modspec:suite@1`, an LML instance its type. Config never restates
  metadata.
- The Edoxen resolutions are a model data source, not a document: the
  `DecisionCollection` model is `{metadata: DecisionMetadata, decisions:
  Decision[]}`; `Decision` has `identifier: StructuredIdentifier[1..*]`
  (`prefix`, `number`), `kind`, `status`, `dates`, `urn`, `meeting`,
  `title`/`subject`/`message` (LocalizedString — `spelling: eng|fra` in the
  same file, so one root serves both languages).
- Per-document descriptor (demo shape): `schema_version`, `id`, `document:
  document.adoc`, plus a vocabulary-keyed model source `{root|file, kind,
  attach_to}` (e.g. `express: {file: schemas.yaml, kind: express:schema@1}`,
  `modspec: {root: requirements, kind: modspec:suite@1, attach_to:
  _requirements}`); `attach_to` is the clause anchor the model attaches to.
- No `position` in data sources — ordering is handled on the output side.
- **No YAML anchors / aliases / merge keys.**

## Fixed rules

- **`kind` — the model type.** `kind` is what something is — the type of the
  model node (think a file-model type, MIME-like; a processor ingests only
  the types its input port declares). The form is `{family}:{type}`:
  model families carry their schema version (`metanorma:document@1`,
  `metanorma:collection@1`, `edoxen:decision-collection@1`); the `file:`
  family holds file models — syntax types (`file:yaml`, `file:json`,
  `file:lml`, `file:adoc`, `file:xml`, `file:html`, `file:csv`, `file:xsd`,
  `file:exp`, …) and composed types `{family}:{type}+{syntax}`
  (`file:metanorma+adoc`, `file:metanorma+xml`, `file:metanorma+html`,
  `file:liquid+adoc` — a Liquid template over the adoc syntax, declared at
  the source file in `input.yml`: `kind: file:liquid+adoc`). `A+B` is one
  type: the atoms are orthogonal, no per-combination kinds. Every reference
  spells the key `kind:`; there is no separate `schema` key.
- **Metanorma XML is a target rendering model, not the model.** The models
  are Relaton LML models (`relaton:bipm@1` = `BipmBibliographicItem`, …),
  pubid identifier models (`Pubid::Bipm::Identifier` families: `si-brochure`,
  `mep`, `guide`, …; `Pubid::Iso::Identifier`), Edoxen LML models,
  glossarist, express. No `ext` (that is the XML serialization); no `docid`
  wrappers (identifiers are specified by pubid fields); relations
  (`equivalent-to`), not `variant`; metadata is `relaton:bipm` / the
  Relaton overlay, not `bibdata`.
- All inputs are **explicitly declarative**: what type they are, what model
  schema they adhere to, what they provide — never inferred from a filename.
- Paths are relative to the config file.
- Listing a `input.yml` as a data source file with
  `kind: metanorma:collection@1` means that folder's descriptor is a nested
  data source (3-suma, 4-pdfa); nested data source ids are qualified
  `<descriptor-id>/<child-id>`.

## Data declaration, artifact definition, workflow

1. **Data declaration** (static) — makes data available with proper metadata
   in the graph: the `data_sources:` entries of `input.yml` and the model
   kinds in the model graph (`metanorma:document@1`,
   `edoxen:decision-collection@1`, …). It declares; it builds nothing.
2. **Artifact definition** — what is created as output: an `outputs:` entry
   (a document, a site, rendered adoc/md, a diagram …) bound to an engine
   and a destination.
3. **Workflow** — the process from graph to artifact. A workflow is a series
   of **steps**; each step takes **input**, **args**, produces **output**,
   and calls a **method** on a **processor** (`processor: metanorma`,
   `method: compile`). Every input and output is a graph kind — a step's
   output is a named **target**, reused as a later step's input.

The workflow is a model-driven graph. A **target**
is the name of a graph node — a typed information unit: a data-source model
declared in `input.yml`
(id, kind and location `file:`|`root:`) or a target a step produces —
declared in `models:` with its kind and named by the step's `output`. Every
input a step names must already be a target: declared in `input.yml` (a
source file declares its kind and location there) or produced by another
step. From an artifact definition walk back to the target it requires, find
the step whose `output` is that target, then the targets its input ports
require — back to the data declarations (the build path) — then run the
path forward. `plan` is the resolution without execution; `build` runs the
resolved steps.

**Types come from the processor method.** A processor (`metanorma`,
`ceradoc`, `lutaml`, …) is a named tool with methods (`html`, `parse`,
…); each method declares its interface — the CWL shape of a typed process:
its named input ports with the graph kind each accepts, its single output
port with the graph kind the produced target has, and the `args` option
schema. A workflow step names `processor` + `method`, binds each input port
to a target by name (`document: si-brochure-en-document`), names the target
its `output` produces (`output: si-brochure-en-html`), and may pass `args`;
the kinds are the method's, never restated at the step.
`validate` / `plan` type-check every edge before anything runs: a target
whose declared kind differs from the method's output kind, an input target
of the wrong kind, an unknown port, an unknown kind, or a cycle is a typed
error.

`processors.yml` is the processor catalogue — every processor, its methods,
and each method's input ports (kinds), output port (kind) and `args` option
schema.

**The data declaration types the graph roots.** The input kinds are fixed
once, at the data declaration: by the data-source entry's `kind:` (user
declaration — the only route for a directory or a header-less format), or by
the file's own declaration read from its content (an adoc header
`:type:` + `:kind:`; a model file's `$kind:`; an LML `instance … < Type`),
with user namespaces binding custom LML schemas (`namespaces: {iho: ./data/}`
→ `iho:validation-check@1`). A source that neither declares nor is declared
is a typed error — nothing is inferred from a filename. From these roots
every workflow edge is type-checked.

## Model sources — the models the graph carries

The graph carries the coarse model, not the rule detail: a document has
sections and blocks, a bibliographic item, an identifier, a label style, a
diagram source, the plugin models. Rule schemas (DocumentStyle numbering /
xref / placement rules, citation styles) stay inside their model and are
never graph nodes.

| model | graph kind references | defined in |
|---|---|---|
| document model — sections, blocks, terms | `ceradoc:document@1` (the ceradoc CoreModel document — what `ceradoc.parse` / `ceradoc.incorporate` produce); `metanorma:document@1` (standoc document model); content objects `metanorma:section@1`, `metanorma:annex@1`, `metanorma:paragraph@1`, `metanorma:block@1`, `metanorma:clause@1`, `metanorma:figure@1`, `metanorma:table@1`, `metanorma:formula@1`, `metanorma:key@1`, `metanorma:math@1`, `metanorma:svgmap@1`, `metanorma:svgmap-target@1` | `~/src/mn/standoc-models/standoc/models/**/*.lml`, `~/src/mn/standoc-models/<flavour>/models/*.lml` |
| terms / concepts | `glossarist:managed-concept@3`, `glossarist:concept@3`, `glossarist:designation@3`, `glossarist:concept-system@3`, `glossarist:concept-source@3` | `~/src/glossarist/concept-model/models/**/*.lutaml`; `schemas/v3/*.yaml`; `ontologies/*.ttl` |
| bibliographic item | `relaton:bibitem@1` (`BibliographicItem`), `relaton:bibdata@1`, `relaton:bibindex@1` (`BibliographicIndex`); per flavour `relaton:bipm@1` (`BipmBibliographicItem`) | `~/src/relaton/relaton-models/relaton/models/*.lml`, `<flavour>/models/*.lml`, `citation/models/BibliographicIndex.lml` |
| identifier | a URN (e.g. `urn:bipm:v1:bipm:si-brochure:9:3.01:2024`) or a printed document number; `pubid:{flavor}` — e.g. `pubid:bipm@2`; `pubid:pfs@1` | `~/src/pubid/pubid-grammar/grammars/<flavour>.parg`, `definitions/*.pfs` |
| label style profile (autonumbering) | `ladl:label-style@1` — one LADL profile inserted in a Metanorma document | `~/src/kaleidl/kaleidl/lib/kaleidl/label_style.rb`; `spec/fixtures/iso_iec_label_style.lml` |
| diagram source | like plantuml — a file path (a mermaid file, a plantuml file, …); `etassia` renders it to SVG | `~/src/etassia/` |
| plugin models | `file:yaml` / `file:json` / `file:csv` (JSON / YAML / CSV data), `openapi:document@3.x`, `asyncapi:document@2`, `asyncapi:document@3`, `express:schema@1` (`.exp`), `lml:document@2`, `uml:model@2` (QEA / XMI / LUR), `xsd:schema@1.x`, `jsonschema:dialect@2020-12`, `gml:dictionary@3.2`, `glossarist:managed-concept@3` | `~/src/mn/metanorma-plugin-*` |

- **document model** — standoc `StandardDocument` → sections (`clause`,
  `annex`), blocks (`paragraph`, `figure`, `table`, sourcecode, …), terms,
  metadata; a formula is a `metanorma:formula@1` block whose math is inline
  stem / MathML (`metanorma:math@1`) or an external MathML file; the flavour
  overlay (`bipm`, `iso`, …) is the schema that realises
  `metanorma:document@1`.
- **terms / concepts** — the Glossarist concept model
  (`~/src/glossarist/concept-model`): `ManagedConcept` → `Concept` →
  `Designation`s, `ConceptSystem`, `ConceptSource`; LUTAML source of truth
  with JSON Schema (`schemas/v3`) and OWL/SHACL/JSON-LD ontologies.
- **bibliographic item** — `BibliographicItem` (`relaton:bibitem@1`), its
  `bibdata`, and the `BibliographicIndex` (`relaton:bibindex@1`); the
  flavour overlay (`bipm` → `BipmBibliographicItem`).
- **identifier** — the graph's identifier is the URN
  (`urn:bipm:v1:bipm:si-brochure:9:3.01:2024`) — canonical, language/form
  neutral; a printed document number can be given instead and parsed by
  `pubid:{flavor}` (e.g. `pubid:bipm@2`) against the PubID Format Schema
  `pubid:pfs@1` into structured fields. The identifier families
  (`si-brochure`, `mep`, `guide`, …) are that parse's implementation, not
  graph kinds.
- **label style profile** — the LADL (MN 112) profile inserted into a
  Metanorma document; the engine assigns labels to the content tree
  (autonumbering replaces manual numbering).
- **diagram source** — `etassia` is like plantuml: a diagram is a file path
  (a mermaid file, a plantuml file, …) given at the document position; the
  engine renders it to SVG.
- **plugin models** — the `metanorma-plugin-*` source models (json, yaml,
  openapi, asyncapi, exp, lml, qea, xmi, xsd, jsonschema, gml, glossarist,
  …), each rendered through a template: into text (adoc/md), or into a JS
  output model that is presentable.
- **custom LML schemas + data** — a user-defined LML schema (`models
  IhoS102Check { class ValidationCheck { … } }`) is a schema reference via a
  user namespace (`namespaces: {iho: ./data/}` → `iho:validation-check@1`);
  its LML data (`instance S158Checks { type ValidationChecks … }`) is a data
  source. E.g. IHO S-102:
  `~/src/mn/S-102-Product-Specification/sources_S158/1.0.0/data/iho_s102_check.lml`
  (schema) + `data_s102_check.lml` (data).
- **generic Liquid** — a Liquid template over a model renders to text
  (adoc/md) in the output graph (`template` engine); the in-document form is
  the `[lutaml_data]` / `[data2text]` block carrying a Liquid template
  (IHO S-102 clause 10).

The plugin model sources and their document blocks:

| plugin | block / macro | model | processor.method |
|---|---|---|---|
| lutaml | `lutaml_express` | EXPRESS `.exp` | `lutaml.express` |
| lutaml | `lutaml_diagram` | LutaML-UML `.lutaml` | `lutaml.diagram` |
| lutaml | `lutaml_ea_xmi`, `lutaml_klass_table`, `lutaml_enum_table` | Enterprise Architect XMI | `lutaml.ea-xmi` |
| lutaml | `lutaml_ea_uml` | Enterprise Architect UML (XMI, QEA, LUR) | `lutaml.ea-uml` |
| lutaml | `lutaml_gml_dictionary` | GML dictionary | `lutaml.gml-dictionary` |
| lutaml | `lutaml_xsd` | XML Schema | `lutaml.xsd` |
| lutaml | `lutaml_jsonschema` | JSON Schema | `lutaml.jsonschema` |
| lutaml | `lutaml_data` | LutaML data | `lutaml.data` |
| datastruct | `data2text` / `yaml2text` / `json2text` | JSON / YAML | `datastruct.data2text` |
| openapi | `[openapi,path=…]` | OpenAPI document | `openapi.document` |
| asyncapi | `[asyncapi,path=…]` | AsyncAPI document | `asyncapi.document` |
| glossarist | `[glossarist,…]`, `glossarist::render[]` | Glossarist concepts | `glossarist.concepts` |
| plantuml | `[plantuml]`, `plantuml_image::…[]` | PlantUML diagram | `plantuml.diagram` |
| etassia | `[plantuml]`, `[sirena]`, `plantuml_image::…[]` | PlantUML / Sirena diagram (SVG) | `etassia.render` |

The `metanorma-plugin-*` processors are rewritten as graph processes in this
framework: each block/macro is a processor method (above: `processor` +
`method`) with `input` → `args` → `output`; its Liquid template is a
`template` output.

### Plugin subsystem — `lib/next_graph/plugins/`

The plugin features live in mxg, not in the `metanorma-plugin-*` gems. Each
model/tool family is one plugin under `lib/next_graph/plugins/`:

```
lib/next_graph/plugins.rb              # NextGraph::Plugins: registry, Context,
                                       #   single ceradoc before_parse/after_parse
                                       #   hook pair (Plugins.install!)
lib/next_graph/plugins/plugin.rb       # Plugin base class
lib/next_graph/plugins/context.rb      # per-parse Context (base_dir, docfile,
                                       #   shared attributes, state(plugin))
lib/next_graph/plugins/registry.rb     # Registry over FAMILIES
lib/next_graph/plugins/<family>.rb     # family class < Plugin
lib/next_graph/plugins/<family>/...    # pure family implementation
```

A family subclasses `NextGraph::Plugins::Plugin`, declares
`plugin_name`/`processor_names`, and overrides:

- `preprocess_source(text, context)` — rewrite the source before ceradoc
  parses it (expands the plugin's own directive grammar into AsciiDoc);
- `postprocess_core(core, context)` — transform the parsed CoreModel
  (typed inline expansion, e.g. LutaML model references).

`Plugins.install!` registers one `before_parse` and one final `after_parse`
ceradoc hook; the registry runs every family in `FAMILIES` order (families
with a lower `priority` run first). Parse entry points wrap their parse in
`Plugins.with_context(base_dir:, docfile:)` so the hooks run with the source
context (the Metanorma document builder's source context is picked up
automatically); a driver that resolves includes after the parse passes
`defer_postprocess: true` and runs the final pass with
`Plugins.postprocess_core(core, :asciidoc, final: true)`. Plugin code never loads
Asciidoctor and never parses document syntax itself: ceradoc owns the
document grammar; the plugin only expands its own directives and returns
typed model data. Families reuse pure engine libraries (lutaml-model,
lutaml-openapi, glossarist, …) directly, without the legacy Asciidoctor
extension wrappers.

Any of these can itself be a data source — `{id, file, kind}` with the
kind reference (`kind: file:yaml`, `kind: ladl:label-style@1`,
`kind: openapi:document@3.1`, …).

### Sub-graph sources — ceradoc, expressir

Two producers yield a sub-graph that carries model and document text together:

- **ceradoc** — document text + resolved models: parse the AsciiDoc into the
  document model — inner sections, blocks, figures — plus the bibliography
  models (bibdata, bib items), the resolved references (catalog edges), the
  `metanorma-plugin-*` LutaML models resolved into the text (express, xsd,
  jsonschema, gml, UML/XMI/QEA, …) and data (YAML/JSON via the datastruct /
  `lutaml_data` plugins); include resolution and `embed::` adoption run over
  it; the source graph records file nodes, include edges, model digests.
  Processor method: `ceradoc.parse`.
- **expressir** — models + embedded document text: parse EXPRESS →
  schema → entity → attribute tree where `remarks` / `remark_items` carry
  AsciiDoc text interleaved in the model (rendered by the
  metanorma-plugin-lutaml express remark adapter).
  Processor method: `expressir.parse`.

**The graph is fully normalized.** Whatever the source — document text
(ceradoc), EXPRESS (expressir), a plugin model, an LML instance, a label
style, a diagram, a data table, a bibliographic item, an identifier — the
graph object is the same shape: `id, kind, content, attributes,
children, attach_to, needs, provides, provenance`. Because every node is
normalized to that one interface, traversal, the needs × provides
cross-reference join, the type check and the workflow steps work on every
kind the same way.

## Workflow and output definition — settled

Beside its data-source `input.yml`, a collection has `processes.yml` — the
workflow (`models:` the model graph, `processes:` steps) — and `output.yml`
— the output definition (`outputs:` artifact definitions — process
instances over the `files.write` engine). See
`../mxg-pilot-data/2-bipm-si-brochure/processes.yml` and
`../mxg-pilot-data/2-bipm-si-brochure/output.yml`. They name data sources by `id` only — never a source file.
The flow:

```
model graph → processes → outputs
```

**1. `models:` — the model graph (produced targets and kinds).** The
targets the workflow produces, each with its `kind` (`ceradoc:document@1`,
`file:metanorma+html`, …), optional `attributes`, `aliases`
and `children`. The data-source models — the graph roots — are declared in
`input.yml` only: `id` is the target name, `kind` the model kind, `file:` /
`root:` its location. Every node carries a `kind` — there is no separate
`schema` key. The model kind is what make/rake cannot express: a target has
a kind, every port accepts a kind, and `validate` checks the two agree.

**2. Graph first — ceradoc and its includes.** A document source is a
`file:metanorma+adoc` data source: ceradoc parses the adoc and resolves
its `include::` directives into one source-file graph node — sections,
blocks, bibliography, and its native `needs`/`provides` read out of the
content. For
`si-brochure-en.adoc`: 13 direct includes over 62 files (the seven body
sections, the bibliography, appendix 1 body → 45 `sections-a1-en/*`,
appendix 2 and 3, appendix 4 body → 3 `sections-a4-en/*`, acronyms), giving
260 sections, 22 tables, 1 image, 115 bibliography entries, 36 footnotes,
252 cross-references, 1657 stem elements; 148 unique anchor targets and 4
bibliography ids needed, 270 anchors provided. The 103 anchor needs with no
provide in the document are the CGPM/CIPM decision citations (`CR2018-1`,
`CGPM_MET_26`, `PV57_5`, …) — the Edoxen DecisionCollection annex content
is what supplies them.

**3. `processes:` — the workflow steps.** Each step declares `id`,
`processor`, `method`, `input`, `output` and optionally `args`; `needs` and
`provides` are native attributes of the graph node, not declared. A step is
a step and an output is an output: `id` is the step's own identity, `output`
names the target the step produces.

- `id` — the step id (unique among the steps); a target name refers to a
  model — the two never collide.
- `processor` — the processor name (`metanorma`, `ceradoc`, `lutaml`, …).
- `method` — the method called on that processor (`html`, `parse`, …);
  each method is a typed process with input ports, one output port and an
  args schema.
- `input` — map port → target name: the target the port requires — a
  data-source model from `input.yml` or a target a step produces (its
  `output`). A list is an array of target names (e.g. `includes:`). The
  port's kind is the method's declaration — the step does not repeat it.
- `output` — the target name the step produces (rake/make-style: a target is
  the name of the thing being built) — not the step id. Its kind is the
  method's output port and is declared once in `models:`. A target may be
  composed of several steps (several processes): the steps chain through
  their named outputs, each step with its own id.
- `args` — validated by the method's option schema; omitted when empty
  (no empty maps or lists are encoded).
- Nothing is an input unless it is a target: a data source declared in
  `input.yml` (kind + location) or a step's `output` declared in `models:`.

`models:` in `processes.yml` is the model graph: the targets the steps
produce, each with its kind (`si-brochure-en-document:
ceradoc:document@1`, `si-brochure-en-html: file:metanorma+html`, …). The
data-source targets are declared in `input.yml` only — id = target name,
kind, location. The model kind is what make/rake cannot express: a target
has a kind, every port accepts a kind, and `validate` checks them. An
artifact output file already has a model name (its target) and a
destination path; an input may name the target (back-resolvable to its
producer) — only the model reference supports target back-resolution.

**`needs` and `provides` are native attributes of the graph node — input and
output alike.** Every node carries them (`metanorma:needs@1` — what it
references: anchor-ref, bib-ref, …; `metanorma:provides@1` — what it
anchors), declared on the graph object interface alongside `content`. The
values come from the node's own content: parsing an adoc section yields its
anchors as `provides` (heading `[[id]]` → clause anchor) and its
xrefs/citations as `needs` (`<<anchor>>` → anchor-ref, `<<bib,clause=123>>`
→ bib-ref) — counts and targets read out of the document; the step never
declares them. The runner reads them out of ceradoc's needs/provides view
(`document_needs_provides`): the shared reference classes
`MetanormaProcessor::Anchor` and `MetanormaProcessor::BibEntry` — a need
and its provide are `InformationNodeNeed` / `InformationNodeProvide` roles
over the same reference class — deduplicated typed instances; the parse
target's `document.json` records the counts (`si-brochure-en`: 148 anchor
needs, 6 bib needs, 270 clause anchors). So the join is direct: a need with
no matching provide in the graph is a missing cross-reference in the
artifact — reported as an unresolved diagnostic, never silently dropped.

Because every node answers both attributes, **any node can be interrogated**:
what does it need, what does it provide — the uniform debugging surface across
node kinds (an unresolved need names the missing target; a provide names the
anchor it exposes; the needs × provides join shows where a reference breaks).

**4. `outputs:` — artifact definitions.** An output is a process instance
over a graph processor method — the same Processor interface as a workflow
step:

```yaml
# processors.yml — the files engine is a processor like any other
  - name: files
    description: The files engine — write the input file model at the destination as it is.
    methods:
      write:
        description: Write the input file model's file at the destination as it is.
        input:
          model:   {kind: [file:adoc, …, file:metanorma+xml, …], description: the file model to write}
        output:
          artifact: {kind: [file:adoc, …, file:metanorma+xml, …], description: the written file model}
        args:
          destination: {type: path, description: directory to write the file into}

# output.yml
outputs:
  - id: si-brochure-en-html
    processor: files
    method: write
    input:
      model: si-brochure-en-html      # a declared port of files.write
    args:
      destination: si-brochure-en
```

`validate` checks an output exactly like a step: the processor and method
exist, every declared input port is bound to a target whose kind the port
ingests, and every arg is declared by the method's args schema.

`mxg` — next-gen model composition graph — is the reference runner (Thor
CLI): `bundle exec mxg CONFIG... [--out-root DIR] [--target NAME...]
[--check]` (the root `Gemfile` pins the mxg stack branches listed in
`MXG-STACK.md`, plus `ceradoc` and `thor`). A CONFIG is a deliverable/output file (e.g.
`output1.yml`) or an `input.yml`. A config file's `include:` list composes
other config files relative to it — its declarations (data sources,
models, processes, outputs) are unioned into one graph, so `output1.yml`
and `output2.yml` can include the same shared `input.yml` (and a parent
deliverable can include another deliverable's config as a dependency graph).
An `input.yml` root with no `include:` picks up its sibling `processes.yml`
/ `output.yml` (the single-config default). The command type-checks every
edge against `processors.yml` and `models:`, then resolves the requested
outputs: `--target` takes an artifact id or a target name (space-separated
after one flag); from a target find the step whose `output` is it, then the
targets its inputs name, back to the data declarations — the
dependency-ordered DAG is printed (`plan: a -> b -> c`) — runs only the
DAG's actions and writes the artifacts. `--check` prints the plan and stops.

The class layer is in `lib/next_graph/`: `GraphObject` (the graph object
interface — id, kind, content, attributes, children, attach_to, needs,
provides, provenance; needs/provides are typed `InformationNodeNeed` /
`InformationNodeProvide` roles over a shared `GraphReference` entity — the
Metanorma referenceable classes `MetanormaProcessor::Anchor`,
`MetanormaProcessor::BibEntry` are used on both sides, defined by the
Metanorma processor), `GraphInput`, `GraphTarget`, `GraphProcess`,
`Processor`, `ProcessorMethod`, `ProcessorInput`, `ProcessorOutput`,
`ProcessorMethodArgument`, `GraphOutput`, `GraphResolver` (owns the graph; `dag` resolves
the requested outputs to a `GraphDag`), `GraphValidator` (type-checks) and
`Build`. `GraphKind` / `GraphKinds` are the information-unit definitions
loaded from `models.yml` — `validate` rejects any kind not defined there.
`ProcessorMethod#resolve_args` fills the declared arg defaults and
`validate` checks every given arg against the declared type.

Every processor has its own class (`processors/`: `CeradocProcessor`,
`LiquidProcessor`, `MetanormaProcessor`, `FilesProcessor`, …) and every
processor method its own action class (`actions/`: `CeradocParse`,
`CeradocIncorporate`, `LiquidRender`, `MetanormaHtml`, `FilesWrite`, …),
one class per file; the processor class lists its action classes, so the
executor selects the action class by the processor object — not by a string
switch.

A `GraphDag` is the resolved DAG: one `GraphDagNode` per target — the
target, the process that produces it and the target names its input ports
require — in dependency order; a data-source target is a leaf node with no
process. The `GraphExecutor` runs the DAG: for each node it binds the
process's input ports to the models in the `GraphStore` (the target store —
every built `GraphModel` kept by target id), calls the action class
(`GraphProcessAction` — the process instance, its resolved `GraphPortValues`
and the `GraphWorkspace` are passed in; `#call` returns the produced
`GraphModel`) and stores the produced model. Artifacts (`output.yml`) are
output process instances run through the same action classes by the same
executor.

The model graph is the `GraphModelGraph` over the `GraphStore` — the
semantic layer. `GraphLinker` performs the needs × provides join over it:
every node's needs are matched against every node's provides — the need's
`reference` and the provide's `reference` must be the same `GraphReference`
class and id; matched needs become `ResolvedNeed` instances (an
`InformationNodeNeed` satisfied by an `InformationNodeProvide`: need,
provide, source node, provider node), unmatched needs
become `GraphUnresolvedNeed` diagnostics. The result is a
`GraphResolution` (`resolved`, `unresolved`, `resolved?`,
`unresolved_counts`); the run prints
`link: N resolved, M unresolved needs`. A need with no matching provide is
a missing cross-reference — a diagnostic, never silently dropped.

### Model-driven graph processing

next-graph is a model-driven graph processing system, not a build system:
information units are typed models and the contract between processes is
the typed port, not a file path.

1. **Information units** — every node is a model of a kind defined in
   `models.yml` (`GraphKind` / `GraphKinds`).
2. **Process contracts** — a processor method declares named input ports
   (kinds), one output port (kind), and an `args` schema (types, enum
   values, defaults); a step or output is a process instance binding its
   ports to targets; `validate` checks every edge and every arg.
3. **Graph** — the resolved `GraphDag` is executed by the `GraphExecutor`
   through the processor action classes; every built model is kept in the
   `GraphStore`, and the `GraphModelGraph` is the built graph.
4. **Link** — the `GraphLinker` joins needs against provides across the
   model graph; `GraphResolution` carries the links and unresolved-need
   diagnostics.
5. **Materialize** — outputs (`output.yml`) are output process instances
   projecting graph models to artifacts (`files.write`).

### The output graph

The output graph is the process graph of `processes.yml` + `output.yml`
(`models → processes → outputs`). Every node — a model target — is typed by
its kind; a processor method's input port ingests only the kinds it
declares. The `files` processor (`files.write`) is the output engine: its
`model` port takes a file model and the `destination` arg names the
directory to write it into.

### SI Brochure — the driving case

`../mxg-pilot-data/2-bipm-si-brochure/` processes the English brochure
(`si-brochure-en.adoc`) through three explicit stages — source file,
ceradoc document model, Metanorma HTML:

```
target                   produced by          kind
si-brochure-en           input.yml            file:metanorma+adoc
si-brochure-en-document  ceradoc.parse        ceradoc:document@1
si-brochure-en-html      metanorma.html       file:metanorma+html
→ files engine (output.yml) → si-brochure-en/
```

- `input.yml` — one data source `si-brochure-en` (`kind:
  file:metanorma+adoc`); its header declares the document's own
  metadata (`:docnumber:`, `:edition:`, `:language:`, `:doctype:`,
  `:mn-document-class: bipm`, `:mn-output-extensions: xml,html,pdf,rxl`, …).
- `si-brochure-en-document` (`ceradoc:document@1`) — `ceradoc.parse` on
  the target `si-brochure-en`: the adoc parsed, its `include::` directives
  resolved (13 direct includes; 62 files; 260 sections; needs and provides
  read out of the content) → the ceradoc document model.
- `si-brochure-en-html` (`file:metanorma+html`) — `metanorma.html` on
  `si-brochure-en-document`: the Metanorma HTML document compiled directly
  from the document model (no XML written out).
- `output.yml` — one `files` artifact writes the HTML at
  `si-brochure-en/`.

Run it — the reference runner `mxg` type-checks the graph against
`processors.yml`, then runs the steps:

```
bundle exec mxg ../mxg-pilot-data/2-bipm-si-brochure/input.yml
```

(The root `Gemfile` pins the mxg stack branches listed in `MXG-STACK.md` and
`ceradoc`.)

Result: `../mxg-pilot-data/2-bipm-si-brochure/si-brochure-en/si-brochure-en.html`
(1.6 MB) and `.xml` (1.5 MB); intermediate target outputs stay in
`../mxg-pilot-data/2-bipm-si-brochure/build/targets/<target-name>/`.

Both metanorma steps pass `args: {validate: false}`: the compile method
declares `validate` (default true) and metanorma's validation gate reports
108 `RELATON_2` errors (`Attribute 'person' not found in
Relaton::Bib::Contributor` — a relaton contributor shape mismatch in this
environment) plus 2 `STANDOC_43` warnings on this document. With `validate:
false` the compile runs (the gate is skipped; the stage-1, XML and HTML
outputs are produced).

#### The include layer — `2-bipm-si-brochure-includes/`

The second configuration handles the second layer of `si-brochure-en.adoc`
explicitly: the first level (the root adoc) is declared as a source file,
and its 13 `include::` targets are declared as data sources:

- 12 are plain AsciiDoc source files (`sections-en/*`, `sib-a4-en-body.adoc`);
- Annex 1 (`sib-a1-en-body.adoc`, Decisions of the CGPM and the CIPM) is the
  Edoxen DecisionCollection — the edoxen model rendered to AsciiDoc text by
  a Liquid template, then parsed by ceradoc:
  `edoxen model → liquid.render → adoc text (file:metanorma+adoc) →
  ceradoc.parse → document model`;
- the root document is parsed with `resolve_includes: false` (its
  `include::` directives stay as the sites); `ceradoc.incorporate` splices
  the 13 include documents in include order → the bipm document model
  (`standoc:bipm-standard-document@1`) → `metanorma.html` → HTML;
- the Liquid template `annex-1-en-body.adoc.liquid` is declared in
  `input.yml` as a data source (`kind: file:liquid+adoc` — the composed file-model
  type: a Liquid template that generates AsciiDoc) and is an input port of
  `liquid.render` (`template:`), not an arg — every file is declared in the
  config. The liquid processor declares the contract itself: a model +
  `file:liquid+adoc` template in, adoc (`file:metanorma+adoc`) out — no
  format arg; a `liquid+md` template would be the same processor with the
  other atom;
- the composed model is serialized to AsciiDoc by `ceradoc.incorporate`
  (`build/targets/si-brochure-en-document/si-brochure-en.adoc`) and that is
  what `metanorma.html` compiles — the Liquid-rendered Annex 1 reaches
  the HTML (unlike the checked-in annex files).

Run it: `bundle exec mxg ../mxg-pilot-data/2-bipm-si-brochure-includes/input.yml`
(its `source_root:` is `/tmp/bipm-src` — a source root whose `sources/`
holds both the brochure sources and the `bipm-resolutions` checkout) →
`build: ok`, `../mxg-pilot-data/2-bipm-si-brochure-includes/si-brochure-en/si-brochure-en.html`.

## Components and expansions — parameterized subgraphs

A workflow shared by the members of a collection (its parts) is written
once as a **component** — a parameterized subgraph with typed input ports,
local models, local steps and named output ports (`components/*.yml`,
included by `processes.yml`) — and instantiated per member by an
**`expansions:`** declaration. The member descriptors decide the members and
their sources; no per-part workflow blocks are repeated.

```yaml
expansions:
  - id: parts
    component: part
    members: [part-a, part-b, part-c]
```

- Every local target and step is qualified `<expansion>/<member>/<local>`
  (`parts/part-a/parsed-documents`); `$in.<port>` is the target bound to a
  component input port, `$expansion.<id>.<port>` every target of an
  expansion output port.
- **Member binding by convention**: an unbound port `<port>` binds by id to
  the member's own child `<member>/<port>` (`bibdata` → `part-a/bibdata`);
  when the member has no child of that name it binds the member's sources of
  the port's declared kind — the single match, or the list when several
  (`documents` → every `file:metanorma+adoc` source of the part).
- An output port names a local target, or `$in.<port>` to expose the bound
  input itself: `$expansion.parts.bibdata` yields every member's record and
  `$expansion.parts.html` every member's compiled HTML set, in member order.

## Collections — the Metanorma document-collection pipeline

A collection is its descriptor tree plus one rendering configuration; the
runner builds the collection graph and drives
`Metanorma::Document::Collection::Pipeline` (metanorma ≥ 3.6.17,
`lib/metanorma/document/collection/`) to render it. Nothing of the legacy
`Metanorma::Collection` remains.

**Structure and records.** The nested descriptors (SPEC §1.5) are the
collection structure — S-4 → Parts A/B/C → leaf documents — and every level's
bibliographic record is a Relaton model data source (`relaton:bibdata@1`):
`s4.bibdata.yaml` at the root (`s4-bibdata`), `part-a.bibdata.yaml` in each
part (`part-a/bibdata`). There is no manifest and no order attribute: the
descriptor order is the structural order, the records carry the identity
(identifiers, titles, editions, dates), and the documents carry their own
numbers and anchors.

**The collection graph** (`metanorma.collection-graph`, kind
`metanorma:collection-graph@1`) is a `Metanorma::Document::Collection::Graph`
built by `MetanormaProcessor::CollectionGraph`
(`lib/next_graph/processors/metanorma/collection_graph.rb`) from the root
record (`bibdata`), the parts' records (`parts`) and each part's parsed
document set (`documents`, the ceradoc document models):

- nodes follow the collection model's spine — `publication` → `edition` →
  `part` → `section` → `clause` — joined by ordered `contains` relations
  (`role: edition | part | section | clause | subclause`); a part with a
  single document (an ISO 10303 part) *is* that document and carries the
  payload itself;
- a leaf document is a `section` node: its number comes from its title
  (`Section 100 - General` → `100`), its `payload.ref` is the leaf's target
  id (`part-a/a-100`), its source binding the adoc path; its anchored
  headings are `clause` nodes (`metadata.anchor`, `metadata.model_id` — the
  source document model element's id, the fragment locator for clause pages
  — the anchor as an identity alias, heading level, part, section, source
  order);
- the edition node carries the edition (`Edition 4.10.0`), not the
  publication's long title again; a part with a part number is titled
  `Part A: <main title>`.
- identity: `identity.canonical` is `urn:collection:<collection>[:part:a][:section:100][:clause:A-101]`,
  shared by locale variants; node ids carry the locale (`part-a-section-100-en`);
  variants carry edition, locale, language, script, stage.

**The rendering configuration** (`s4-views.yaml`, `smol-views.yaml`; a
`RenderingConfiguration`) is a data source like any other: `collection` and
`edition` scope the graph; `views` select entries by kind — `ancestor_kinds`
and `depth` narrow the clause/schema grain (the SMOL `site-pages` view
selects `publication`, `part` and `clause` at depth 3: the top-level
clauses, i.e. the EXPRESS schema pages, of each part document); `layouts`
map entries to envelopes (one per route, or grouped by the edition root for
the publication PDF); `profiles` name the site and PDF profiles — the site
profile's source is the flavor
(`source: flavor`, `options: {flavor: iho}`: metanorma-iho's own
`data/iho/` package — `site.yaml`, `theme.yaml`, `assets/` — is the brand,
palette, typography and label source of the site, exactly as its XSL is the
print design); the PDF profile's `stylesheet` option names the XSL
(`gem:<gem>/<path>` resolves inside an installed gem); `outputs` bind kind +
view + layout + profile + destination (`site_spa`, `site_static`,
`complete_edition`); `site` carries the base URL and start route.

**Compiling the leaves** (`metanorma.compile-documents`, `metanorma.html`).
Both compile exclusively through the ceradoc model front end
(`Metanorma::Compile` `frontend: "model"`). A source whose include tree
stays inside the document directory
compiles as the original file — the model front end resolves those includes
itself, as the production `SourceCompiler` does — so compile errors of the
original are reported as such. Only a source whose include tree leaves the
document directory (the compile's include jail) compiles from the
ceradoc-resolved document model serialized beside the outputs — and only
after the **fidelity gate**:
parse → serialize → parse must give the same ceradoc document model
(`Ceradoc::Fidelity`), so the ceradoc#727 losses (tables, block titles,
bibliography anchor punctuation, inline markup, slug ids) cannot reach
compiled output; a document failing the gate is a step error naming the
constructs that changed. A flat source (a preprocessed document, a
generated schema document) compiles as it is. Relative assets (`imagesdir`,
image targets) resolve against the directory of the document the compiled
file derives from (`source_path`), never the step directory: the
preprocess step and the serialized compile copy rebase the header's file
references (the `imagesdir`, the LutaML express index) to absolute paths
against that directory.

**Semantic XML is lazy and opt-in.** `metanorma.compile-documents` compiles
each document to HTML only by default; with the core lazy semantic XML front
end the semantic XML document is not serialized or written unless `xml` is
actually requested. A build requests it with `--ext html,xml` (or `--ext
xml`), a step's `args: {extensions: "html,xml"}` in the process
configuration, or a document's declared extensions (the schema templates'
`:mn-output-extensions: xml,html` / `xml`); the standalone `metanorma.html`
step requests HTML only. The collection graph, site, PDF, lineage and parity
steps consume the parsed models or the compile's `presentation.xml`, never
the semantic `document.xml`, so HTML-only collection builds skip it.
Presentation XML is still produced implicitly for HTML and is recorded on
each compiled leaf (`presentation_xml`) for the collection payloads.

**The outputs.** Each is a step over the graph, the configuration and the
parts' compiled HTML sets (`$expansion.parts.html`):

| step | what it does | kind |
|---|---|---|
| `metanorma.collection-site` | `Pipeline.load(configuration:, graph:)` with `builder_options: {payloads:, payload_roots:}` — each leaf's typed Metanorma document model (carried by the compile step, else loaded from its presentation XML; keyed by the leaf's target id). The whole document root is the payload; every selected view entry's page content is a **fragment payload** of that node inside the model tree (the sectionsplit replacement): a clause/section entry is located by authored anchor, `metadata.model_id`, number or title and rendered with the document root as context — no rendered-HTML slicing. The explicit `payload: sections` arg keeps the legacy sections slice. `build(output: site_spa)`: the site model renders every entry's content from the model with the flavor's HTML engine, indexes the nested anchors and rewrites cross-document links to `route#anchor`, resolves model image assets (relative from the payload root; model-absolute sources emitted under a content-addressed path), extracts the in-document headings for the right-hand contents (a fragment page's h1 included), builds the navigation tree from the entries' breadcrumbs (S-4 → Parts → Sections) or the `nav` arg, and the `SpaSerializer` emits the bundle: `index.html`, `site-bundle.json` (routes, entries, navigation, search, `site_profile`, `theme`, `theme_tokens`, profile assets), per-route `data/*.json`, the Vue runtime assets | `metanorma:site-spa@1` |
| `metanorma.collection-pdf` | the same pipeline with `serializer_options: {stylesheet:, presentation_xmls:, renderer:}`; the view and layout decide the routes and each route's leaf documents. A per-entry layout (`one-entry-per-route` / `one-entry-per-file`, the flat collection's `{slug}.pdf` deliverable) renders each document as its own PDF — `MetanormaProcessor::DocumentPdf`, the document's compiled presentation XML through the profile's XSL, identical to the document's own PDF output. A `single-publication` or `grouped` layout (the whole-publication envelope, an opt-in layout) renders next-graph's `EditionEnvelope`, which composes the leaves through the Metanorma document model (`Metanorma::<Flavor>::Document::Root`, serialized with `to_xml`): the collection's Relaton record as the bibdata title/identifier/edition, a preface carrying the table-of-contents clause, one clause per part/leaf carrying the leaf's sections, leaf element ids qualified on the model, leaf annexes at the document-level annex — rendered by mn2pdf through the profile's XSL | `file:metanorma+pdf` (or a set of them for the per-document deliverable) |

Both are written as artifacts by `files.write` (`_site/`, the PDF). The
pipeline's own `pdf` serializer draws plain text only; the XSL-FO render is
supplied through its `renderer:` seam, which is what the edition envelope is.

Run the S-4 case: `bundle exec mxg ../mxg-pilot-data/6-iho-s4/input.yml` →
`../mxg-pilot-data/6-iho-s4/_site/` (the SPA) and
`../mxg-pilot-data/6-iho-s4/s4-complete-edition.pdf`. The SMOL case is the
same shape with one document per part:
`bundle exec mxg ../mxg-pilot-data/3-suma-iso-10303/input.yml`.

Known refinements: the right-hand contents is derived by the runtime from
the entry's headings (`content.headings`) or the rendered clause markup;
the `3-suma-iso-10303-smol-all/` pilot carries the ten-part SMOL all-parts
descriptors (parts 41–47, 49, 50, 51) and `3-suma-iso-10303-srl/` the 43-part
SRL collection (the legacy manifest files are no longer read).

## Flavor packages (v1)

A flavor or taste is a data package rooted at a directory carrying a v1
`flavor.yaml` manifest (`NextGraph::FlavorPackage`, alias `FlavorManifest`,
`lib/next_graph/flavor_package.rb`). The payload layout:

```
flavor.yaml            manifest: identity, capability, declaration paths, provenance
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

The manifest declares `schema_version: "1"`, `id`, `version`, `name`,
`authors`, `license`, `lifecycle` (`draft|experimental|active|deprecated|archived`),
`capabilities`, `declarations` (paths relative to the package root:
`inputs`, `model`, `validation`, `ladl`, `label_selection`, `presentation`,
`i18n`, `boilerplate`, `site`, `theme`, `docx`, `sts`, `pdf`, `epub`,
`assets`, and `labels` — label-style profiles `{name, path, extends}`),
`branding` (the publisher `name`, `abbreviation` and `logo` asset path
relative to the package root — #58) and `provenance` (`source`, `gem`,
`version`, `repository`, `revision`, `path`).
`FlavorPackage#validation_diagnostics` / `#validate!` check the required
fields, lifecycle and capability names, label `extends` references, the
branding block (`branding.name`, `branding.abbreviation`, `branding.logo`
existence) and that every declared path exists relative to the package
root; failures raise `FlavorPackageError` (`mxg:flavor/*`).
`FlavorPackage#declaration_values` exposes the declarations and branding as
a `FlavorPrecedence` layer (`branding.abbreviation`, `branding.logo`, …).

**Loading and discovery** (`lib/next_graph/flavor_package_loader.rb`,
`NextGraph::FlavorPackageLoader`): load by explicit path (package directory
or `flavor.yaml`), by config profile reference (`source: flavor` /
`source: metanorma-taste` with options `flavor`/`taste`, `data_dir`/`dir` or
`path`, accepting `Config::Profile` or a Metanorma `ProfileReference`), or by
string reference (`flavor:iho`, `taste:elf`, `path:...`). `discover(id)`
scans configured roots and gem `data/*/flavor.yaml` manifests and matches the
manifest's own `id`, not the directory name. `MetanormaFlavors.load_profiles`
/ `require_flavor` register discovered packages for the engine and keep the
gem-require fallback for flavors whose gem still ships only the Ruby shim.

**Precedence** (`lib/next_graph/flavor_precedence.rb`,
`NextGraph::FlavorPrecedence`): engine < flavor < taste < document <
invocation. A higher layer always wins; an undeclared key falls through to
the next lower layer; nested keys resolve by dotted path (`site.title`); a
`FlavorPackage` contributes its declaration paths as a layer.

**Package data (#21)**: label-style selection is data (`ladl/selection.yaml`,
`NextGraph::FlavorLabelSelection`), i18n tables are indexed by `i18n.yaml`
(`NextGraph::FlavorLocaleIndex`) and normative boilerplate by
`boilerplate/index.yaml`; locale index paths resolve relative to the package
root with a default-locale fallback. The IHO Ruby shims read `data/iho` for
label style, i18n and boilerplate with the legacy `lib/` files as fallback.
Reference packages: `metanorma-iho` `data/iho/flavor.yaml` and
`metanorma-iso` `data/iso/flavor.yaml`. The full shape is SPEC.md Part 4.

**Publisher branding (#58)**: a package's `branding:` block declares the
publisher name, abbreviation and logo asset in the flavor's own package data
(IHO `outputs/theme/assets/iho-logo.svg`, ISO
`outputs/theme/assets/iso-logo.svg`, OIML `assets/oiml-logo_icon-light.svg`);
generated output resolves the publisher logo from the flavor package (the
theme's logo-file lookup reads the package assets), never from an external
SDO logo database, and a document-supplied logo (bibdata) may override the
flavor default. Resolving `publisher_logo` in generated HTML/STS output
belongs to the OIML/IHO flavor gems (#58); the runner-side package data,
branding block and precedence layer live here.

**Package-only proof and remaining gaps (#34)**. `spec/next_graph/flavor_package_only_spec.rb`
copies the IHO and ISO packages into a directory tree with no flavor gem
source and proves that the theme, assets, label profiles and selection,
i18n, boilerplate, site/presentation profiles and branding logo load,
validate, discover by manifest id and resolve through a rendering
configuration's `source: flavor` profile from that copy alone. The OIML
package spec proves the same theme/branding surface. Remaining gaps: both
packages' PDF profiles (`outputs/pdf/pdf.xsl` for ISO, `pdf.xsl` for IHO)
still `xsl:import` their stylesheet from the gem's `lib/metanorma/<flavor>/xsl/`
tree, and the ISO DOCX template data stays under the gem's
`data/iso-dis/` beside the package (declared `docx: ../../data/iso-dis`).

**Fleet conversion roster (#34/#51)**: `flavor-roster.yml` (validated by
`NextGraph::FlavorRoster`, `lib/next_graph/flavor_roster.rb`) lists every
flavor and taste target in the agreed conversion order with its status
(`reference`, `in_progress`, `planned`), owning gem, package directory,
manifest path and capabilities. The roster is data: validation checks the
conversion order covers every target exactly once, every taste names a
declared base flavor, and every started target declares its package
manifest; `FlavorRoster.load(path)` reports malformed files as
`FlavorPackageError` (or `mxg:flavor/*` diagnostics).

## TypeScript bindings and multi-runtime parity (#48)

`NextGraph::TsBindings` (`lib/next_graph/ts_bindings.rb`,
`lib/next_graph/ts_bindings/`) generates deterministic TypeScript model
bindings and runtime validators from the LML SSOT JSON Schemas
(`generated/schema/json/*.schema.json`, produced by `LmlSchemaGenerator`,
falling back to `schemas/*.schema.json` when absent).
`script/generate_ts_bindings.rb [--check]` writes and checks
`bindings/typescript/`: one `<schema>.ts` per schema (interfaces/type
aliases plus `validateDocument` returning typed `mxg:schema/*` diagnostics),
`runtime.ts` (canonical JSON + SHA-256 matching `GraphCanonical`, schema
validation helpers, the node-family and artifact-kind registries injected
from Ruby, and the portable projection evaluator), `package.ts` (Node-only
signed data package verification and package registry resolution),
`contract_cli.ts` and `index.ts`.

`NextGraph::ProjectionContract` (`lib/next_graph/projection_contract.rb`)
is the runtime-neutral projection evaluation contract: a portable `Bundle`
(projection definition, collection graph, parameters, profiles) evaluated by
Ruby's `Projection::Evaluator` and by the generated TypeScript runtime; both
return the same OutputModel report, canonical checksum and diagnostic codes.
`NextGraph::TsBindings::Parity` runs the same bundle under `node` and
compares canonical JSON; `Parity#verify!` raises
`mxg:parity/runtime-mismatch` on a mismatch. Pilot fixtures live under
`spec/next_graph/fixtures/ts_bindings/` and cover variant bindings,
compose/collapse, the amendment fold/kind index, duplicate routes and
diagnostics. TypeScript is the first runtime; Python/Rust bindings remain
open.

The contract also defines a portable serialized-output surface so byte
parity is checked, not just AST parity. `ProjectionContract::Serializer`
(Ruby) and `serializeOutputModel`/`serializeOutputModelFiles` (TypeScript)
emit the same deterministic files: `output-model.json` (canonical JSON of
the OutputModel), `routes.jsonl` (one canonical JSON route record per
emission/route) and `site-pages/<route path>` (deterministic minimal HTML
pages for `site-*` emissions), plus a manifest
`{files: [{path, bytes, sha256}], checksum}`. `ProjectionContract::Result`
carries this `serialized` manifest, `contract_cli.ts BUNDLE.json [OUT_DIR]`
writes the files for exact byte comparison, and `ParityResult` reports
`ruby_serialized_checksum`/`typescript_serialized_checksum`. The byte-parity
spec writes both runtimes' output to temporary directories and compares the
file set, manifest and every file's bytes. Full SiteModel/PDF/DOCX
serializers remain Ruby-side; the byte-parity surface covers the portable
OutputModel, route and site-page artifacts.

`bindings/typescript/package.ts` is the Node-only runtime counterpart of
`SignedPackage` and `PackageRegistry` (M5 exit criterion: packages are
signed and verified on load; the registry resolves and verifies packages
per runtime). It reuses `runtime.ts`'s canonical JSON/SHA-256 and adds:

- `verifyPackage(root, trustPolicy)` — offline verification of a signed
  package directory: envelope parsing, per-file size/SHA-256 and payload
  checksum against the manifest, lineage digest, unexpected files, the
  signature's signed digest, allowed algorithms, trusted key lookup,
  revocation, key validity at the signing time and the HMAC-SHA256 signature
  value; typed blue diagnostics mirror the Ruby codes
  (`mxg:package/envelope-missing`, `manifest-missing`, `entry-digest-mismatch`,
  `payload-manifest-mismatch`, `lineage-mismatch`, `unexpected-file`,
  `signed-digest-mismatch`, `algorithm-not-allowed`, `unknown-key`,
  `key-revoked`, `key-not-valid-at-signing`, `signature-invalid`, …).
- `verifyPackageIntegrity(root)` — the no-trust-policy integrity check
  (`SignedPackage.verify_integrity`).
- `resolvePackage(registryRoot, id, version, options)` — reads
  `registry.json`, selects the release (exact, `latest`/`*`, semver
  constraints `^`/`~`/`>=`/`<=`/`>`/`<`/`=`, prerelease/deprecated
  filtering), recomputes the directory checksum (`GraphCanonical` parity),
  verifies the stored signed package and returns the resolved package; typed
  `PackageError` codes mirror the registry (`mxg:registry/not-found`,
  `no-matching-version`, `checksum-mismatch`, `payload-missing`, …).
- `package_cli.ts` — Node CLI over the package runtime:
  `node bindings/typescript/package_cli.ts verify ROOT [POLICY.json]` and
  `node bindings/typescript/package_cli.ts resolve REGISTRY ID [VERSION]
  [POLICY.json]` print the JSON result and exit non-zero on an invalid
  package or resolution error (typed `{error: {code, message, diagnostics}}`).

`spec/next_graph/ts_package_spec.rb` verifies Ruby-signed packages, tamper /
wrong-key / revoked / expired / unsigned rejection, registry resolution and
constraint selection, the package CLI, and published living-standard
editions (including their `publication.json`, `changes.json` and lineage)
from Node, with the manifest/payload digests matching Ruby byte for byte.

## Package registry (#50)

`NextGraph::PackageRegistry` (`lib/next_graph/package_registry.rb`) is a
local filesystem package registry: `registry.json` holds the index
(`RegistryIndex` of `PackageRelease` entries sorted by id and version) and
`packages/<id>/<version>/` holds the published payload. Packages are data
packages (`flavor.yaml` through `FlavorPackage`, optionally carrying the
signed envelope `mxg-package.json` from `SignedPackage`).

- `publish` copies a package directory into the store, records its
  deterministic payload directory checksum and (when signed) the signed
  manifest digest; publishing the identical payload again is idempotent,
  while a different payload for an existing version is refused
  (`mxg:registry/version-exists`). `register` registers a prebuilt entry
  after checking its declared checksum.
- `resolve(id, version:, include_prerelease:, allow_deprecated:)` returns a
  `ResolvedPackage` (entry, root, `FlavorPackage` manifest). No version or
  `latest`/`*` selects the highest stable non-deprecated version; exact
  versions and `^`, `~`, `>=`, `<=`, `>`, `<`, `=` constraints are
  supported; prerelease and deprecated versions are excluded unless
  requested or pinned exactly.
- `verify(id, version:, trust_policy:)` recomputes the payload checksum and
  signed manifest digest and, with a `SignedPackage::TrustPolicy`, runs
  signature verification; failures are typed diagnostics
  (`mxg:registry/checksum-mismatch`, `mxg:registry/manifest-mismatch`,
  `mxg:package/*`).
- `write_lock`/`read_lock` write and read `PackageLock` (exact pinned
  `LockedPackage` entries with checksums and relative store paths);
  `resolve_lock(lock, verify: true)` resolves the locked packages offline
  from the payload store alone and fails on a checksum or signature change.
- `audit(trust_policy:)` returns an `AuditReport` per package
  (verification, lifecycle, prerelease/deprecated flags, signature outcome,
  issue codes); `provenance(id, version:)` returns `PackageProvenance`
  (checksum facts, verification, the manifest's upstream provenance and
  per-file SHA-256 digests).

The registry is local-filesystem only: no network service, authentication,
concurrency locking across processes or per-runtime clients are provided;
all operations read and write one local directory tree, and
`resolve_lock`/offline resolution never consult the registry index.

Typical workflow:

```ruby
registry = NextGraph::PackageRegistry.new("/path/to/registry")
entry = registry.publish("/path/to/package")          # or trust_policy: policy
resolved = registry.resolve("iho", version: "^1.0.0") # -> ResolvedPackage
registry.write_lock("/path/to/mxg-lock.json", ids: ["iho"],
                    constraints: { "iho" => "^1.0.0" }, trust_policy: policy)
offline = NextGraph::PackageRegistry.new("/path/to/copied/packages-root")
offline.resolve_lock("/path/to/mxg-lock.json", trust_policy: policy) # no index
registry.verify("iho", trust_policy: policy)          # Verification
report = registry.audit(trust_policy: policy)         # AuditReport
report.summary # => {"total"=>1,"verified"=>1,...}
registry.provenance("iho", version: "1.0.0").report   # per-file digests
```

Command line (`NextGraph::RegistryCommand`, `lib/next_graph/cli/registry_command.rb`):

```
bundle exec mxg registry publish SOURCE --root REGISTRY [--trust-policy FILE] [--json]
bundle exec mxg registry resolve ID --root REGISTRY [--version CONSTRAINT] [--include-prerelease] [--allow-deprecated] [--json]
bundle exec mxg registry verify ID [VERSION] --root REGISTRY [--trust-policy FILE] [--json]
bundle exec mxg registry lock [IDS...] --root REGISTRY --output LOCKFILE [--constraint ID=CONSTRAINT]... [--trust-policy FILE] [--json]
bundle exec mxg registry audit --root REGISTRY [--trust-policy FILE] [--json]
```

`--root` defaults to `./mxg-registry` (or `MXG_REGISTRY_ROOT`); `--json`
prints the typed report. `verify` and `audit` exit non-zero with a typed
diagnostic when verification fails.

**Registry-backed conformance evidence (#54).**
`ConformanceRunner::RegistryEvidenceSource`
(`lib/next_graph/conformance_runner.rb`) implements the conformance service's
`EvidenceSource` over the release pipeline: it resolves a published package
(id plus optional version/constraint, prerelease/deprecated flags), verifies
the stored payload checksum (and signature with a `TrustPolicy`) and emits
one `Evidence` per kit test carrying the observed checksum, pass/fail status
and artifact path, so a scheduled `Service#tick` run reports per-requirement
status for that release. Resolution failures yield no evidence (tests report
`missing`) and are recorded in `diagnostics`
(`mxg:registry/not-found`, `mxg:registry/no-matching-version`).

The conformance service CLI wrapper (`mxg conformance`, `lib/next_graph/cli/conformance_command.rb`;
`spec/next_graph/conformance_cli_spec.rb`) runs the service from YAML inputs:
`mxg conformance tick --kit KIT.yml --schedule SCHEDULES.yml [--evidence EVIDENCE.yml | --registry-root DIR --package ID [--version V] [--include-prerelease] [--allow-deprecated] [--trust-policy FILE]] [--state STATE] [--now TIME] [--schedule-id ID]... [--force] [--json]`
ticks due schedules once, prints per-requirement status and exits non-zero
on any nonconformant/incomplete run; `mxg conformance daemon` repeats the
tick loop (`--poll-seconds`, `--max-ticks`, `--fail-on-nonconformant`);
`mxg conformance status --state STATE [--json]` reports the persisted
per-schedule `RunState`s. Kits (`Kit.load_file`), schedule files
(`ScheduleFile`), evidence files (`EvidenceFile`) and service state
(`ServiceState`) are lutaml-model declarations, and the persisted
`last_run_at` keeps schedule cadence across process restarts.

## Fleet conversion (#51)

`NextGraph::FleetConversion` (`lib/next_graph/fleet_conversion.rb`)
converts flavor and taste sources into v1 data packages and tracks
per-package status.

- `Discovery` enumerates flavor worktrees (`metanorma-*` gem checkouts,
  including worktree names such as `metanorma-iho-mxg-stack` and
  `metanorma-iso-ceradoc`), taste data directories (and the
  `metanorma-taste` worktree's `data/`), and `mn-samples-*` repositories. A
  worktree that already carries `data/<flavor>/flavor.yaml` contributes a
  `Target` with `manifest_present: true`: identity, version, authors,
  license, lifecycle, capabilities, declaration paths and provenance come
  from the `FlavorPackage` manifest (IHO and ISO are the reference
  manifests); otherwise metadata comes from the gemspec/version file.
  Samples map to targets by `:mn-document-class:` or repository name, and
  their MXG config files (`input.yml`, `processes.yml`, `output.yml` and
  schema-versioned YAML) are recorded in `SampleMapping#configs`; unmatched
  samples are kept in `unmapped_samples`. Flavor and taste names that
  collide are disambiguated (for example `taste-iala`).
- `ConversionManifest` is the typed manifest (`Target` entries with the
  package/config mapping and optional existing `FlavorDeclarations`).
- `ConversionPlan` reports per target the package/config mapping, source
  presence, manifest presence/declarations, blockers (missing source,
  invalid manifest, missing metadata), per-step status and completion. A
  target with an existing manifest is `packaged`; the steps its declarations
  cover (ladl, i18n, boilerplate, presentation, outputs, inputs, model,
  validation, manifest, verify) report `done`, the rest stay `pending`.
- `LayoutMapping` maps an existing worktree manifest's flat declarations
  to the canonical package layout without touching the worktree:
  `site.yaml`/`site.yml` -> `outputs/site/site.yaml`,
  `theme.yaml`/`theme.yml` -> `outputs/theme/theme.yaml`,
  `pdf` files -> `outputs/pdf/`, `docx` -> `outputs/docx/`,
  `sts`/`epub` -> `outputs/sts/`/`outputs/epub/`, `assets` ->
  `outputs/theme/assets/`, `templates` -> `outputs/theme/templates/`,
  `i18n.yaml` -> `i18n.yaml` (other i18n files under `i18n/`),
  `boilerplate`/`presentation`/`inputs`/`model`/`validation` under
  their own directories, and `ladl`/`label_selection`/`labels` files
  under `ladl/` (preserving label `name` and `extends`). Declared
  relative paths are resolved against the source directory, including
  external paths such as `../../lib/...` or `../../data/...`, and copied
  read-only into the package. `PlanEntry#layout_mapping` reports each
  entry (`field`, `source`, `source_path`, `canonical`, `kind`,
  `exists`, label metadata). Existing worktree files are never moved or
  deleted, and a worktree's flat `flavor.yaml` remains a valid fallback
  for existing readers.
- `LegacyLayoutMapping` maps flavor gems that keep their resources in the
  legacy `lib/metanorma/<id>/` layout (no `data/<id>` payload): the
  discovery step sets `source` to the legacy directory and records
  `legacy_source`, resolving the former "source directory missing"
  blockers without touching the gem. `themes/<id>/theme.yaml` and
  `assets/`/`templates/` map to `outputs/theme/`, `themes/<id>/site.yaml`
  to `presentation/site.yaml`, `*.lml` to `ladl/`, `i18n/*` to `i18n/`,
  boilerplate templates to `boilerplate/`, `pdf/xsl/*.xsl` and root
  `*.xsl` to `outputs/pdf/`, `docx/` to `outputs/docx/`, `sts/` to
  `outputs/sts/`, `validate/` and `validation_policy/`/
  `validation_profile/` to `validation/`, root `*.rng` and `schema/` to
  `inputs/`, rendering style configuration to `presentation/`, and root
  media to `outputs/theme/assets/`. Ruby shims (`.rb`) are never copied:
  the package is data only and the legacy gem stays the code fallback.
  When a flavor has both a partial `data/<id>` payload and legacy
  `lib/metanorma/<id>` resources the two are combined (data wins on
  destination, identical-content duplicates are skipped); a pure DOCX
  payload directory keeps its relative paths under `outputs/docx/`.
  Converted manifests derive their capabilities from the declarations
  they produce; `PlanEntry#legacy_mapping` reports the legacy entries.
- `Converter` maps a source directory into the v1 layout in the packages
  root: `ladl/` (label `.lml` profiles + `selection.yaml`, preserving label
  `extends`), `i18n.yaml`/`i18n/`, `boilerplate/`, `presentation/`,
  `outputs/{site,theme,pdf,docx,sts,epub}` plus `outputs/theme/assets` and
  `templates`, `inputs/`, `model/` and `validation/`, then writes
  `flavor.yaml` through `FlavorPackage` and verifies with
  `FlavorPackage.load`.
- `Runner` executes the steps (`STEPS`: `ladl i18n boilerplate presentation
  outputs inputs model validation manifest sign verify`) into `packages_root`,
  persisting per-target/per-step `ConversionState` (status, detail,
  input/output digests, written outputs) after every step. A resumed run
  skips completed steps whose input and output digests still match, reruns
  changed inputs or tampered/missing outputs, retries failed or
  missing-source targets, and records the package checksum and completion.
  With a `signer` the `sign` step signs the converted package through
  `SignedPackage` (writing `mxg-package.json`; `TrustPolicy#signer` builds the
  built-in HMAC signer from the policy's key material), the state records the
  signature facts (`TargetSignature`: key id, algorithm, signing time, signed
  manifest digest, payload checksum and validity), and the `verify` step
  checks the manifest plus the signature against the `trust_policy` (a wrong,
  revoked or expired key fails; with no policy an existing envelope is
  integrity-checked, and a policy-provided run refuses an unsigned package).
  Without a signer the `sign` step is skipped and the package stays unsigned
  data. Payload changes or a tampered envelope invalidate the stored
  signature and re-sign; an unchanged rerun is byte-stable. Code-bearing
  flavor gems are never deleted by the runner; shim retirement remains a
  deliberate manual step once packages are complete.
- `Rollout` pairs the flavor roster (`FlavorRoster`) with a
  `ConversionState`: per entry it reports the roster status, conversion
  status, package path, whether the package is complete and signed (matching
  state targets by kind and the disambiguated collision ids such as
  `taste-iala`), and a summary of complete/signed/failed/pending/unstarted
  targets plus the roster's reference/in_progress/planned counts.

Command line (`NextGraph::FleetCommand`, `lib/next_graph/cli/fleet_command.rb`):

```
bundle exec mxg fleet plan [ROOTS] [--manifest FILE] [--packages-root DIR] [--json]
bundle exec mxg fleet convert [ROOTS] --packages-root DIR [--state FILE]
                              [--trust-policy FILE] [--sign] [--signing-key ID]
                              [--signed-at TIME] [--registry DIR] [--json]
bundle exec mxg fleet status --state FILE [--roster FILE] [--json]
bundle exec mxg fleet verify [--state FILE] [ROOTS] --packages-root DIR
                             [--trust-policy FILE] [--json]
bundle exec mxg fleet roster [--roster FILE] [--state FILE] [--json]
```

`run` is accepted as an alias of `convert`. `ROOTS` are `--flavors-root DIR`,
`--tastes-root DIR` and `--samples-root DIR` (each repeatable). `convert`
runs `Runner` (signing when `--sign`/`--signing-key` is given with
`--trust-policy`), optionally publishes the complete signed packages into a
local `PackageRegistry` (`--registry DIR`, verified with the trust policy),
and exits non-zero when any target failed. `verify` checks every converted
package's manifest, integrity and signature and exits non-zero on any failure;
`status --roster` reports the rollout against `flavor-roster.yml`; `roster`
validates the roster and optionally reports its rollout against a state file.

A deterministic fixture mirroring the IHO and ISO worktree manifests lives
in `spec/next_graph/fixtures/fleet_conversion/`; `spec/next_graph/fleet_cli_spec.rb`
covers the CLI flow (plan, signed conversion, registry publish, verify,
tamper/wrong-policy rejection, rollout reporting).

Remaining for #51 acceptance: the fleet-wide rollout (the roster is 1
reference + 2 in_progress + 33 planned targets) and retiring the
code-bearing flavor gems once packages land. Converted packages are signed
and verified when a signer/trust policy is supplied; the runner never
deletes the source gems.

## Runtime path: XSLT lanes and FO → PDF (#47)

`NextGraph::RuntimePath` (`lib/next_graph/runtime_path.rb`) is the
runtime-independence path: replacement runtimes for the Java-only stack,
with conformance suites and an interface fixture (details and contract
notes in `spec/next_graph/fixtures/runtime_path/README.md`).

- `RuntimePath::Xslt` exposes two transform lanes sharing
  `transform(stylesheet, source, lane:, base_uri:, params:)`: `:leptris`
  (the native Leptris XSLT engine, XSLT 1.0–3.0: modes, keys, attribute
  sets, `xsl:number`, grouping, `xsl:sequence`, `xsl:perform-sort`, FLWOR
  `order by`, arrow) and `:portable` (the pure-Ruby Moxml XSLT 2.0/3.0
  lane: `xsl:function`, grouping, keys, relative imports, no native
  processor). `declared_version` reads the stylesheet's XSLT version.
- `RuntimePath::XsltConformance.load(path)` runs a data-driven conformance
  fixture (`fixtures/runtime_path/xslt/conformance.yml`) over both lanes:
  `supported` cases must produce the expected fragment; `blocked` cases
  must raise the documented error (tracked by issue — XSLT 2.0
  `xsl:function` on the native engine, leptris/leptris#2703; Xalan
  `xalan:nodeset` on both lanes, leptris/leptris#2693; `xsl:perform-sort`
  and the XPath 3.1 arrow on the pure-Ruby lane) and report `fixed` once
  the engine produces the expected output. `report` summarizes
  supported/blocked/fixed/failed.
- Metanorma-shaped fixture stylesheets under
  `fixtures/runtime_path/xslt/`: `metanorma_style_2.0.xsl` (keys, named
  template, `xsl:function`, grouping, `xsl:number`, attribute set, modes —
  runs on the portable lane), `metanorma_style_3.0.xsl` (FLWOR,
  `xsl:perform-sort`, `xsl:sequence`, grouping — runs on the Leptris
  lane) and `legacy_xalan_1.0.xsl` (`xalan:nodeset` / `java:toUpperCase` —
  the legacy flavor pattern, blocked on both lanes), over the shared
  `presentation.xml`.
- `RuntimePath::FlavorXsltAudit.installed` audits the real Metanorma flavor
  XSLT stylesheets shipped by the pinned flavor gems (or `from_roots` for
  a directory tree): declared version, Java/Xalan/EXSLT/Saxon extension
  functions called, whether the native Leptris compiler (`parse_file`)
  accepts each stylesheet, and the runtime-independence blockers;
  `summary`, `digest` (deterministic) and `report` make the report the
  migration inventory for moving legacy 1.0 XSLTs with Java/Xalan
  extensions to XSLT 2.0/3.0 stylesheets. The relative-`xsl:import` profile
  stylesheets (`data/<flavor>/outputs/pdf/pdf.xsl`) are recorded as
  compile failures of the native `parse_file` import resolution.
- `RuntimePath::FoPdf` is the FO → PDF interface: `summary(fo_xml)` parses
  an XSL-FO 1.1 document through Moxml/Leptris and counts the constructs
  the interface maps (`page_masters`, `page_sequences`, `blocks`, `tables`,
  `lists`, `footnotes`, `images`, `links`, `page_number_expressions`,
  `markers`, `vendor_extensions`, `writing_modes`), raising a typed
  `mxg:runtime/invalid-fo` for a malformed or non-`fo:root` document.
  `render(fo_xml:, output_path:, backend:, assets_dir:, fonts:)` renders
  through a pluggable `FoPdf::Backend`: the default `:arrolio` backend
  (`FoPdf::ArrolioFoBackend`) uses `Arrolio::Frontend::Fo.compile`,
  `Arrolio::Engine::Paged` and `Arrolio::Renderer::Pdf` when the arrolio
  gem is installed and raises `mxg:runtime/backend-unavailable` when it is
  not; other backends register with `FoPdf.register(name, backend)`. The
  result carries the PDF path, SHA-256, backend and diagnostics.
- The interface fixture `fixtures/runtime_path/metanorma.fo` is a
  Metanorma-shaped XSL-FO 1.1 document covering odd/even page masters,
  running headers/footers, blocks/inlines, a table, a list, a footnote, an
  external graphic, a link, page-number expressions, vertical writing and
  FOP vendor extensions (`fox:shrink-to-fit`, `fox:destination`).

`spec/next_graph/runtime_path_spec.rb` covers the conformance suite, the
Metanorma XSLT fixtures, the flavor XSLT audit (fixtures and installed
gems), the FO fixture summary, the Arrolio backend's unavailable
diagnostic, and a real Eikogram-backed backend registered over the FO
fixture producing a valid PDF with diagnostics.

## Living standard: publication, versioning, query and update (#52)

`NextGraph::LivingStandard` (`lib/next_graph/living_standard.rb`) turns a
graph snapshot into a published, versioned, signed living standard in the
package registry and runs query/evaluate/validate over the resolved edition.

- `LivingStandard.publish(snapshot:, id:, version:, signer:, trust_policy:,
  registry:, packages_root:, name:, published_at:, definition:, kit:,
  previous:, lineage_records:, lifecycle:)` packages the graph
  (`graph.json`), the optional projection definition (`definition.yaml`)
  and conformance kit (`kit.yml`), the change set against the previous
  edition (`changes.json`) and the `PublicationManifest`
  (`publication.json`: identity, name, `published_at`, graph digest/counts,
  previous edition/version/manifest digest, changes/lineage digests and the
  packaged definition/kit files), signs the package through `SignedPackage`
  with the `id@version` package id and a lineage record (previous edition
  as input when updating), and publishes it immutably into a
  `PackageRegistry` (or writes it to `packages_root/<id>/<version>`).
  `definition` accepts a `Projection::Definition` or YAML text; `kit`
  accepts a `ConformanceRunner::Kit` or YAML text.
- The change set is computed with `ChangeStream.diff` over the snapshot
  nodes as `NodeContract`s: `ChangeSet` (Lutaml) carries `from_version`,
  `to_version` and the `ChangeStream::Event`s (added/removed/modified, the
  changed fields, before/after hashes, edition, revision, occurred_at),
  plus an `ImpactRecord` per event with the reverse citation cone
  (`ImpactedNode`: id, kind, distance, relation_type) from
  `ChangeStream::ImpactAnalyzer`. A first publication diffs against the
  empty snapshot (every node added).
- `LivingStandard.update(snapshot:, id:, version:, signer:, trust_policy:,
  registry:, ...)` publishes a new edition against the current latest
  registry release (fails with `mxg:standard/not-found` when none exists),
  so `previous_version`/`previous_manifest_digest`, the change events, the
  impact cone and the lineage input link are recorded in the package.
- `LivingStandard.resolve(registry:, id:, trust_policy:, version:,
  include_prerelease:, allow_deprecated:)` resolves the version or
  constraint through the registry, verifies the signed package offline via
  `AgentInterface::PublishedGraph.load` and returns a `Publication` (id,
  version, root, snapshot, manifest, `ChangeSet`, verification, release;
  `definition` and `kit` readers). `versions(registry:, id:)` lists the
  published editions (version order, lifecycle, signed, checksums, manifest
  metadata); `diff(registry:, id:, from:, to:, trust_policy:)` compares two
  editions into a `ChangeSet`.
- `LivingStandard.query(publication, query)`, `evaluate(publication,
  definition:, parameters:, profiles:)` (defaults to the packaged
  definition) and `validate(publication, kit:, evidence:)` (defaults to the
  packaged kit) run the `#46` agent operations and the conformance runner
  over the resolved published graph.
- `Publication#to_report` summarizes the edition (identity, digests,
  counts, signature key/algorithm/time, validity, definition/kit presence,
  previous version and the change set).

Command line (`NextGraph::StandardCommand`, `lib/next_graph/cli/standard_command.rb`):

```
bundle exec mxg standard publish GRAPH --id ID --version V --registry DIR \
  --trust-policy FILE [--signing-key ID] [--name NAME] [--definition FILE] \
  [--kit FILE] [--published-at TIME] [--json]
bundle exec mxg standard update GRAPH --id ID --version V --registry DIR \
  --trust-policy FILE [--signing-key ID] [--name NAME] [--definition FILE] \
  [--kit FILE] [--published-at TIME] [--json]
bundle exec mxg standard resolve ID --registry DIR --trust-policy FILE \
  [--version CONSTRAINT] [--include-prerelease] [--allow-deprecated] [--json]
bundle exec mxg standard versions ID --registry DIR [--json]
bundle exec mxg standard diff ID --registry DIR --trust-policy FILE \
  --from V1 --to V2 [--json]
bundle exec mxg standard query ID --registry DIR --trust-policy FILE \
  [--version V] --query FILE [--json]
bundle exec mxg standard evaluate ID --registry DIR --trust-policy FILE \
  [--version V] [--definition FILE] [--param NAME=VALUE]... [--profile NAME]... \
  [--profiles FILE] [--json]
bundle exec mxg standard validate ID --registry DIR --trust-policy FILE \
  [--version V] [--kit FILE] [--evidence FILE] [--json]
```

`publish`/`update` sign with the trust policy's signing key
(`--signing-key` selects one; default: first usable HMAC key). `validate`
exits non-zero with `mxg:standard/nonconformant` when a requirement fails;
`resolve` propagates typed registry/signature errors (unknown standard,
wrong trust policy, tampered payload).

`spec/next_graph/living_standard_spec.rb` and
`spec/next_graph/standard_cli_spec.rb` cover publish/update/version
resolution/diff/query/evaluate/validate, the change set with reverse
citation impact, lineage, tamper/wrong-policy rejection and the CLI flow.

## Model catalogue

`models.yml` — every model kind used across the design and where it is
defined (`kind`, `namespace`, `name`, `version`, `category`, `description`,
`defined_in`, `mime` — the media type of each `file:` kind, IANA where one
exists and `vnd.metanorma.*` for Metanorma's own): the `metanorma` collection / graph / output kinds, the Edoxen
DecisionCollection model family (`edoxen-model/models/*.lutaml`), standoc
document models (sections, blocks), relaton bibliographic items,
pubid `pubid:{flavor}` / `pubid:pfs`, modspec, glossarist, revix, express,
lml, the LADL label style (`ladl:label-style@1`), the plugin models
(openapi, asyncapi, xsd, jsonschema, gml, uml/xmi/qea, json/yaml/csv,
plantuml/mermaid), and the spec §4.1 vocabularies.

## EXPRESS corpus validation gates (#93–#96)

`lib/next_graph/validation/` ports Suma's `validate` family and Expressir's
load/coverage gates. Every gate returns a `Validation::Outcome`: a typed
lutaml-model report, `GraphDiagnostic` findings (JSON / SARIF / HTML
channels) and a pass/fail verdict. The same gates are exposed as CLI
subcommands of `mxg validate` and as `expressir` processor methods
(declarative pipeline steps over the SRL manifests; output kind
`express:validation-report@1`):

| CLI | Processor method | Report / verdict |
|---|---|---|
| `mxg validate closure MANIFEST [DOCUMENTS]` | `expressir.validate-closure` | `ClosureReport` — referential closure over the corpus graph (attributes, SELECT/aggregate branches, WHERE expressions, subtype constraints, supertypes/subtypes, rule applies-to, interfaces); optional documentation-link merge (`--format text\|json\|yaml\|sarif\|html`) |
| `mxg validate links SCHEMAS_FILE DOCUMENTS_PATH` | `expressir.validate-links` | `LinkReport` — every `<<express:...>>` link resolves through the citing schema's interfaces only (no manifest-wide sibling scan); documents and schema remarks scanned |
| `mxg validate anchors SCHEMA_DOCS_PATH` | `expressir.validate-anchors` | `AnchorReport` — every rendered schema-doc xref has an anchor in its HTML and every in-page `href="#..."` hits an id |
| `mxg validate svgmap MANIFEST [--baseline FILE] [--write-baseline]` | `expressir.validate-svgmap` | `SvgmapReport` — `__expressg` `[.svgmap]` image existence and ordinal marker ↔ SVG anchor-wrapped shape match; `svgmap-baseline.yml` floors standing violations, only new ones fail |
| `mxg validate mappings DOCUMENTS_PATH [--baseline FILE] [--write-baseline] [--stepmod DIR]` | `expressir.validate-mappings` | `MappingDriftReport` — module `mapping.yaml` links and reference paths against the parsed module closure; `mapping-drift-baseline.yml` floors standing drift |
| `mxg validate load MANIFEST...` | `expressir.validate-load` | `LoadReport` — `expressir validate load` parity: every schema parses and declares a version string |
| `mxg validate coverage MANIFEST` | `expressir.coverage` | `CoverageReport` — `expressir coverage` report shape with the gate's exclusions (`--exclude`, default `TYPE:SELECT,TYPE:ENUMERATION,SUBTYPE_CONSTRAINT,VARIABLE,FUNCTION:INNER`), `--ignore-files` patterns consumed unchanged, `--threshold` (default 100), `--comment-style` / `--max-files` PR comment (`--out coverage_report.json`, `--comment FILE`) |

All gates exit 1 on violations and accept `--format` (text/terminal, json,
yaml, sarif, html), `--report FILE` and `--sarif FILE`. Baselines are
`entries: [{key}]` YAML documents (`Validation::KeyBaseline`), consumed
unchanged from the committed `svgmap-baseline.yml` / `mapping-drift-
baseline.yml`.

## Runner model and verification (M1/M3)

The runner beyond the workflow engine:

**Diagnostics** (`lib/next_graph/graph_diagnostic.rb`,
`graph_diagnostic_report.rb`, `graph_config_schema.rb`). Every validation,
config, resolution, lock and parity finding is a `GraphDiagnostic` with a
namespaced `code` (`mxg:config/*`, `mxg:schema/*`, `mxg:validation/*`,
`mxg:resolution/*`, `mxg:execution/*`, `mxg:lock/*`, `mxg:parity/*`,
`mxg:a11y/*`, `mxg:link/unresolved-need`, `mxg:flavor/*`, `mxg:projection/*`,
`mxg:verification/*`), severity, message, origin `path:line`,
`message_ref` + typed `params`, remediation and origin channel. Config
files are checked by `GraphConfigSchema` (legacy `mxg:config/*`) and,
additively, by the generated LML JSON Schema + `LmlSchemaVersionPolicy`
(`mxg:schema/*`, #33) — see "Composed configuration and schemas" below.
`mxg validate` / `mxg build` emit text, JSON, SARIF 2.1.0 or navigable HTML
(`--format`, `--report FILE`); errors fail the build and `--strict` (or
`strict: true` in the composed config) promotes warnings to failures.
`mxg build` also writes `build/report.json` and
`build/collection/diagnostics.json`.

**Execution profiles and fail-nice diagnostics (#121).** Diagnostics are
`NextGraph::Diagnostic` LutaML models (`rule_id`, `category`, `stage`,
`source_span`, `node_anchor`/`node_id`, `severity` 0 fatal / 1 error /
2 warning / 3 info, `policy`, `message_ref`, `params`, `message`,
`remediation`, `context`, `causes`) serialized with lutaml-model. The
taxonomy maps `data.*` (missing asset/include/anchor/broken xref, repaired
or invalid SVG, malformed YAML/JSON/LML), `parse.*`, `presentation.*`,
`validate.*` (including flavor codes such as `STANDOC_44`/`ISO_69`) and
`internal.*` (always abort). `ExecutionProfile` (`lib/next_graph/execution_profile.rb`)
is declarative data plus `on_level`/`on_category` policy maps,
`warnings_as_errors`, `max_errors`, `console` (`full|summary|quiet`) and
`structured` (`precono|json|both|none`) sinks; built-ins are `release`
(default), `strict`, `preview`/`draft`, `editor`/`lsp` and `quiet`.
Precedence is CLI overrides (`--profile`, `--strict`,
`--warnings-as-errors`, `--max-errors`, `--console`, `--structured`,
`--abort-on-error`, `--keep-going`) > project `execution_profile:` /
`diagnostics:` config > built-in. Suppression rules
(`diagnostics.suppression:` or `metanorma-validation-suppression/1`)
evaluate before policy; suppressed findings remain in the structured
payload with `policy: suppressed` and an audit entry in `summary.audit`.

A preflight at the stage boundary turns missing images/includes/anchors,
invalid SVG (Claricle/Eikogram repair; repaired copy recorded under
`build/diagnostics/repaired_svg/`) and malformed YAML/JSON/LML into typed
diagnostics instead of stack traces: `release`/`strict` abort before any
artifact, `preview` transparently renders visible placeholders/markers
(placeholder SVGs under `build/diagnostics/placeholders/`) and exits 1,
`editor` is console-silent and reports structured only (exit 0 on document
diagnostics). Structured output is written to `build/diagnostics.json`
(`Diagnostic#to_json` via the LutaML `DiagnosticReport`) and
`build/diagnostics.precono.jsonl` (Precono events carrying all diagnostic
fields); `--diagnostics-json FILE` / `--diagnostics-precono FILE` also write
explicit paths. Exit codes: 0 no abort (warnings/info allowed), 1 diagnostic
abort/fallback, 2 CLI/config usage, 3 internal error.

**Build report, cache, lineage, lock, GC.** `mxg build` runs the DAG with a
content-addressed target cache (`build/cache/`, per-source and per-process
content keys), records each step's status (`built`/`cached`/`source`),
duration, memory and cache key in `build/report.json` together with node
counts, cache hits/misses and artifact file checksums. The report's
`selection` block (`GraphSelection`) records the requested targets, every
selected DAG node with its reason (`requested`, `required-by-output`,
`dependency`), the omitted targets and artifacts with their reason
(`not-requested`, `unreferenced`) and the selected outputs with their
reason (`default`, `requested`, `required-target`). `mxg build --budget
FILE` evaluates the build against a `GraphBudget` policy
(`GraphBudgetHarness`) and records the policy, result, violations and
per-target measurements in the report's `budget` block; violations are
warning diagnostics (errors under a `strict: true` budget). Each output gets a
lineage record `build/lineage/<output>.json`: artifact checksum/files,
engine version, projection definition (rendering configuration path +
sha256, view/layout/output/profile), input target hashes, the exact
`node_set` (collection-graph nodes with id/kind/title/canonical/aliases/
variant/payload_ref — or model-tree nodes), and the diagnostics summary. The
lock file `build/lock.json` pins engine, config hashes, catalogue hashes,
resolved package revisions/checksums from `Gemfile.lock` and resolved
profiles; `mxg build --lock build/lock.json` verifies against it
(`mxg:lock/lock-mismatch`, `mxg:lock/artifact-mismatch`). The stale-output
registry `build/registry.json` lets a build remove files a previous build
wrote that the current artifacts no longer own (foreign files are left
alone).

**Staged figure copies across processes (#131).** The LutaML plugin stages
a schema's EXPRESS-G remark figures into the document's imagesdir directory
while preprocessing the document, and removes them when that process ends; a
cached preprocessed document compiled by a later process then lost its
figures (empty image blocks with validation off). The runner runs the
plugin's deferred-cleanup manifest: `METANORMA_LUTAML_STAGED_FIGURES_MANIFEST`
is set for the whole build to the leg's manifest file under `build/`
(`build/staged-figures.manifest`; `build/staged-figures-stage-shard-I-of-T.manifest`,
`build/staged-figures-stage-isolate-SLUG.manifest` and
`build/staged-figures-reinflate-shard-I-of-T.manifest` for partial staged
legs, so concurrent legs over one store never share a manifest), unless the
caller already set the variable — the caller's path is used and consumed
with the rest. Every process action runs with the manifest in force, so the
plugin's `StagedCopies` appends the copies it stages instead of removing
them at exit; after each action the executor snapshots the copies recorded
since it started beside the target's outputs
(`build/targets/<target>/.staged-figures/`) and records them on the produced
model under `staged_figures` (`destination` + `snapshot`, also on child
documents that reference the figure). Preprocess targets carry the
`staged-figures-1` cache variant, so entries produced before the records
existed re-preprocess rather than feed a cached-upstream compile; a cache
entry whose recorded snapshot is gone is invalid and its step re-runs. A
compile (`metanorma.compile-documents`, `metanorma.html`) reading a cached
upstream document restores every recorded copy missing from its destination
from the snapshot through the plugin's `StagedCopies.stage` (recording it in
the build manifest) before compiling; a record whose snapshot is missing is
rejected (`GraphActionError`, stale cached upstream) instead of compiling
empty figures. The compile render reuse key includes the staged figures'
content digests. When the build ends — success or failure — the runner
calls
`Metanorma::Plugin::Lutaml::ExpressRemarkFigures.remove_staged_copies(manifest:)`
to remove the recorded copies, the directories staging created when empty
and the manifest; calling `remove_recorded` again on the consumed manifest
is a safe no-op, and a pre-existing file at a destination is never recorded
or removed.

**Content-sensitive target cache keys (#131).** The executor computes each
node's key in dependency order as the run proceeds, after its inputs'
outputs exist, so a cold build and the warm build that follows key
identically. A process key is the cache schema, engine/catalogue digests,
step, processor, method, args, output, build `variant` (`cache_variant`:
the model front end for compile, the reinflate slice for a sliced site), its
input target keys and — when the action declares one — an `input_content`
digest (`cache_input_digest`). `metanorma.collection-site` declares the
content digests of its leaf targets' output directories (the `html` sets,
the compiled schema documents and the plain schema sets), so replacing a
leaf's compiled output files (or its cache entry) under an unchanged
upstream key changes the site's cache key and re-renders `site-spa` /
`site-static`; the site freshness state (`SiteBuild`) keys on the same leaf
output files in addition to the source tree. An unchanged warm cache still
hits.

**Staged collection build (#70)** (`staged_build.rb`; `mxg build CONFIG
--staged [--staged-workers N] [--staged-batch-size N] [--staged-shard
I/T] [--staged-shard-isolate SLUG] [--staged-shard-exclude S1,S2]
[--staged-reinflate-shard I/T]`). A
memory-bounded build for large collections: the collection members of the
requested site target (the expansion's html port, mapped back to the
configured member ids) render in child processes — one batch of members
per process over a worker pool, each process exit handing its heap back to
the OS — into the shared content-addressed cache, and the parent then
reinflates the requested site targets over the warm cache. A member's
staged unit groups its leaf targets: its document html target plus the
schema-set leaf targets the collection graph/site consumes (the compiled
schema documents and the plain schema sets, #91), so a schema set renders
in its member's worker and the member stays one shard/slice unit. A member
whose leaf target keys all read back valid cache entries under the current
toolchain (the key carries the engine/catalogue digest and the source
digests) is warm-skipped without spawning a child. `--staged-shard I/T`
stages one LPT-balanced bin of the members (sorted heaviest source document
first, dealt onto the lightest bin) and skips reinflation, so disjoint
shards render concurrently into the shared cache; `--staged-shard-isolate
SLUG` stages only the matching member for a run of its own, and
`--staged-shard-exclude S1,S2` drops slugs from a shard's bin. A render
shard or isolate leg writes its own `build/report-shard-I-of-T.json` /
`build/report-isolate-SLUG.json` and `diagnostics-*.json` (recording its
selection under `staged`) so parallel legs over one store never race on the
canonical `build/report.json`.
`--staged-reinflate-shard I/T` stages everything (warm skips) and reinflates
only the I-th LPT-balanced bin of the members (`balanced_bins(members,
total)[index]`, the same deterministic bin selection as the staged shards,
so disjoint slices union to the whole collection whatever the member
order): the collection-site action loads just the slice's leaf payloads,
builds the site model for the slice (`slice_payloads`) and streams only the
slice's routes and per-member assets plus the shard-identical global files
into the destination (`serializer_options[:slice]`), so several reinflate
jobs assemble one static site; a slice's payload keys match its member ids
as a path segment of the leaf payload refs (the member's document and its
`parts/<member>/schema-docs-adoc/<schema>` schema documents); the sliced
step's cache key carries the
slice (`cache_variant`) so a shard's output never aliases the full site; a
shard writes its own `build/report-shard-I-of-T.json` (with the slice
index/total/members under `slice`) and
`build/collection/diagnostics-shard-I-of-T.json`, and leaves the shared
post-run readers (the whole-graph link join, projection evaluation,
lineage, emission/projection sidecars, parity, lock and stale-output GC)
alone so parallel shards never race on them; its executor runs the plain
last-consumer policy without the model-history capture (the per-output
sha256/tree serialisation) the full build's post-run readers need. The
static site is written
through the artifact kind's streaming write (`Streaming: StaticSerializer`
writes file by file to disk, including the site-static-with-nav path),
never materializing the whole emitted file set in memory. Child step
records (real compile duration and memory) replace the parent's cache-hit
rows in `build/report.json`, so per-step memory/time stays reported. The
child worker (`StagedBuild::Worker`) runs the executor only with
last-consumer eviction (`retain: :live`): the parent owns the report,
lineage, lock and artifact writes.

**`--target` selection.** The CLI `--target` option accumulates: repeat the
flag (`--target a --target b`) or comma-separate the values
(`--target a,b`) to request several targets; a single value narrows the
plan to that target.

**Preview, watch and performance budgets (#36)** (`preview.rb`,
`graph_budget.rb`; `mxg preview CONFIG...`). `GraphPreview` runs the cached
build over the watched inputs (the composed config documents, every data
source file or directory with AsciiDoc include trees, and the stylesheet
files the rendering configuration's profiles resolve to), detects changes
by content manifest (touch-only edits do not rebuild), settles on identical
consecutive manifests, writes `build/preview/state.json`, `overlay.json`
(the state, error/warning summary, diagnostics, budget evaluation and
artifacts) and the revision counter, and invokes hot-reload listeners on
each rebuild. `mxg preview` prints the revision, status, changed paths,
overlay path, artifacts and diagnostics (`--json` for the machine-readable
result; `--watch` polls and reloads with `--interval`, `--settle-polls` and
`--max-builds`; `--budget FILE` attaches a `GraphBudget`/`GraphBudgetHarness`
evaluation: cold/incremental/memory/per-target limits, evaluated as warning
diagnostics or errors under `strict`). Errors fail the preview command with
a non-zero exit and are recorded in the overlay; a failed build recovers on
the next edit.

**Synthetic corpus benchmark (#36)** (`graph_corpus_benchmark.rb`,
`script/bench_corpus.rb`). `GraphCorpusBenchmark` generates a composed
configuration of `pages` small documents across `versions` editions (default
1000 / 2), builds it cold, edits one page, rebuilds incrementally (cache
hits on every untouched target), rebuilds clean and compares the artifacts
byte-for-byte, then evaluates both builds against the budget policy (default
cold ≤ 2000 ms, one-page edit ≤ 200 ms). The JSON report records the
cold/incremental durations, step statuses, the rebuilt target list, the
identical flag and the budget evaluation; the script exits non-zero when a
budget is exceeded or the artifacts differ.

**Cross-artifact parity harness** (`mxg parity CONFIG...`, `mxg build
--parity`; `graph_parity.rb`). Over outputs sharing a view: every view
entry in every emission (with both sides on a renamed/missing route or
entry), emission routes and links resolve (`href`/`src`, fragments and
anchors), PDF coverage against site entries, SPA bundle audit (bundle files,
duplicate routes, data chunks and their asset srcs, the `view_entries`
index against routes/chunks, cross-document links and anchors in chunk
content HTML, chunk image alt, search-index coverage, sitemap vs routes,
redirects, `start_route`, variant index and symbolic latest/prerelease
routing, JSON-LD/Open Graph metadata, shell accessibility), and static-site
audit (required files, sitemap routes, search index, links/anchors across
documents, asset src resolution, JSON-LD/Open Graph metadata including
`og:image:alt`, a11y: doctype/lang/main/duplicate ids/image alt/button
label/h1). JSON-LD is parsed and checked for `@context`/`@type` and WebPage/
WebSite URL agreement (`mxg:site/missing-structured-data`,
`mxg:site/invalid-structured-data`); Open Graph requires `og:type`,
`og:title`, `og:url` and `og:image:alt` with `og:image`
(`mxg:site/missing-open-graph`, `mxg:site/invalid-open-graph`); the SPA view
index reports `mxg:site/missing-view-entries`,
`mxg:site/unresolved-view-entry` and `mxg:site/duplicate-view-entry`.
Builds write emission summaries to `build/collection/emissions/<output>.json`
so parity can be re-run on existing outputs. A PDF emission's declared
route file paths are checked against the written PDF artifact files (relative
to the output destination root, or the registry's recorded files): a route
without a written file is an orphan route reported as
`mxg:parity/unwritten-route` with the route and the written files. The
`metanorma.collection-pdf` action records a single emitted PDF's path
relative to its output destination on the model (`relative_path`) so
`files.write` places it at the route's file path (the route and the written
artifact agree).

**Pilot parity leg (#19)** (`pilot_parity.rb`, `script/pilot_parity.rb`,
`spec/next_graph/fixtures/parity-pilot/`, `spec/next_graph/pilot_parity_spec.rb`).
The checked-in pilot fixture is self-contained (one IHO document, the
collection graph, the site pipeline and the IHO flavor package data): the
leg copies it to a temporary directory, builds the SPA and static site
through the real collection pipeline (`ceradoc.parse` →
`metanorma.compile-documents` → `metanorma.collection-graph` →
`metanorma.collection-site`) with `--parity`, then runs `mxg parity` over
both outputs (`parity: ok (2 outputs)`). It runs in CI as its own workflow
step and as a spec; `bundle exec ruby script/pilot_parity.rb [--json]`
reports the build/parity result and exits non-zero on any diagnostic or
parity failure.

**Alias-derived redirects (#23)** (`alias_redirects.rb`). Every identity
alias of a collection-graph node routed by a site output derives a sibling
route in the canonical route's directory (`ISO 32000-2` →
`/iso-32000-2.html`, keeping the route's extension and the routing style;
a root-absolute alias is used as declared) that 301-redirects to the
canonical route. Sources that collide with any site route, a configured
redirect or another node's alias are skipped, and aliases of unrouted
nodes derive nothing. The collection-site action merges the derived
redirects into the configuration's site block before the site pipeline
builds the SiteModel, so the SPA bundle redirect map and the route alias
lists carry them (the pilot fixture's `[[first-section]]` anchor yields
`/document-4-en/first-section.html` → the canonical clause route). The
configured `Collection::Redirect` model carries a `reason` (`alias` for
derived redirects, `configured` by default for configured ones), which the
SiteModel builder passes to the `SiteBundle::Redirect`; the static
serializer emits a meta-refresh HTML redirect stub at each redirect source's
static file path (base path stripped, `index.html` for directory routes,
route page collisions and unsafe paths skipped) so the `site-static` output
carries the same redirects as the SPA bundle.

**Verification wave (#63)** (`lib/next_graph/verification_wave.rb`,
`script/verification_wave.rb`, `verification-wave.yml`). The 2026-12-30
gate's deferred verification across the mxg stack: the wave is data — every
repository with the `feat/mxg-stack` branch (the `MXG-STACK.md` table plus
the `metanorma/mxg` runner), its PR, local worktree path candidates and the
targeted spec globs. `VerificationWave::Runner` records each repository's
branch, commit and bundle state (`bundle check`; `bundle install` only with
`--install`), runs each targeted spec file in its own process with the
rspec JSON formatter and aggregates the pass/fail counts into a `Report`
(JSON + Markdown per repository, with the known post-migration flags named);
nothing is fetched, checked out, committed or pushed. The script selects
repositories with `--repo`, filters spec paths with `--only`, and exits
non-zero when any repository fails.

**Node contract and families** (`node_contract.rb`, `node_family.rb`)
`NodeContract` gives every node a versioned shape: stable `address_for`
(canonical → `anchor:` → `node:<kind>/<id>`), kind, schema CURIE, aliases,
variants, title, content hash, attributes and typed relations
(`contains`/`spine`/`resolves`/`cites`/`derived-from`/`attaches`), with
adapters for collection `InformationNode` and `GraphObject`.
`NodeFamilies` registers the families (document, bibliography, identifier,
concept, schema, plugin, data, math, diagram, profile, custom) and maps
every kind in `models.yml` to a family; unknown kinds are validation
diagnostics.

**OutputModels and artifact kinds** (`output_models.rb`, `artifact_kind.rb`).
`OutputModels` catalogues the canonical intermediate models (`SiteModel`,
`PublicationModel`, `DocumentModel`, `CollectionGraphModel`,
`SchemaPayloadModel`, `VocabularyModel`, `DiagnosticsModel`,
`ProjectionOutputModel`); `ArtifactKinds` registers each artifact kind as a
capability package — model kind, output model, profile kind, serializer
name/action, profile kind and emit lambda (`site-spa`, `site-static`, `pdf`,
`document-html`, `document-xml`, `document-set`, `collection-graph`,
`schema-payloads`, `vocabulary`, `diagnostics`, `projection`). Adding a
kind is a registration.

**Projection language** (`projection.rb`, `projection/*`). Declarative
pipeline: `select` (typed `Query`: kinds, ids, ancestor kinds, depth,
metadata/predicates with eq/ne/in/exists/prefix/contains, variant fields) →
`compose` (spine/source order, include/exclude, collapse, context) →
`derive` (registered transforms with typed parameters; `fold-amendments`,
`index-by-kind`, `fold-amendment-state`, `locale-variant-routing`,
`evaluate-formulas`, `interop-map`) → `label` (LADL profile binding) →
`present` (profile
binding per artifact kind) → `emit` (artifact kind, layout destination,
route path template). `Evaluator#evaluate` is pure —
(graph, definition, parameter bindings, profiles) → OutputModel + Diagnostics
+ Lineage — with pre-build diagnostics for unknown fields/operators,
unknown node families, empty selections, duplicate routes, invalid
artifact kinds/profile references, and parameter constraint failures. A
projection definition also declares a `fidelity` contract.

**Projection result cache (#17)** (`projection/result_cache.rb`). Each
build evaluates the declared projections through a content-addressed result
cache under `build/cache/projections/<cache_key>.json`: `Evaluator` exposes
`selection_cache_key` (definition hash, bindings, profiles and the selected
composed node content hashes — identical to the evaluation lineage
`cache_key`), so `Projection::Plan` checks the cache before evaluating. A
clean evaluation (no diagnostics) is stored as its canonical report; on a
later build with an unchanged key the OutputModel, diagnostics and lineage
are hydrated from the report without re-running the derive/present/emit
stages. Evaluations that report diagnostics are never cached and are
re-evaluated every build; corrupt or mismatched entries are ignored, counted
in `invalid_reads` and rewritten. `build/report.json` records
`cache.projections` (`enabled`, `hits`, `misses`, `invalid`); `build --no-cache`
(or `cache: false`) reads and writes no projection cache entries.

**Variant axes as projection parameters (#22)**. A projection declares typed
`parameters:` (string/integer/boolean/enum, default, `values`); the
rendering configuration's `variants:` block (edition, locale, language,
script, stage, amendment, direction) binds them through
`Projection::Plan` — configuration variants first, then the configuration's
parameter defaults, then the definition's own default — and the evaluator
resolves the bindings against the collection graph as variant filters
(`effective_variant_filter`); a query's own variant predicate takes
precedence over a parameter binding. The S-4, PDFA and SMOL rendering
configurations declare their variant axes this way (`s4-views.yaml`,
`pdfa-views.yaml`, `smol-views.yaml`), so one edition query selects 4.9.0 and
4.10.0 from the same graph by binding, one node identity is addressed in
several locale variants, and script/direction are first-class axes alongside
the amendment-state fold and locale-variant routing transforms below.

**Amendment-state fold and Records of Updates (#39)**
(`projection/amendment_fold.rb`, `projection/derived_views.rb`). Typed
update/amendment records (`UpdateRecord` with sequence, effective date,
`CircularLetterCitation`, `UpdateChange` insert/replace/remove units and
`amends`), edition state nodes (`StateNode`, `AmendmentState`), change
packages (`NodeDiff`/`ChangePackage`) and the `RecordsOfUpdates` artifact
(`RouPage`, `RouPagination`). The `fold-amendment-state` derive transform
reconstructs the edition state at amendment N from the base edition + update
records, rewrites entries from the state, drops update-record entries and
contributes the OutputModel-level `amendments` view (folded state, RoU,
change package); `through`, `per_page`, `identity` and `route_prefix` are
transform parameters. The fold is scoped to the entries the projection
selected (variant bindings, kind filters and compose scope the derived state
the same way they scope the entries); `DerivedViews.build(entries:, …)` folds
supplied entries without graph nodes, and an empty selection without an
identity/edition falls back to the identity-derived default route prefix.
Fold, change package and RoU are pure operations
(`AmendmentFold::Evaluate`, `ChangePackageDiff`, `RecordsOfUpdatesBuilder`,
`Artifacts`) with identity-derived RoU pagination routes
(`records-of-updates/<identity>.html` or
`records-of-updates/<identity>/<page>.html`) and `mxg:amendment/*`
diagnostics (invalid record/node, duplicate node/sequence, unknown
amendment, target missing, conflict, invalid pagination, circular-letter
missing). `DerivedViews.build` evaluates the views from corpus
NodeContracts directly.

**Locale variants, script/direction and variant routing (#40)**
(`projection/locale_variants.rb`). One node identity addressed in several
locales (`LocaleVariant`: shared identity, anchor, locale/language/script,
direction `ltr|rtl|ttb|btt`, vertical layout, edition/prerelease, render
profile) with `LocaleParityEvaluator` (identical anchors, required trilingual
locales, anchor/duplicate diagnostics), `CapabilityChecker` over per-profile
`RenderCapability` declarations (vertical layout, bidi, semantic punctuation,
directions, scripts; emits `html_dir` / `writing_mode` render descriptors),
and `VariantRouter` deriving per-variant paths, hreflang, alternates
(including `x-default`) and symbolic `latest` / `latest-prerelease` selector
routes from `RoutingPolicy` templates. The `locale-variant-routing` derive
transform annotates entries with
`variant_route`/`hreflang`/`alternates`/`html_dir`/`writing_mode` and
contributes the OutputModel-level `locale_variants` view (parity,
capabilities, routing). Diagnostics are typed `mxg:locale/*` (invalid
variant/capability/policy, missing render profile, capability
direction/bidi/vertical/punctuation/script, route collision, anchor
mismatch/collision, duplicate variant, parity-missing-locale).

**Evaluable formula values at usage (#41)** (`projection/formula.rb`).
Lutaml-model declarations for a formula node (presentation and semantic
expression tree), numeric semantics (exact rational arithmetic with
precision/rounding or IEEE 754), the evaluation contract tiers (core
operators/constants, UnitsML quantities, versioned domain vocabulary symbols
with Glossarist concept bindings) and instance bindings; `Formula::Evaluate`
evaluates numeric, quantity/unit and boolean formulas with deterministic
reports, dimension and type checks and typed `mxg:formula/*` diagnostics.
The `evaluate-formulas` derive transform evaluates every selected entry
carrying a formula payload (a `formula:` attribute, or the formula fields
carried directly by a formula node) at usage — with the formula's declared
numeric semantics, UnitsML units and evaluation contract, and the
transform's `environment` bindings (an entry's `environment` attribute
merges over them) — attaching the typed evaluation report as derived
`formula_evaluation` data and contributing the OutputModel `formulas` view
(`evaluations`, `valid`); evaluation errors become projection diagnostics.
`DerivedViews.build(nodes:/entries:, formulas: {environment:, contract:,
attribute:})` evaluates the same view standalone, and
`Agent::EvaluateOperation` (`mxg agent evaluate`) evaluates a formula request
with instance bindings.

**Interop projections** (`interop.rb`, `interop/*`). Declarative mappings from
the projection OutputModel to external vocabularies — RDF/JSON-LD/Turtle/
N-Triples over SKOS (`concepts → skos:Concept`), QUDT/OM (`units → qudt:Unit`
+ `om:Unit`, with unit factor/offset conversion), CITO/SPECIF
(`requirements`), ODRL (`permissions`, IRI-valued properties), URN/DOI
identifier minting and vocabulary federation hooks (`skos:exactMatch` to
external identifiers). The mapping is data (lutaml-model declarations
round-tripped through YAML/JSON: vocabularies, kind mappings, property
mappings, address/alias translation, stem rules, units, locale tags,
identifiers, federations); `Interop::Validator` and `Interop::Evaluator` are
deterministic and report `mxg:interop/*` diagnostics (unknown
kind/prefix/unit, invalid template/address/identifier, conflicting unit
conversion, missing required property, unmapped locale). Locale/edition
variants of one address merge on the shared subject IRI.
`Interop.evaluate` / `Interop.map` map a `Projection::Result` or OutputModel;
`Interop.emitter` / `Interop.emit_artifact` emit through the registered
artifact kinds (`interop-jsonld`, `interop-turtle`, `interop-ntriples`,
`InteropModel`), and the `interop-map` derive transform maps entries inside a
projection definition. The interop and adhoc LML output models, artifact
kinds and derive transforms register when the library loads (and survive an
artifact-kind registry reset), so projections accept them in the `emit` and
`derive` stages without an explicit require. Reference fixtures live under
`spec/next_graph/fixtures/interop/`.

**Federated source file adapter (#56).** `Federation::FileAdapter`
(`federation.rb`) is a live-source adapter for protocol `file`: the
`LiveSource` URI is a local JSON file (or `file://` URI) holding either a
JSON array of `Federation::Record` objects or `{"records": [...]}`. Records
without a source/vocabulary inherit the source id/vocabulary; matching
follows `StubAdapter` (identifier when given, edition when the record
declares one). Missing URIs/files and malformed documents raise typed
`Federation::Error`s (`mxg:federation/missing-uri`, `source-unreadable`,
`malformed-source`), which `VocabularyFederation#resolve` reports as
`mxg:federation/fetch-failed` diagnostics; the adapter can be registered
alongside other protocol adapters to resolve identifiers across federated
sources.

**Revision pinning (#43)** (`projection/revision_pin.rb`,
`projection/revision_identity.rb`). A `RevisionPin` is the serializable
(lutaml-model) address of a statement together with the edition/revision
it was verified against (`address`, `edition`, `revision`, `as_of`,
`date_type`, `amendment`, `relation`, `content_hash`). Typed identities
name formula and vocabulary subjects: `FormulaPinIdentity` (formula
address, source node, target symbol and domain vocabulary/version) built by
`RevisionPin.for_formula` from a real `Formula::FormulaNode`;
`VocabularyPinIdentity` (vocabulary, version, symbol, Glossarist concept,
source) built by `RevisionPin.for_vocabulary` from a real `Formula::VocabularyTier`
(and a `SymbolDeclaration`); the pin's content hash is the canonical digest of
the formula / declaration (or tier). `RevixRevision` (dates, amendments,
relation) maps to and from pins (`revix_revision`, `with_revix`,
`from_revix`), and `PinnedReference` binds a pin to a node anchor (the pin's
own address wins, else the anchor). `RevisionPinResolver` resolves node pins
by address/id (edition + content hash) and formula/vocabulary pins by their
typed identity against formulas, vocabularies or nodes carrying the payload,
reporting `mxg:revision/pin-unresolved` (error), `pin-edition-mismatch`
(error), `pin-identity-mismatch` (error) and `pin-stale` (warning).
`Evaluator.new(..., pins:)` (pins as `RevisionPin`, `PinnedReference` or
hash literals) validates pins (`mxg:projection/invalid-pin`), resolves them
in the `pin` stage, attaches `revision_pin` derived data to matched entries,
reports diagnostics and records the pin reports in the lineage `pins`.
`ChangeStream#pin_report` reports typed pins through the shared resolver
(current / stale / unresolved) alongside node pins, and `mxg resolve --pin`
resolves a pin (including a typed formula/vocabulary pin) against a graph
snapshot.

**Adhoc LML node families** (`adhoc_lml.rb`, `adhoc_lml/*`). Users declare a
new typed node family as content — a lutaml-model declaration (YAML/JSON) or
an LML model source (`Declaration.from_lml`) — with a kind reference
(`namespace:type@version`), governance (`authority`, `maintainer`, `license`,
`source`) and typed fields. `Validator` enforces who mints kinds (reserved
built-in namespaces, namespace bindings), field names/types, and version
governance (version conflict, regression and breaking-change compatibility —
breaking changes need a major version bump). `Compiler` builds a real
`Lutaml::Model::Serializable` class with `key_value` + XML mappings, so the
kind round-trips through JSON/YAML/XML/key_value; `adhoc-json`, `adhoc-yaml`
and `adhoc-xml` artifact kinds (`AdhocLmlModel`) serialize documents through
the existing serializer registry (`AdhocLml.register!`). `Registry#register`
registers the declaration's `NodeFamily` through `NodeFamilies.register`, and
`apply_to_catalogue` adds its `GraphKind` to a `GraphKinds` catalogue;
`GraphValidator` accepts registered adhoc kinds for data sources, model
targets and ports (or kinds injected via `kind_registry:`). `Registry#hydrate`
validates instance data (required fields, types, collections, allowed values,
unknown fields) and `#node` builds a `GraphModel` of the adhoc kind that the
node contract and projection views select like any other kind.

**Composed configuration and schemas** (`config/file.rb`,
`graph_config_loader.rb`, `graph_schema_generator.rb`). One schema-versioned
config model composes `input.yml`, `processes.yml`, `output.yml` (or one
file) with `include:` and typed sections: sources, views, layouts, profiles,
variants/parameters, transforms, projections, outputs, site block;
`mxg validate`, `mxg plan --json`, `mxg build`, `mxg config show --resolved`
run over it. `mxg plan --json` also prints the declared projection
definitions (the composed config's own and those declared by rendering
configuration data sources) with their resolved parameter bindings and
emits, without evaluating them. The four legacy JSON Schemas under
`schemas/` are generated from one Ruby definition
(`script/generate_schemas.rb`).

**LML SSOT schemas and version policy (#33)**
(`lml_schema.rb`, `lml_schema_generator.rb`, `lml_schema_validator.rb`,
`lml_schema_version_policy.rb`). The lutaml-model config/projection classes
are the single source of truth: `LmlSchemaGenerator` exports one LML model
definition per model (`generated/schema/lml/**/*.lml`), projects them to
JSON Schema (`generated/schema/json/{data-source,processes,output,config}.schema.json`),
generates Ruby bindings (`generated/bindings/ruby/next_graph_generated.rb`)
and the version manifest (`generated/schema/manifest.json`), and
`script/generate_lml_schema.rb --check` fails CI on drift;
`script/generate_ts_bindings.rb --check` checks the TypeScript bindings
derived from the same schemas. Every config file the loader reads — roots,
`include:` targets and nested descriptors — is validated additively against
the generated JSON Schema by `LmlSchemaValidator`: `mxg:schema/*`
diagnostics (`missing-key`, `unknown-key`, `invalid-type`, `pattern`,
`min-length`, `min-items`, `one-of`, `any-of`, `const`, `enum`) carry the
YAML pointer and origin line and never duplicate a legacy `mxg:config/*`
diagnostic at the same position. `LmlSchemaVersionPolicy` adds the
compatibility contract per document (`exact` match on `supported_versions`,
`compatibility: exact`, `migration: none`) and emits
`mxg:schema/missing-version` / `mxg:schema/unsupported-version` with the
offending `schema_version`, the supported versions, the compatibility and
migration policy and the YAML line. CI runs both `--check` scripts and
`mxg validate` over the pilot configurations.

## Build engine and corpus utilities (#107–#109)

`mxg build` carries the build-engine flags: `--compile/--no-compile` skips
the Metanorma compile and reuses the existing outputs, `--ext html,xml`
overrides the schema-doc output formats, `-s/--schemas-all-path FILE`
writes the merged all-schemas manifest, `--no-valid` disables Metanorma
document validation, `--unresolved-eref-markers` emits unresolved-eref
spans, `--jobs N` bounds the per-schema export worker pool,
`--incremental [--state-file FILE]` re-renders only changed schemas and
their transitive USE-FROM/REFERENCE dependents (state default
`plain_schemas/.suma-build-state.json`), and
`--provenance FILE [--sign minisign|sigstore [--sign-key KEY]]` writes
(and signs) the sha256 provenance manifest.

- **Schema cache** (`SchemaCache`, `NullSchemaCache`, `SchemaBatchLoader`):
  content-addressed `.exp` and parsed-Expressir entries keyed by the source
  bytes and the Expressir/engine versions, enabled by
  `SUMA_SCHEMA_CACHE_DIR` (unset = disabled null cache); hit/miss counters
  and batch parse warm-up.
- **Incremental plan** (`CorpusGraph`, `BuildPlan`): schema source digests
  diffed against the state; changed schemas expanded to their transitive
  dependents; only selected schema docs re-render.
- **Render reuse key** (`SchemaRenderKey`): per-schema key over the
  generated adoc, compile configuration, schema source and rendering
  toolchain, stored beside outputs as `.mxg-render-key`; an unchanged key
  with outputs present skips compilation.
- **Site freshness** (`SiteBuild`): key over the site source tree
  (generated trees/render copies/Relaton cache excluded) and the render
  toolchain, recorded with produced files in `_site/.suma-site-build.json`;
  an unchanged site skips the collection render.
- **Determinism** (`OutputCanonicalizer`): generated manifest-node UUIDs
  become position-derived UUIDv5s and the random root type marker the fixed
  `MXGMXGMX`, preserving source UUIDs.
- **Provenance** (`Provenance`, `mxg provenance verify|sign`): canonical
  JSON sha256 manifest of inputs/outputs plus toolchain; verify recomputes
  digests and reports unrecorded files under recorded output roots (build
  metadata excluded); minisign and keyless sigstore signing; the
  `release-provenance` workflow signs a release manifest with cosign.

Corpus utilities:

- `mxg export FILES... -o DIR [--annotations] [--zip] [--profile iso10303|generic|ifc] [--jobs N]`
  exports manifest entries under their profile category directories or
  standalone `.exp` files; `--publication SCHEMA_ID MANIFEST` writes the
  lead schema's transitive USE-FROM/REFERENCE closure flat under
  `<output>/<lead_id>/`. `--format owl|jsonschema` keeps the corpus
  projection export over one schema manifest.
- `mxg generate-schemas SITE_MANIFEST SCHEMA_MANIFEST [-e PATTERN]` builds
  a schema manifest from a Metanorma site manifest (path exclusion like
  `*_lf.exp`).
- `mxg reformat PATH [-r]` reformats EXPRESS files.
- `mxg convert-jsdai XML IMAGE OUT` converts a JSDAI figure to SVG + EXP.
- `mxg check_svg_quality [PATH] [--format terminal|json|yaml]` scans SVGs
  with the eikogram-svg profile and reports by error count/format.
- `mxg expressir SUBCOMMAND ...` passes through to the Expressir CLI.

## Open points

- Whether a per-document descriptor is also unified to the `data_sources`
  list (the demo shape keeps `document:` + vocabulary keys).
- The SI Brochure data source path `sources/bipm-resolutions/resolutions`
  stands in for the `~/src/edoxen/bipm-resolutions/resolutions` checkout
  (156 `DecisionCollection` files: CGPM 23 meetings, CIPM, etc.).
- `processes.yml` / `output.yml` for `1-site-manifest` (in `mxg-pilot-data`)
  are not written yet — it is the flat 68-document input declaration;
  `2-bipm-si-brochure/` is the document-level start
  (source file → ceradoc document model → Metanorma HTML),
  `2-bipm-si-brochure-includes/` adds the include layer,
  `4-pdfa-site/` has tracked `processes.yml`, `output.yml` and `pdfa-views.yaml`,
  and `3-suma-iso-10303*/` and `6-iho-s4/` are complete collections
  (documents → collection graph → site + publication PDF).
- `mxg` implements the methods the samples use: `ceradoc.parse`,
  `ceradoc.parse-documents`, `ceradoc.incorporate`, `ceradoc.attach`,
  `liquid.render`, `metanorma.html`, `metanorma.compile-documents`,
  `metanorma.collection-graph`, `metanorma.collection-site`,
  `metanorma.collection-pdf`, the expressir and plugin methods. The Annex 1 Liquid template is a simple rendering of
  the DecisionCollection (meeting → decisions → considerations/approvals/
  actions), not the hand-edited text of the checked-in annex files. The
  French brochure follows.
- The metanorma validation gate (`RELATON_2` / `person` on
  `Relaton::Bib::Contributor`) needs a relaton fix; the sample runs the
  metanorma steps with `validate: false` until then.
- The root `Gemfile` / `Gemfile.lock` pin the mxg stack branches listed in
  `MXG-STACK.md` plus `ceradoc` for `mxg`. Under plain RubyGems, activating
  metanorma leaves ~37 unresolved deps that make every later require crawl
  all 3,700 installed gemspecs (20+ min); under Bundler the same load takes
  seconds.
- The model-source families (standoc document model, relaton items, pubid
  `pubid:{flavor}`, LADL label style, diagram sources, plugin models) are
  catalogued and traversable, but their output processes (label assignment,
  diagram render, identifier parse, plugin templates → text / JS output
  models) are not yet wired into a sample `processes.yml`.
- Review follow-ups on the input definitions are tracked on the issue
  tracker (the earlier `REVIEW.md` notes are folded into `SPEC.md` and the
  issue history).
- The Suma and ISO 10303 SMOL/SRL replacement requirements, gap matrix and
  sign-off criteria are recorded in `SUMA-REPLACEMENT.md` (#82).
- Release readiness, gate evidence and owner decisions are tracked in
  `RELEASE-CHECKLIST.md` (#64, PR #68).
