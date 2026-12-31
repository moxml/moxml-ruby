# Vertical schema and fixture provenance

All vendored schemas retain their upstream notices and licenses. The
fixtures under `examples/` are original minimal documents authored for
this repository, except where an upstream example is named below.

## EN 16931 / Peppol UBL 2.1 and CII

- **Rules and examples**: `ConnectingEurope/eInvoicing-EN16931`
  (`master` snapshot 2026-12-29, commit
  `b5c0b205b7894d4ee93c9570d0f45910e9620de2`; archive SHA-256
  `97a7cefa6cf4c41c989cf11256bc4958b25b46fdb23d7e00e487d9bceae1f61f`).
  - `schemas/en16931/schematron/EN16931-UBL-validation-preprocessed.sch`
    and `EN16931-CII-validation-preprocessed.sch` are the repository's
    preprocessed Schematron 1.3.17.1 artefacts (last update 2026-12-21).
  - `schemas/en16931/cii/` is the D16B SCRDM subset (`uncoupled clm/CII`).
  - License: European Union Public Licence v1.2 (`schemas/en16931/LICENSE.txt`).
- **UBL 2.1 XSD**: OASIS `UBL-2.1.zip`
  <https://docs.oasis-open.org/ubl/os-UBL-2.1/UBL-2.1.zip>
  (SHA-256 `60b80d76394a8a2add90723ecb8e0e2e9d826775de9749df37a72d60703f86ed`),
  extracted `xsd/common/*` and `xsd/maindoc/UBL-Invoice-2.1.xsd`,
  `UBL-CreditNote-2.1.xsd`. OASIS copyright and terms apply.
- `examples/en16931/ubl-invoice-valid.xml` is `Invoice-Min_content_with_VAT.xml`
  from the EN 16931 example set; `ubl-invoice-invalid-BR-52.xml` is the
  `test/Invoice-unit-UBL/BR-52.xml` negative case; `cii-invoice-valid.xml`
  is `cii/examples/CII_example6.xml` (EUPL v1.2).

## Factur-X 1.10 / ZUGFeRD 2.6 (EN 16931 profile)

- FeRD/FNFE release dated 2026-12-08, effective 2027-01-04, based on
  CII D25A-1. Files are taken from the `factur-x-1.10` EN 16931 profile
  directory of `LandrixSoftware/validator-configuration-zugferd` `main`
  (archive SHA-256
  `844344958d2a3042ef259990792cd70c2aea593ec45523f6e6b9b8cd5a208cf3`;
  mirror of the official FeRD/FNFE package):
  `FACTUR-X_EN16931.sch`, `FACTUR-X_EN16931_codedb.xml`, and
  `Factur-X_1.10.0_EN16931*.xsd`. License: Apache-2.0
  (`schemas/factur-x-1.10/LICENSE`).
- `examples/factur-x-1.10/en16931-valid.xml` is the CII EN 16931 example
  with a delivery event added so it satisfies Factur-X rule
  `PEPPOL-EN16931-R008`.

## XRechnung 3.0.2

- Schematron rules: KoSIT `itplr-kosit/xrechnung-schematron` tag
  `v2.6.0` (2026-08-31; archive SHA-256
  `b840e49de080360a6d7ca1ee9f91b0a823efbdea2c68a68cf6171c0a2b77214b`),
  Apache-2.0 (`schemas/xrechnung/LICENSE`). `common.sch` is included by
  the UBL and CII variants.
- CII XSD: `itplr-kosit/validator-configuration-xrechnung` release
  `v2026-08-31` (`resources/cii/16b/xsd/`); UBL validation reuses the
  OASIS UBL 2.1 XSD above.
- `examples/xrechnung/ubl-invoice-valid.xml` is the EN 16931 minimal
  invoice adapted with the XRechnung 3.0 customization identifier and
  required XRechnung fields; `ubl-invoice-invalid-BR-DE-15.xml` removes
  `cbc:BuyerReference` to trigger rule BR-DE-15.

## XBRL 2.1

- `schemas/xbrl/xbrli-2003-12-31/` contains the XBRL International
  RECOMMENDATION schemas `xbrl-instance-2003-12-31.xsd`,
  `xbrl-linkbase-2003-12-31.xsd`, `xl-2003-12-31.xsd` and
  `xlink-2003-12-31.xsd` from <https://www.xbrl.org/2003/>. See
  <https://www.xbrl.org/legal/> for XBRL International terms.
- `examples/xbrl/` contains an original minimal taxonomy, calculation
  linkbase and instance (XSD/XLink/XPath smoke recipe); it is not a
  semantic XBRL calculation/validation engine.

## Publishing schemas

- **NISO STS 1.2**: existing `spec/fixtures/xsd/niso-sts-1-2/` (see its
  `README.md` and `PATCH-NOTE.md`); `examples/publishing/niso-sts/standard.xml`
  is an original minimal document.
- **JATS 1.4**: NLM Journal Archiving and Interchange Tag Set 1.4 XSD
  (`JATS-archivearticle1-4.xsd` and its modules) from
  <https://jats.nlm.nih.gov/archiving/1.4/xsd/>. Public-domain NLM
  schema artefacts; `examples/publishing/jats/article.xml` is original.
- **TEI P5**: TEI Consortium generated XSD (`tei_all.xsd`,
  `tei_all_xml.xsd`, `tei_all_teix.xsd`) from the TEI P5 development
  build (edition 4.13.0a, 2026-12-27). Dual CC-BY / BSD-2 per the schema
  header. `examples/publishing/tei/document.xml` is original.

## OOXML / ODF / EPUB

- `examples/office/ooxml/`, `ooxml` content-types and WordprocessingML
  part; `examples/office/odf/` (ODF 1.3 content and meta); and
  `examples/office/epub/` (EPUB 3 container and OPF) are original
  minimal XML parts. Full OOXML/ODF/EPUB packages are ZIP containers
  whose proprietary/large schemas are intentionally not vendored; the
  recipes exercise deterministic parsing and C14N/digest. OOXML, ODF and
  EPUB are trademarks of their respective owners.
