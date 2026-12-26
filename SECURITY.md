# Security Policy

moxml is the XML processing model for the Metanorma, Lutaml and Relaton
ecosystems: it parses, canonicalizes and re-serializes untrusted XML, and its
canonical forms feed XML Signature verification. Reports are welcome and are
handled through the Ribose CVE Numbering Authority.

## Supported versions

Security fixes ship in the next patch of the current `0.6.x` line and are
published as GitHub Security Advisories with the patched version. The gemspec
floor (`required_ruby_version >= 3.0.0`) is unchanged by security releases.

| Version            | Supported          |
|--------------------|--------------------|
| 0.6.77 and later   | :white_check_mark: |
| < 0.6.77           | :x:                |

## Reporting a vulnerability

Please do not open a public issue for a security problem.

1. **GitHub private vulnerability reporting** — the "Report a vulnerability"
   button on this repository's Security tab
   (<https://github.com/moxml/moxml-ruby/security/advisories/new>). This is the
   fastest path: the report becomes a draft advisory only maintainers can see.
2. **Ribose Security Feedback form** — <https://www.ribose.com/security/feedback>
   if you prefer not to report through GitHub.

Include the moxml version, the adapter (`Moxml.new(:leptris)` default, or
`:nokogiri`, `:rexml`), the Ruby version, and a minimal document or script that
reproduces the behaviour. We aim to acknowledge within 3 business days and to
ship a fix in the next patch release; reporters are credited in the advisory
unless they prefer otherwise.

## What counts

In scope:

- Round-trip faithfulness on untrusted input — anything where the serialized
  document or the exposed DOM differs from the input in a way the caller did
  not ask for (entity references, CDATA, attributes, canonical forms).
- Crashes, heap corruption or aborts reachable through the public API,
  including worker threads and Ractors.
- Resource exhaustion on untrusted documents (quadratic or exponential parsing,
  regular-expression backtracking, entity expansion).
- Divergence between adapters that a consumer relies on for signatures or
  canonical digests.

The XML engines themselves (leptris, Nokogiri, libxml2, REXML) are separate
projects; engine-level memory-safety bugs belong upstream as well, and we will
help route them.

## Advisories

Published advisories are listed under
<https://github.com/moxml/moxml-ruby/security/advisories> and cross-published
as Ribose advisories at <https://open.ribose.com/security/advisories/>.

- RA-2026-12-26 / GHSA-rxc2-66gj-vrmx — untrusted XML data forges entity
  references via marker collision; fixed in 0.6.77.
