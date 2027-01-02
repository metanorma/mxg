# Runtime path interface fixture and contract notes (#47)

The MXG output path is two replaceable runtimes instead of a Java-only
stack:

```
presentation XML ──(flavor XSLT)──▶ XSL-FO 1.1 ──(FO → PDF backend)──▶ PDF
```

## XSLT lanes (`NextGraph::RuntimePath::Xslt`)

Two lanes share `Xslt.transform(stylesheet, source, lane:)`:

- `:leptris` — the native Leptris XSLT engine (`Leptris::XML::XSLT.parse`
  / `parse_file`). It supports XSLT 1.0–3.0 core instructions: template
  rules, modes, keys, attribute sets, `xsl:number`, `xsl:for-each-group` /
  `current-group()`, `xsl:sequence`, `xsl:perform-sort`, FLWOR `order by`,
  and the XSLT 3.0 arrow operator. Known blockers in the bundled engine:
  - stylesheet-defined `xsl:function` is not evaluated
    (`leptris/leptris#2703`);
  - legacy Xalan/Java extension functions (`xalan:nodeset`,
    `xalan:evaluate`, `java:*`) are not evaluated
    (`leptris/leptris#2693` lists Xalan/EXSLT compatibility aliases);
  - `parse_file` does not resolve relative `xsl:import` hrefs, so a flavor's
    PDF profile stylesheet (`data/<flavor>/outputs/pdf/pdf.xsl`, which only
    imports `lib/metanorma/<flavor>/xsl/*.xsl`) fails to compile; compile the
    imported stylesheet directly or resolve the import first.
- `:portable` — the pure-Ruby Moxml XSLT 2.0/3.0 lane over the XPath
  2.0/3.1 engine (`Moxml::XSLT.compile`), no native XSLT processor. It
  supports `xsl:function`, grouping, keys and relative imports; the bundled
  lane does not implement `xsl:perform-sort` or XPath 3.1 arrow
  expressions.

`XsltConformance` runs `xslt/conformance.yml` against both lanes. Every
case is either `supported` (the output must contain `expect`) or `blocked`
(the lane must raise the documented `error`, tracked by its `issue`); a
blocked case that starts producing `expect` is reported `fixed`, so an
engine upgrade turns the suite green without editing the fixture.

The Metanorma-shaped fixture stylesheets are:

| Fixture | Lane | Constructs |
|---|---|---|
| `xslt/metanorma_style_2.0.xsl` | `:portable` | keys, named template, `xsl:function`, grouping, `xsl:number`, attribute set, modes |
| `xslt/metanorma_style_3.0.xsl` | `:leptris` | FLWOR / `order by`, `xsl:perform-sort`, `xsl:sequence`, grouping |
| `xslt/legacy_xalan_1.0.xsl` | blocked | `xalan:nodeset` and `java:toUpperCase` (legacy flavor pattern) |

`xslt/presentation.xml` is the shared presentation-XML input.

`FlavorXsltAudit.installed` audits the real flavor XSLT stylesheets shipped
by the pinned flavor gems: the declared version, the Java/Xalan/EXSLT/Saxon
extension functions used, whether the native Leptris XSLT compiler accepts
the stylesheet, and the runtime-independence blockers (`blockers`). The
current legacy stylesheets are XSLT 1.0 and depend on Xalan Java extension
functions; the audit is the migration inventory towards XSLT 2.0/3.0
stylesheets with no Java extensions. The audit of the pinned flavor gems
currently finds 38 unique stylesheets, 35 accepted by the native Leptris
XSLT compiler; the 3 compile failures are the two relative-`xsl:import`
profile stylesheets (`data/iho/pdf.xsl`, `data/iso/outputs/pdf/pdf.xsl` —
`parse_file` does not resolve their relative import) and the IEEE
amendment/standard stylesheet, whose XPath literal contains a `$`
(`'...@#$%^...'`) that the native parser rejects ("Expected variable name
after $"). Those are engine gaps to report upstream, not stylesheet errors.

## FO → PDF interface (`NextGraph::RuntimePath::FoPdf`)

`metanorma.fo` is a Metanorma-shaped XSL-FO 1.1 interface fixture: page
masters (cover, odd/even body), a page-sequence master, running
headers/footers, blocks and inlines, a table with header/body, a list
block, a footnote, an external graphic, a basic link, `fo:page-number` /
`fo:page-number-citation-last`, vertical writing (`writing-mode="tb-rl"`)
and FOP vendor extensions (`fox:shrink-to-fit`, `fox:destination`) that the
front end must report as diagnostics rather than silently drop.

`FoPdf.summary(fo_xml)` parses the FO document through Moxml/Leptris and
reports the construct counts (`page_masters`, `page_sequences`, `blocks`,
`tables`, `lists`, `footnotes`, `images`, `links`, `page_number_expressions`,
`markers`, `vendor_extensions`, `writing_modes`); malformed XML or a
non-`fo:root` document raises a typed `mxg:runtime/invalid-fo` error.

`FoPdf.render(fo_xml:, output_path:, backend:, assets_dir:, fonts:)` hands
the FO document to a registered backend:

- `ArrolioFoBackend` (`:arrolio`, the default): available when the
  `arrolio` gem is installed. It compiles the document with
  `Arrolio::Frontend::Fo.compile(fo_xml)` → `Result{layout_spec, flowables,
  diagnostics}` (unsupported elements, properties and vendor extensions are
  typed `ARO-FO-001` / `ARO-FO-002` / `ARO-FO-003` diagnostics), lays out
  pages with `Arrolio::Engine::Paged.new(layout_spec:, flowables:).layout`,
  and writes PDF bytes with `Arrolio::Renderer::Pdf.new.render(pages, io:
  output_path, layout_spec:)`. When the gem is absent the backend raises
  `mxg:runtime/backend-unavailable` with remediation.
- Other backends implement `RuntimePath::FoPdf::Backend` (`name`,
  `available?`, `render(fo_xml:, output_path:, assets_dir:, fonts:)`) and
  register with `FoPdf.register(name, backend)`.

`FoPdf.render` writes the PDF, returns a `Result` with the PDF path, its
SHA-256, the backend name and the backend diagnostics, and raises
`mxg:runtime/pdf-missing` if the backend wrote no file.

## Specs

`spec/next_graph/runtime_path_spec.rb` covers the conformance suite, the
metanorma-shaped XSLT fixtures, the installed flavor XSLT audit, the FO
fixture summary, the Arrolio backend's unavailable diagnostic, and a real
Eikogram-backed backend registered over the FO fixture producing a valid
PDF (`%PDF-` bytes, SHA-256, diagnostics).
