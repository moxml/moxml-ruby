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
as Ribose advisories at <https://www.ribose.com/security/advisories/>.

- RA-2026-12-26 / GHSA-rxc2-66gj-vrmx — untrusted XML data forges entity
  references via marker collision; fixed in 0.6.77.

## Supply chain & provenance

Release provenance and build artifacts are tied to this repository's
workflows; no long-lived registry tokens are stored in repository secrets.

### Release provenance

- **RubyGems (moxml-ruby and moxml-testsuite)** — `.github/workflows/release.yml`
  delegates to `metanorma/ci/.github/workflows/rubygems-release.yml`, publishing
  through the gem's RubyGems OIDC trusted publisher (no `rubygems-api-key`).
- **crates.io (moxml-rs)** — `.github/workflows/release.yml` exchanges the
  GitHub OIDC token for a short-lived crates.io token via
  `rust-lang/crates-io-auth-action@v1` (`id-token: write`).
- **PyPI (moxml-py)** — `.github/workflows/release.yml` publishes with
  `pypa/gh-action-pypi-publish@release/v1` through PyPI Trusted Publishing
  (`id-token: write`; the project binds this repo, workflow and environment).
- **npm (moxml-ts)** — `.github/workflows/publish.yml` publishes with npm
  OIDC provenance (`npm >= 11.5.1`, `id-token: write`; no `_authToken`).

The same workflows build the published artifacts from the tagged commit on
GitHub-hosted runners.

### SBOM

Every moxml repository and the conformance suite carry
`.github/workflows/sbom.yml`: a weekly + `workflow_dispatch` + release + `v*`
tag run that generates a CycloneDX JSON SBOM (`sbom.cdx.json`) of the checkout
with Syft (`anchore/sbom-action@v0`), uploads it as the `sbom-cyclonedx`
workflow artifact, and on `release` events attaches it to the GitHub release
as an asset (`release-asset` job, the only job with `contents: write`; the
generation job runs with `contents: read`). The SBOM inventories the
repository's dependency manifests and lockfiles at scan time; it does not
cover compiled wheel/crate contents or third-party engine binaries beyond
what Syft resolves from the checkout.

### OpenSSF Scorecard

Every moxml repository and the conformance suite carry
`.github/workflows/scorecard.yml`: OpenSSF Scorecard runs weekly, on pushes to
`main`, on `branch_protection_rule` events and on demand
(`ossf/scorecard-action@v2.6.0`, pinned to the default branch). Results
publish to [api.scorecard.dev](https://scorecard.dev/viewer/?uri=github.com/moxml/moxml-ruby)
with an OIDC-signed submission (`id-token: write`) and upload as SARIF to
GitHub code scanning (`github/codeql-action/upload-sarif@v4`,
`security-events: write`); the workflow's top-level permission is
`contents: read`. Scorecard badges for each repository can be added once the
first scheduled run has completed; findings are tracked in the Security tab's
code-scanning alerts.

### Out of scope (follow-ups)

SLSA build provenance attestations for release artifacts, signed release
checksums beyond the registries' own attestations, and SBOMs of built
wheels/containers are not yet produced by these workflows.
