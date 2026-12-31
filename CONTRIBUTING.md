# Contributing to moxml

moxml is the XML/HTML processing model shared by the Ruby, Rust, Python
and TypeScript runtimes, the `moxml-testsuite` conformance datasets, and
the website at https://www.moxml.org.

## Ground rules

- **All changes go through pull requests.** Do not commit directly to
  `main`, do not push tags, and do not merge without maintainer review.
- **The processing model is the contract.** Behaviour changes amend the
  normative processing model (`docs/_references/processing-model.adoc` in
  `moxml-ruby`) and the executable expectations in `spec/consistency/`;
  `moxml-testsuite` carries the language-neutral identity corpus. Keep
  the model, the pins and the published docs in sync.
- **No silent divergence.** The invariant is that the same program
  observes the same model answer on every runtime/adapter; an unsupported
  face fails loudly with a named error and is reported by the runtime's
  capability report. Cross-runtime support is published in
  `tests/capability-matrix.json` in `moxml-testsuite`.
- **Conformance evidence over claims.** Report failures honestly; never
  loosen a baseline, threshold or exclusion without recording the reason
  and the linked issue. Generated data (reports, conformance corpora,
  capability matrix) must come from real measured runs.
- **Commit attribution.** Normal commits use the human author's git
  identity. Do not add AI co-author trailers, bot identities or
  fabricated emails. Stage files explicitly by path (never `git add -A`),
  and keep private notes and local state out of commits.
- **Do not delete source material.** Graphics, fixtures, schemas and
  other source files stay unless the maintainers explicitly retire them.

## Development setup

Each runtime repository has its own test command in its README. For the
shared conformance suite:

```sh
cd moxml-testsuite
bundle install
ruby tools/validate_schema.rb
ruby tools/validate_identity.rb
ruby tools/validate_capability_matrix.rb
bundle exec rspec
```

## Reporting security issues

Do not open public issues for vulnerabilities. Follow
[SECURITY.md](SECURITY.md) (GitHub private vulnerability reporting or the
Ribose Security Feedback form). Reports are handled through the Ribose
CNA.

## Proposing larger changes

Open an issue with the problem, the affected runtimes (Ruby, Rust,
Python, TypeScript, testsuite, website) and the model impact. The SOTA
2027 programme issues (`moxml/moxml-ruby#961`–`#970`, `moxml-rs#87`–`#88`,
`moxml-testsuite#20`, `moxml-c#1`, umbrella `moxml-ruby#968`) show the
current roadmap structure. See [RELEASING.md](RELEASING.md) for release
mechanics.
