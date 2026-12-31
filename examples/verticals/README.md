# Vertical validation recipes

CI-tested schemas, fixtures and runnable recipes for standards-heavy XML:

| Domain | Schemas / fixtures | What is tested |
|---|---|---|
| EN 16931 / Peppol UBL 2.1 | `schemas/en16931/ubl/` (OASIS UBL 2.1), `schemas/en16931/schematron/EN16931-UBL-validation-preprocessed.sch` | UBL XSD validation and EN 16931 Schematron rules (phase `EN16931model_phase`), valid + BR-52 negative |
| EN 16931 / CII D16B | `schemas/en16931/cii/` (UN/CEFACT D16B subset), `EN16931-CII-validation-preprocessed.sch` | CII XSD validation and Schematron (phase `EN16931-model-phase`) |
| Factur-X 1.10 / ZUGFeRD 2.6 (EN 16931 profile) | `schemas/factur-x-1.10/en16931/` | Profile XSD + Schematron + codedb (`document()`), effective 2027-01-04 |
| XRechnung 3.0.2 | `schemas/xrechnung/3.0.2/` | UBL XSD + XRechnung Schematron (includes, variables, `xsl:function` `xr:checkIBAN`), valid + BR-DE-15 negative |
| XBRL 2.1 | `schemas/xbrl/xbrli-2003-12-31/`, `examples/xbrl/` | Minimal taxonomy/instance XSD validation + XLink/XPath linkbase query (not a calculation engine) |
| NISO STS 1.2 | existing `spec/fixtures/xsd/niso-sts-1-2/` | Minimal `standard` document against the vendored NISO STS extended MathML 3 schema |
| JATS 1.4 | `schemas/jats/1.4/` | Journal Archiving article XSD validation |
| TEI P5 | `schemas/tei/p5/` | TEI P5 document XSD validation |
| OOXML / ODF / EPUB | `examples/office/` | XML part well-formedness + deterministic C14N/SHA-256 digests (full package schemas are not vendored) |

## Run

```sh
ruby examples/verticals/run.rb
ruby examples/verticals/run.rb --json
ruby examples/verticals/run.rb --filter xrechnung
bundle exec rspec spec/moxml/vertical_recipes_spec.rb
```

The manifest `recipes.json` pins each document, schema, adapter, Schematron
phase and expected outcome (validity, rule ids, C14N digest or XPath value).
XSD-heavy recipes select the `nokogiri` adapter (libxml2-backed XSD validator
in moxml); Schematron runs on the pure-Ruby XPath 2.0 lane.

## CLI

```sh
bundle exec ruby exe/moxml-validate invoice.xml \
  --xsd schemas/en16931/ubl/maindoc/UBL-Invoice-2.1.xsd \
  --schematron schemas/en16931/schematron/EN16931-UBL-validation-preprocessed.sch \
  --phase EN16931model_phase --adapter nokogiri --format json

bundle exec ruby exe/moxml-validate invoice.xml \
  --schematron schemas/xrechnung/3.0.2/schematron/ubl/XRechnung-UBL-validation.sch \
  --phase xrechnung-model --format sarif
```

Exit codes: `0` valid, `1` invalid/parse error, `2` usage/load/schema error.
Output is deterministic JSON, SARIF 2.1.0 or text.

## Provenance, licensing and refresh

- `schemas/PROVENANCE.md` records source URLs, release/effective dates,
  revisions and archive SHA-256 checksums. Upstream licenses are vendored next
  to the schemas (`schemas/en16931/LICENSE.txt`, `schemas/factur-x-1.10/LICENSE`,
  `schemas/xrechnung/LICENSE`; JATS/TEI/NISO STS notices are in their schema
  headers and provenance notes).
- Large or proprietary package schemas (full OOXML/ODF/EPUB) are intentionally
  not vendored; those recipes cover well-formedness and C14N/digest.
- Refresh steps are in `../../docs/_pages/validation-recipes.adoc`: fetch the
  official release, update checksums/provenance, update fixtures/manifest,
  run the runner + spec, and never loosen expectations silently.

## Runtime notes

- **Ruby** (this gem): native `Moxml::Schematron` over XPath 2.0/3.1 supports
  the `xslt2`/`xpath2` query bindings and the EN 16931/Factur-X/XRechnung
  rules used here. Known limitations: abstract patterns (`is-a`) must be
  preprocessed; `xsl:function` supports `xsl:param`/`xsl:variable`/`xsl:sequence`
  bodies; network includes/`document()` require an explicit resolver.
- **Rust / Python**: native Schematron validator is XPath 1.0 only and refuses
  `xslt2`/`xpath2`; these recipes have not been ported to those runtimes.
- **TypeScript**: Schematron is not exposed by the WASM runtime.
- **leptris XSD engine gap**: the full UBL schema set reports `xsd:attribute`
  declarations on `simpleContent` restrictions as undeclared on the leptris XSD
  engine; the recipes therefore pin `adapter: nokogiri` (libxml2-backed XSD)
  for XSD-heavy standards. The Schematron lane itself is adapter-independent.
