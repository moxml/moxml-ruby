# Releasing moxml

This document describes how moxml releases are cut across the runtime
family. It complements [SECURITY.md](SECURITY.md) (vulnerability handling,
SBOM and provenance) and [docs/_pages/release-gate.adoc](docs/_pages/release-gate.adoc)
(the published-artifact verification gate).

## Release family

moxml is one processing model with four runtimes and the C ABI library,
plus the shared conformance suite and website:

| Repository | Artifact | Current line |
|---|---|---|
| `moxml/moxml-ruby` | RubyGems `moxml` | `0.7.x` |
| `moxml/moxml-rs` | crates.io `moxml` | `0.7.x` |
| `moxml/moxml-py` | PyPI `moxml` (abi3 wheels) | `0.7.x` |
| `moxml/moxml-ts` | npm `@moxml/moxml` | `0.7.x` |
| `moxml/moxml-c` | C ABI library (source) | `0.7.x` |
| `moxml/moxml-testsuite` | conformance datasets & reports | moving |
| `moxml/moxml.github.io` | www.moxml.org | moving |

The model is pinned by `moxml-testsuite` (conformance + identity corpora).
A cross-runtime contract change updates the testsuite first and then the
runtimes family.

## Version policy

- Version numbers are maintainer decisions. Never pick a new minor or
  major version as an inference from a change: confirm the intended
  version with the maintainers before dispatching a release.
- **Aligned version scheme (`enginemajor.engineminor.runtimepatch`).**
  All runtimes share the engine's `major.minor` line. A new engine minor
  is cut together with every runtime at `X.Y.0`; the engine major.minor
  is chosen as the next minor above the current Ruby gem line so no
  runtime ever moves to a lower version. Each runtime then increments
  its own `runtimepatch` independently (`X.Y.<n>`), so a fix in one
  runtime does not require the others to release. The 0.7.0 family
  release is the first on this scheme.
- Patch releases ship fixes that keep the existing public contract;
  they are produced through the repository's release workflow (Ruby:
  `.github/workflows/release.yml`, `workflow_dispatch` input
  `next_version=patch`; Rust/Python/TypeScript have their own release /
  publish workflows).
- Security fixes ship in the next patch of the supported line and are
  published with a GitHub Security Advisory through the Ribose CNA (see
  [SECURITY.md](SECURITY.md)). The Ruby floor stays
  `required_ruby_version >= 3.0.0` for security releases unless the
  maintainers explicitly change the requirement.
- Optional/engine dependencies remain optional at runtime unless the
  maintainers explicitly decide otherwise (e.g. `teptris` is an optional
  lazy engine in moxml-ruby, carried by the dev Gemfile only).

## Release checklist

1. All required CI gates are green on `main` (including the consistency
   suite, conformance/report gates and any dependent-repository legs the
   repository treats as blocking).
2. The release gate is verified against the **published** artifact:
   `tools/release-gate/verify_gem.sh VERSION` and
   `tools/release-gate/gate_check.rb VERSION` for Ruby; the equivalent
   install-and-import smoke test in a clean environment for the other
   runtimes. A missing or negative result is a release blocker, not a
   pass.
3. Dispatch the repository's release workflow with the maintainer-chosen
   version (patch for ordinary fixes). Do not hand-edit version files or
   push tags manually.
4. Confirm the registry artifact is live, the SBOM asset is attached, and
   the GitHub release/attestation exists (see [SECURITY.md](SECURITY.md)).
5. Refresh conformance reports for new runtime versions
   (`moxml-testsuite` `reports/harness.rb`) and update the website version
   badges/data where the release convention calls for it.
6. Post-release: run the documented post-release verification and record
   any misses for follow-up.

## Cadence

- **Patch releases**: on demand, when fixes or security updates are ready.
- **Family releases**: when a model or identity-contract change lands,
  coordinate the Ruby, Rust, Python and TypeScript releases so the
  published artifacts answer the same committed rows; publish the
  refreshed conformance reports alongside them.
- **Roadmap reviews**: SOTA 2027 tracks are tracked in
  `moxml/moxml-ruby#968`; the public roadmap lives at
  https://www.moxml.org/roadmap/.

## Provenance and supply chain

All moxml repositories publish through OIDC trusted publishing (no
long-lived registry tokens in repository secrets), carry `sbom.yml`
(CycloneDX SBOM generation and release attachment) and `scorecard.yml`
(OpenSSF Scorecard). See [SECURITY.md](SECURITY.md) for the per-registry
details and the current list of out-of-scope follow-ups.
