# The Metanorma document-collection model (`Metanorma::Document::Collection`)

Reference notes for the collection model next-graph drives (metanorma ≥ 3.6.17,
`lib/metanorma/document/collection/`; metanorma-iho ≥ 1.4.24). This is the
"new format": the legacy `Metanorma::Collection` (`collection.yml`,
`metanorma.yml`, `Metanorma::Collection#render`) is not used anywhere here.

## 1. The two inputs

**The collection graph** — a `Metanorma::Document::Collection::Graph`
(`graph.rb`): `schema_version`, `nodes` (`InformationNode`), `relations`
(`Relation`), `metadata`. Serialized as YAML
(`model/collection-graph.yaml` in `~/src/wt/iho-s4-collection-graph`) and
loaded with `GraphLoader.load_file(path)`; next-graph builds it in memory
(`MetanormaProcessor::CollectionGraph`).

- `InformationNode` (`information_node.rb`): `id`, `kind` (`KINDS`:
  publication, edition, part, division, section, annex, clause,
  update-record, document, attachment, …), `title`, `identity`
  (`Identity{canonical, aliases, content_hash}`), `variant`
  (`Variant{edition, locale, script, language, stage, amendment, direction}`),
  `source_bindings` (`SourceBinding{adapter, root, path, locator, revision,
  line}`), `payload` (`PayloadReference{family, ref, media_type, digest}`),
  `metadata` (free hash: `number`, `anchor`, `partnumber`, `role`,
  `collection`, …).
- `Relation` (`relation.rb`): `type` (`contains` | `xref` | `cite` |
  `amends` | `attachment-of` | …), `from`, `to`, `order`, `role`
  (`edition`, `part`, `section`, `clause`, `subclause`, …), `metadata`.
- `Graph` API: `node_by_id`, `resolve_all(reference, scope:)` (local id,
  canonical identity, alias), `ancestors_of`, `outgoing_relations`,
  `slug(text)`; `GraphScope.new(graph, collection:, edition:)` scopes by
  `metadata.collection` / graph-level `metadata.collection`.

**The rendering configuration** — a
`Metanorma::Document::Collection::RenderingConfiguration`
(`rendering_configuration.rb`), loaded by `ConfigurationLoader.load_file`:
`sources`, `collection`, `edition`, `variants`, `parameters`, `views`
(`View{name, query: NodeQuery}`), `layouts` (`OutputLayout{name, strategy,
group_by, path_template}`), `profiles` (`ProfileReference{name, kind,
version, source, options}`), `outputs` (`OutputConfig{name, kind, view,
layout, profile, destination, options}`), `site` (`SiteSettings`), `strict`.
`strict` is declared but not read.

- `NodeQuery` (`node_query.rb`): `kind`, `ids`, `parent`, `ancestor_kinds`
  (any structural ancestor of one of these kinds — e.g. clause entries under
  part nodes), `level`, `depth`, `metadata`, `predicates` (`field`, `operator`
  ∈ eq ne in exists prefix contains, `value`/`values`; `field:
  metadata.<key>`), variant fields.
- Layout strategies: `one-entry-per-file`, `one-entry-per-route`, `grouped`
  (`group_by: parent | root`), `single-publication`; `path_template`
  placeholders `{ancestor_path}`, `{slug}`, `{group_slug}`, ….
- Profile resolution (`ProfileResolver`): a `profile` with a `source` path
  (or a `metanorma-taste` package) resolves to a typed `SiteProfile` /
  `ThemeProfile` / `PdfProfile`; a profile with no source is reference-only
  metadata. next-graph's PDF profile names its XSL in
  `options.stylesheet: "gem:<gem>/<path>"` and resolves it in the action.

## 2. The pipeline API

```ruby
pipeline = Metanorma::Document::Collection::Pipeline.load(
  configuration: configuration_object,      # or config_path: "…-views.yaml"
  graph: graph_object,                      # or graph_path: "…-graph.yaml"
  root: sample_dir,
  builder_options: { payloads: {...}, payload_roots: {...} },
  serializer_options: { stylesheet: xsl_path, presentation_xmls: {...}, renderer: ->(...) {} },
)
pipeline.validate                      # ValidationResult
summary = pipeline.plan(output: "site_spa")     # or kind: "pdf"
result  = pipeline.build(output: "site_spa", destination_root: dir)
result.valid?; result.error_codes; result.diagnostics
result.output("site_spa").status       # planned | emitted | failed | skipped
result.emit_result("site_spa").files   # EmittedFile{path, media_type, content}
```

`SUPPORTED_KINDS = %w[site-spa site-static pdf document]`
(`pipeline.rb`). Any other output kind (`html`, …) is
`unsupported_output_kind` — a warning and `skipped` when planned, an error
when explicitly requested. `Pipeline.load(compile: true)` compiles `document`
nodes whose `source_bindings` hold an `.adoc` path and loads the presentation
XML into models (`SourceCompiler`); next-graph compiles in the graph and
passes the results in `builder_options` / `serializer_options`.

## 3. Payloads — typed document models

`SiteModel::PayloadCatalog` (`site_model/payload_catalog.rb`) resolves a
node's `payload.ref` (or node id, canonical id, alias; `#fragment`
qualifies a model inside a document) against `builder_options[:payloads]`:

- a **typed Metanorma document model** (preferred): loaded from the compiled
  presentation XML —
  `Metanorma::Mirror::Output::Pipeline::Steps::ParseXml.new.flavor_class("iho").from_xml(xml)`
  (the flavor's `Metanorma::<Flavor>::Document::Root`, or
  `Metanorma::StandardDocument::Root`); `payload_roots` holds the assets
  directory per ref;
- a `SiteModel::Content` (pre-rendered HTML) — no anchor indexing, so
  cross-document links and the right-hand contents stay unresolved.

With a model payload the builder (`site_model/builder.rb`) renders the entry
content through the flavor's HTML engine (`ContentRenderer`), indexes every
nested model's `id`/`anchor` (`ContentIndex` → `route#anchor`), rewrites
`href` targets through `ContentLinkResolver`, and extracts the in-document
headings (`HeadingExtractor`: `<h2>`/`<h3>` → `content.headings`; a fragment
page — no `.main-section` wrapper — includes its h1 clause heading).

**Fragment payloads** (`PayloadCatalog#resolve(node, ancestors:)`): a view
entry selected at clause/section grain (kind `clause`, `section`, `annex`,
`subclause`) carries no payload of its own. Its page content is the fragment
of that node inside the model tree of its nearest ancestor that resolves to a
payload: the node's payload model is searched by `metadata.anchor`, the model
element id (`metadata.model_id` on the graph node), `metadata.number` (the
S-4 loose-leaf section grain), then the normalized title. The matched model
node is rendered as a fragment with the ancestor's document root as context
(flavor labels, citation localities); `ContentIndex` gives the entry root
precedence over the same node nested in another entry, so cross-entry
anchors resolve to the clause route and shared document-qualified targets
(`<doc_key>#<anchor>`). A `section`/`annex`/`clause` node whose payload is a
whole document root resolves to its fragment inside that root, never to the
document cover. The resolver never slices rendered HTML.

**Model assets**: image nodes in the rendered model are rewritten to site
paths — relative sources resolve against the payload root
(`payload_roots[doc_key]`, emitted from `site_model/...` asset files);
model-absolute sources (a header `imagesdir` rebased to an absolute path,
e.g. the SMOL `imagesdir`) are read from the model and emitted under
`assets/content/<doc_key>/external/<digest>/<name>` as model embedded
files; data-URI images are externalized the same way. Both serializers emit
the referenced assets (`asset_files` / `model.embedded_files`) and list them
in the asset manifest / SPA bundle.

## 4. What the serializers emit

- **`site-spa`** (`SiteModel::SpaSerializer`, `spa_serializer.rb`):
  `index.html` shell + `404.html`, `site-bundle.json` (`routes`,
  `view_entries`, `navigation` tree built from entry breadcrumbs, `variants`,
  `search`, `profiles`, `assets`, `redirects`), per-route data chunks
  `data/<route-slug>.json` (`RouteChunk{route, entries}`), `sitemap.xml`,
  `robots.txt`, `asset-manifest.json`, `_redirects`, and `assets/` — the
  prebuilt Vue 3 + Pinia runtime (`data/site_runtime/app.iife.js`, `app.css`,
  `engine.css`) plus `site-content.js`. The runtime routes client-side,
  renders the left navigation tree and the right-hand in-document contents.
- **`site-static`** (`StaticSerializer`, `static_serializer.rb`): one
  self-contained HTML page per route (inline CSS/JS: `.site-toc` left nav,
  `.on-this-page` right rail from `content.headings`, breadcrumb, prev/next,
  search).
- **`pdf`** (`PdfSerializer`, `pdf_serializer.rb`): one `%PDF-` per route;
  the resolved PDF profile supplies the stylesheet (existence-checked) and
  the presentation XMLs are the sources — but the built-in renderer draws
  plain text with `pdfrb` (`route_lines`); it does **not** run XSLT. The
  seam is `serializer_options[:renderer]`: a Proc called as
  `(route:, sources:, stylesheet:, model:)` returning the PDF bytes.
  `SiteModel#entries_for_route(route)` gives the route's entries in
  structural order. next-graph's `EditionEnvelope` implements the renderer:
  it composes the entries' presentation XML under the collection's Relaton
  record (one clause per part, one per leaf — part from the entry's
  breadcrumb) and runs mn2pdf (`Metanorma::Output::XslfoPdf`) with the
  profile's stylesheet.
- **`document`** (`DocumentSerializer`): per-entry document envelopes.

## 5. IHO flavour hooks

`metanorma-iho` (`lib/metanorma/iho/`) contributes `SiteProfile`
(`themes/iho/site.yaml`: labels `view_labels`, `titles` templates for
edition/part/section/annex, `numbering.metadata_keys` number/anchor/partnumber/
sequence, `anchors.metadata_key: anchor`, `links.locale_variant`, profiles
`site-web`/`print-pdf`), `ViewPresenter`/`ViewPresentation` (derives
`ViewPresentation::Entry` from a collection `Entry`/node and the
`Collection::Graph`), `LocaleLabels` (labels from
`lib/isodoc/iho/i18n-<locale>.yaml`), `Amendment` (record folding),
`SpecificationNumber`.

None of these is called by the generic pipeline renderer: the pipeline reads
node `title`/`metadata` directly and the site profile is the generic
`Collection::SiteProfile` (brand/palette/typography) — loading the IHO
`site.yaml` through `ProfileLoader` fails with `unknown_profile_key`. To use
IHO presentation values, resolve them through `ViewPresenter` when building
the graph (titles/numbering/anchors) or in the action.

## 6. Sources

- metanorma gem: `lib/metanorma/document/collection/*.rb`,
  `lib/metanorma/document/site_model/*.rb`, `lib/metanorma/document/site/*.rb`
  (`Site::*`, `Html::SitePage` + `_site_*.liquid` templates — the
  per-document multipage site path, separate from the `SiteModel` serializers).
- metanorma-iho gem: `lib/metanorma/iho/{site_profile,view_presenter,
  view_presentation,locale_labels,specification_number,amendment}.rb`,
  `themes/iho/site.yaml`.
- S-4 acceptance slice: `~/src/wt/iho-s4-collection-graph`
  (`model/collection-graph.yaml`, `model/s4-views.yaml`,
  `docs/collection-graph.md`, `scripts/s4-collection-graph`).
- metanorma-document specs: `spec/fixtures/collection/site_pipeline/{s4,iso}/`,
  `spec/metanorma/document/collection/pipeline_spec.rb`,
  `site_model_spec.rb`, `site_spa_serializer_spec.rb`,
  `site_static_serializer_spec.rb`.
