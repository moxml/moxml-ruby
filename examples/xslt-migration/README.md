# Browser XSLT → server-side moxml migration

Chrome disables XSLT for Stable users outside Origin Trial/Enterprise
Policy in **Chrome 158 (2026-11-17)** and ends those exceptions in
**Chrome 176 (2027-08-17)**; Firefox and WebKit have signaled removal
plans. Microsoft's server-side `XslCompiledTransform` supports XSLT 1.0
only, so XSLT 2.0/3.0 features, `document()` and bounded-memory
transforms need a capable server-side processor. moxml's pure-Ruby XSLT
2.0/3.0 lane plus record-window streaming is that server-side path.

## What to replace

| Browser pattern | Server-side replacement |
|---|---|
| `<?xml-stylesheet type="text/xsl" href="catalog.xsl"?>` | Fetch/read the XML source; call `sheet.apply_to_string(document)` or `sheet.stream_records(...)`; serve the resulting HTML/XML/text. |
| `new XSLTProcessor(); processor.importStylesheet(xsl); processor.transformToFragment(xml, document)` | `Moxml::XSLT.compile(File.read("catalog.xsl"), context: ctx)` then `apply_to_string`/`apply_to` on the server. |
| Client fetches XML + XSLT and transforms per user | Cache the compiled `Stylesheet` (thread-safe per request context) and stream/apply on the server; send only rendered output. |
| `xsl:message` warnings | Capture/route through your logging pipeline; moxml raises `Moxml::XsltError` on compile/transform failures. |

## Run the examples

```sh
# Whole-document HTML transform (catalog.xsl, XSLT 1.0 syntax on the Ruby lane)
ruby examples/xslt-migration/server_side.rb

# Bounded-memory record stream (record-feed.xsl, XSLT 2.0)
ruby examples/xslt-migration/server_side.rb --stream
```

The repository-level `moxml` CLI does not ship an XSLT subcommand; use
the library API or wrap the two commands above in your worker
endpoint. For large XML feeds, use `Moxml::XSLT#stream_records` /
`Moxml::XSLT.stream_records`; see `docs/_pages/xslt.adoc` for the
supported-construct matrix.

## Security hardening for untrusted stylesheets

- **Do not accept arbitrary stylesheets from end users.** Treat an
  uploaded XSLT as executable code; allow-list stylesheets or versions.
- **Restrict resource access.** The Ruby lane's `document()` and
  `unparsed-text()` resolve local files relative to the stylesheet
  `base_uri` (or a supplied `resolver`). Pass a resolver that allow-lists
  only the intended data directory and rejects everything else. The
  Schematron validator explicitly refuses network URIs by default; apply
  equivalent policy to XSLT workloads.
- **Bound the input and records.** Use
  `stream_records(..., max_record_bytes: N)` for feeds; a record bigger
  than the bound raises `Moxml::XsltError` instead of exhausting memory.
  Reject XML DOCTYPE/external entities (moxml's default parse profile
  already rejects DOCTYPE).
- **Set time/size limits at the worker boundary** for CPU-heavy
  transformations and isolate the transform process from secrets.
- **Validate outputs** before serving/building them (`moxml validate`
  or `Moxml::Validation`).

## Windows / `XslCompiledTransform` gap

If you migrated to `XslCompiledTransform` on IIS/.NET, your XSLT is
limited to 1.0 (no `xsl:function`, ternary `if`, sequences, `matches`,
grouping, XSLT 2.0/3.0 constructs). moxml's Ruby lane handles XSLT
2.0/3.0 stylesheets on any host (including Linux containers alongside
.NET services) and has no browser/Origin-Trial deadline. For an
XSLT 1.0 stylesheet that already works, the same file runs unchanged.

## Timeline

- Chrome 143 (2025-12-02): deprecation warnings.
- Chrome 158 (2026-11-17): XSLT stops functioning on Stable outside
  Origin Trial/Enterprise Policy.
- Chrome 176 (2027-08-17): Origin Trial and Enterprise Policy expire.
- Verify current milestones at
  <https://developer.chrome.com/docs/web-platform/deprecating-xslt>.
