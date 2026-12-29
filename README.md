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
`3-suma-iso-10303/`, `4-pdfa-site/`, `5-iso-10303-2/` and `6-iho-s4/` — live
in [metanorma/mxg-pilot-data](https://github.com/metanorma/mxg-pilot-data);
clone it beside this repository (the commands below address the cases as
`../mxg-pilot-data/<case>/...`) and run a case with
`bundle exec mxg ../mxg-pilot-data/6-iho-s4/input.yml`.

The normative spec is `SPEC.md`; machine-readable schemas are in
`schemas/data-source.schema.json`, `schemas/processes.schema.json` and
`schemas/output.schema.json`. `COLLECTION-MODEL.md` is the reference for the
Metanorma document-collection model (`Metanorma::Document::Collection`) the
runner drives.

The pilot corpora (in metanorma/mxg-pilot-data) are:

| directory | what it demonstrates |
|---|---|
| `1-site-manifest/` | a flat list of 68 documents from the SI Brochure suite |
| `2-bipm-si-brochure/` | SI Brochure en: source file → document model (ceradoc) → Metanorma XML → Metanorma HTML |
| `2-bipm-si-brochure-includes/` | SI Brochure en, the include layer: the 13 includes declared as sources; edoxen → Liquid → ceradoc → bipm document model → XML → HTML |
| `3-suma-iso-10303/` | nested part descriptors (ISO 10303 Parts 41–43), each with its Relaton record, document and `express:schema-manifest@1` schema source (`attach_to: _schemas`); the parts' documents and schema clause sets expanded from components; the collection site and complete-edition PDF through the document-collection pipeline (`smol-views.yaml`) |
| `4-pdfa-site/` | source-repository descriptors (`pdfa-documents`, `pdf-reference`); `NEEDS.md` and `DESIGN.md` — views, layouts, profiles, outputs, site, aliases |
| `5-iso-10303-2/` | glossarist concept roots, YAML data sources, generic Liquid templates (STEP Vocabulary); `processes.yml` — `glossarist.concepts`, `datastruct.data2text`, the ceradoc → metanorma XML → HTML chain |
| `6-iho-s4/` | a two-level collection of loose-leaf documents: S-4 → Parts A/B/C (nested `metanorma:collection@1` descriptors) → individually numbered Metanorma documents; every level's bibliographic record is a Relaton `relaton:bibdata@1` data source (`s4-bibdata`, `part-a/bibdata`, …); one `part` component expands over the parts; the collection graph drives the SPA site (left nav S-4 > Parts > Sections, right in-document contents, cross-document anchors routed) and the single complete-edition PDF (`s4-views.yaml`) |

The real source checkouts are `~/src/mn/bipm-si-brochure`,
`~/src/mn/iso-10303`, `~/src/mn/mn-samples-pdfa`,
`~/src/pdf-association/spec-pdf-core`; the Edoxen data is
`~/src/edoxen/bipm-resolutions/resolutions` (`edoxen-model/models/*.lutaml`
is the LML model; `bipm-resolutions/resolutions/*.yaml` are the
`DecisionCollection` files). The IHO S-4 slice in `6-iho-s4/` is
self-contained (two booklets per part); its source of truth is
`metanorma/iho-s-4` (Ed 4.10.0, `~/src/wt/iho-s4-collection-graph`).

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
| document model — sections, blocks, terms | `ceradoc:document@1` (the ceradoc CoreModel document — what `ceradoc.parse` / `ceradoc.incorporate` produce); `metanorma:document@1` (standoc document model); content objects `metanorma:section@1`, `metanorma:annex@1`, `metanorma:paragraph@1`, `metanorma:block@1`, `metanorma:clause@1`, `metanorma:figure@1`, `metanorma:table@1`, `metanorma:formula@1`, `metanorma:math@1` | `~/src/mn/standoc-models/standoc/models/**/*.lml`, `~/src/mn/standoc-models/<flavour>/models/*.lml` |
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

The `metanorma-plugin-*` processors are rewritten as graph processes in this
framework: each block/macro is a processor method (above: `processor` +
`method`) with `input` → `args` → `output`; its Liquid template is a
`template` output.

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
[--check]` (the root `Gemfile` pins `metanorma`, `metanorma-bipm`,
`ceradoc`, `thor`). A CONFIG is a deliverable/output file (e.g.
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

(The root `Gemfile` pins `metanorma`, `metanorma-bipm` and `ceradoc`.)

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

**Compiling the leaves** (`metanorma.compile-documents`). A source whose
include tree stays inside the document directory compiles as the original
file — Asciidoctor resolves those includes itself, as the production
`SourceCompiler` does — so compile errors of the original are reported as
such. Only a source whose include tree leaves the document directory (the
compile's include jail) compiles from the ceradoc-resolved document model
serialized beside the outputs — and only after the **fidelity gate**:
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
the SMOL "all parts"
deliverable needs descriptors for parts 44–51 (the legacy manifest files are
no longer read).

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

## Runner model and verification (M1/M3)

The runner beyond the workflow engine:

**Diagnostics** (`lib/next_graph/graph_diagnostic.rb`,
`graph_diagnostic_report.rb`, `graph_config_schema.rb`). Every validation,
config, resolution, lock and parity finding is a `GraphDiagnostic` with a
namespaced `code` (`mxg:config/*`, `mxg:validation/*`, `mxg:resolution/*`,
`mxg:execution/*`, `mxg:lock/*`, `mxg:parity/*`, `mxg:a11y/*`,
`mxg:link/unresolved-need`), severity, message, origin `path:line`,
`message_ref` + typed `params`, remediation and origin channel. `mxg
validate` / `mxg build` emit text, JSON, SARIF 2.1.0 or navigable HTML
(`--format`, `--report FILE`); errors fail the build and `--strict` (or
`strict: true` in the composed config) promotes warnings to failures.
`mxg build` also writes `build/report.json` and
`build/collection/diagnostics.json`.

**Build report, cache, lineage, lock, GC.** `mxg build` runs the DAG with a
content-addressed target cache (`build/cache/`, per-source and per-process
content keys), records each step's status (`built`/`cached`/`source`),
duration, memory and cache key in `build/report.json` together with node
counts, cache hits/misses and artifact file checksums. Each output gets a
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

**Cross-artifact parity harness** (`mxg parity CONFIG...`, `mxg build
--parity`; `graph_parity.rb`). Over outputs sharing a view: every view
entry in every emission (with both sides on a renamed/missing route or
entry), emission routes and links resolve (`href`/`src`, fragments and
anchors), PDF coverage against site entries, SPA bundle audit (bundle files,
duplicate routes, data chunks and their asset srcs, search-index coverage,
sitemap vs routes, redirects, `start_route`, variant index and symbolic
latest/prerelease routing, shell accessibility), and static-site audit
(required files, sitemap routes, search index, links/anchors, asset src
resolution, a11y: doctype/lang/main/duplicate ids/image alt/button label/h1).
Builds write emission summaries to `build/collection/emissions/<output>.json`
so parity can be re-run on existing outputs.

**Node contract and families** (`node_contract.rb`, `node_family.rb`).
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
`index-by-kind`) → `label` (LADL profile binding) → `present` (profile
binding per artifact kind) → `emit` (artifact kind, layout destination,
route path template). `Evaluator#evaluate` is pure —
(graph, definition, parameter bindings, profiles) → OutputModel + Diagnostics
+ Lineage — with pre-build diagnostics for unknown fields/operators,
unknown node families, empty selections, duplicate routes, invalid
artifact kinds/profile references, and parameter constraint failures. A
projection definition also declares a `fidelity` contract.

**Composed configuration and schemas** (`config/file.rb`,
`graph_config_loader.rb`, `graph_schema_generator.rb`). One schema-versioned
config model composes `input.yml`, `processes.yml`, `output.yml` (or one
file) with `include:` and typed sections: sources, views, layouts, profiles,
variants/parameters, transforms, projections, outputs, site block;
`mxg validate`, `mxg plan --json`, `mxg build`, `mxg config show --resolved`
run over it. The four JSON Schemas under `schemas/` are generated from one
Ruby definition (`script/generate_schemas.rb`); CI runs
`--check` for drift and validates the pilot configurations.

## Open points

- Whether a per-document descriptor is also unified to the `data_sources`
  list (the demo shape keeps `document:` + vocabulary keys).
- The SI Brochure data source path `sources/bipm-resolutions/resolutions`
  stands in for the `~/src/edoxen/bipm-resolutions/resolutions` checkout
  (156 `DecisionCollection` files: CGPM 23 meetings, CIPM, etc.).
- `processes.yml` / `output.yml` for `1-site-manifest` and `4-pdfa-site` (in
  `mxg-pilot-data`) are not written yet — `2-bipm-si-brochure/` is the document-level start
  (source file → ceradoc document model → Metanorma HTML),
  `2-bipm-si-brochure-includes/` adds the include layer, and `3-suma-iso-10303/`
  and `6-iho-s4/` are complete collections (documents → collection graph →
  site + publication PDF).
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
- The root `Gemfile` / `Gemfile.lock` pin `metanorma`, `metanorma-bipm`,
  `ceradoc` for `mxg`. Under plain RubyGems, activating metanorma leaves
  ~37 unresolved deps that make every later require crawl all 3,700 installed
  gemspecs (20+ min); under Bundler the same load takes seconds.
- The model-source families (standoc document model, relaton items, pubid
  `pubid:{flavor}`, LADL label style, diagram sources, plugin models) are
  catalogued and traversable, but their output processes (label assignment,
  diagram render, identifier parse, plugin templates → text / JS output
  models) are not yet wired into a sample `processes.yml`.
- Review follow-ups on the input definitions are tracked in `REVIEW.md`.
