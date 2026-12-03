# Contract: FEX-DE 0.1 Standard and Evidence Model

**Feature**: `001-scanned-form-workflow` | **Slice**: FEX-DE-01 | **Rule set**: `0.1.0` | **Date**: 2026-12-03
**Catalog**: `specs/001-scanned-form-workflow/research/fex-de/sources.json` and `rules.json`
**Validator**: `tools/evaluation/fex_de/validate_fex_de.py`

This contract defines how FEX-DE 0.1 records German form standards, how a
source becomes a rule, and how a rule may be used by the existing recognition
pipeline. It is a docs-and-tooling contract. It adds no product recognition
code, no second pipeline, no cloud OCR, no model and no form-specific
hardcode.

The normative geometry remains
[`coordinates-and-geometry.md`](./coordinates-and-geometry.md). This contract
only adds the source and rule layer on top of it.

---

## 1. Scope

FEX-DE 0.1 covers:

1. a versioned, machine-readable catalog of the standards, official
   guidelines, legal provisions and measurements that can inform German
   authority-form recognition;
2. a rule schema with explicit source location, authority level, unit,
   nominal value, tolerances, evidence weight, validation status and corpus
   relation;
3. an initial set of source-verified rules and a separate set of unvalidated
   engineering hypotheses;
4. a deterministic stdlib validator and tests for both catalogs.

FEX-DE 0.1 does **not** change the detector, thresholds, ground truth,
corpus, export layout or UI. Later slices (FEX-DE-02 to FEX-DE-08) consume
this contract. A rule in this catalog is evidence, not an implemented
behavior.

## 2. Normative references

### 2.1 Repository contracts

| Document | Role |
| --- | --- |
| [`coordinates-and-geometry.md`](./coordinates-and-geometry.md) | Sole source of truth for page display space, CropBox, rotation, mm/pt conversion, 1/8 pt rounding and export mapping. |
| [`recognition-output.md`](./recognition-output.md) | Recognition output model and field types. |
| [`export-plan.md`](./export-plan.md) | Export geometry and verification. |
| `specs/001-scanned-form-workflow/spec.md` | Product requirements, including the 1.00 mm export measurement tolerance and the no-threshold-change rule. |

### 2.2 External sources

External sources are recorded by `sourceId` in
`sources.json`. The catalog distinguishes five authority levels:

| Level | Meaning | Examples in FEX-DE 0.1 |
| --- | --- | --- |
| `LEGALLY_BINDING` | Binding law, ordinance or implementing decision. | AO § 150, BITV 2.0, BGG, Commission Implementing Decision (EU) 2021/1339. |
| `TECHNICAL_STANDARD` | Published technical standard, specification or framework; binding only where a law, rule or contract refers to it. | ISO 216, ISO 32000-1, ISO 14289-1, ISO 19005-2, DIN 5008, DIN 1450, DIN 1451-1, DIN 8581-1, DIN 676 (withdrawn), EN 301 549, WCAG 2.1/2.2, BSI TR-03138, FIM/XDatenfelder/XZuFi/XÖV. |
| `ADMINISTRATIVE_GUIDELINE` | Official administrative guidance without the status of a statute. | BMF letter of 12.8.2022, Bayerische Vordruckbekanntmachung Justiz 2026, Servicestandard, Sachsen Styleguide, Bayerischer Formularleitfaden (access-blocked). |
| `EMPIRICAL_MEASUREMENT` | A measured baseline or corpus result with a named revision and scope. | Feldexa baseline at `02fe555`. |
| `ENGINEERING_HYPOTHESIS` | A project assumption that has not been validated against a corpus or an external authority. | Existing 1.00 mm export tolerance, 0.01 pt conversion bound, 2 pt snap, 4 pt minimum field size, 200 dpi analysis resolution. |

A source's authority level does not by itself make a rule a hard gate. The
rule's `validationStatus` and `hardGate` fields decide that separately.

## 3. Source record requirements

Every source entry in `sources.json` carries:

| Field | Requirement |
| --- | --- |
| `sourceId` | Stable kebab-case identifier; never reused. |
| `title` | Exact official title, including edition markers where the publisher uses them. |
| `shortTitle` | Human-readable short form for reports. |
| `publisher` | Issuing body. |
| `documentType` | Standard, law, ordinance, guideline, specification, framework, measurement or hypothesis. |
| `edition` / `version` | Exact edition and version or date; never a generic “current”. |
| `validity` | Status, validity start/end where known, last confirmation, superseded/superseding documents. |
| `scope` | What the source actually governs. |
| `authorityLevel` | One of the five levels above. |
| `jurisdiction` | International, EU, DE, a Land, or internal. |
| `language` | Language of the inspected text. |
| `location` | URL, concrete section or page, access date and access status. |
| `relevance` | What the source can and cannot contribute, plus affected FEX-DE slices. |
| `access` | How the source was accessed, whether the full text was inspected, and the access limitation. |
| `legalEffect` | Legal effect in plain language, or “None”. |
| `corroboratingSources` | Optional official secondary sources used only where the primary full text is paywalled. |
| `notes` | Honest limitations and warnings. |

### 3.1 Access status

`access.status` is one of:

- `full_text` — the cited text was retrieved and inspected;
- `metadata_only` — official metadata, scope and change notes were inspected, but the full text is paywalled or otherwise unavailable;
- `abstract_only` — only an abstract/catalog description was inspected;
- `blocked` — the resource could not be retrieved, for example an HTTP 403/404 HTML page or an HTML challenge; content is `not_inspected`;
- `internal` — a repository contract, issue or measurement, not an external publication.

`full_text` requires `fullTextInspected: true`. `blocked` requires
`fullTextInspected: false`. `location.accessStatus` and `access.status` must
agree.

## 4. Rule schema

A rule is a claim tied to one exact source version and one concrete location.
The required fields are:

| Field | Type | Meaning |
| --- | --- | --- |
| `ruleId` | string | Stable identifier `fex-de.<domain>.<name>`. Hypotheses use `fex-de.hypothesis.<name>`. |
| `sourceId` | string | Must exist in `sources.json`. |
| `sourceVersion` | string | Must equal the source's `version`. |
| `sourceLocation` | string | Concrete section, table, page or derived formula. Never `not_inspected` for a rule. |
| `authorityLevel` | enum | Must equal the source's authority level. |
| `applicability` | object | `scope` plus optional `pageFormats`, `orientation`, `jurisdiction`, `conditions`. |
| `unit` | string | Millimetres, points, degrees, contrast ratio, page-format marker, process requirement, etc. |
| `nominalValue` | number or string | The value the source states or a non-numeric marker such as `A4_portrait`. Never null in this rule set. |
| `lowerTolerance` / `upperTolerance` | number or null | Allowed deviation below/above the nominal value. `null` means **unknown**, not zero and not “unlimited”. Numeric tolerances must be ordered (`lower <= upper`) and, for a two-sided deviation, `lower <= 0 <= upper`. |
| `evidenceWeight` | number 0…1 | Strength of the evidence for recognition ranking. It is not a probability and not a threshold. |
| `validationStatus` | enum | See §4.1. |
| `corpusVersion` | string or null | Required for `corpus_validated`; `null` for standards and hypotheses. |
| `hardGate` | boolean | Whether the rule may reject a candidate outright. See §6. |
| `hardGateKind` | enum | Required when `hardGate` is true: `structural_invariant` or `numeric_threshold`. See §6. |
| `derivedFrom` | string[] | Optional, required for `derived_verified`; names the input sources. |
| `corroboratingSources` | string[] | Optional, required for `verified_secondary`; names official corroborating pages. |
| `rationale` | string | Why the rule exists and how it may be used. |

### 4.1 Validation status

| Status | Allowed in | Meaning |
| --- | --- | --- |
| `verified_source` | `rules` | The cited text was inspected and states the rule directly. |
| `verified_secondary` | `rules` | The primary full text was not inspected (paywall), but the nominal value is corroborated by at least one official secondary source. Tolerances stay `null` unless separately verified. |
| `derived_verified` | `rules` | Arithmetic derivation from verified inputs, for example mm to pt. |
| `corpus_validated` | `rules` | Validated on a named corpus split and `corpusVersion`. |
| `hypothesis` | `hypotheses` only | An engineering assumption. Never a hard gate and never above `evidenceWeight` 0.35. |
| `rejected` | reserved | A rule contradicted by evidence. Not present in the 0.1 production catalogs. |

`rules` accepts only the first four statuses. `hypotheses` accepts only
`hypothesis`, requires `authorityLevel: ENGINEERING_HYPOTHESIS`,
`hardGate: false`, a `fex-de.hypothesis.*` id and `corpusVersion: null`.

## 5. Geometry and units

### 5.1 Truth and conversion

The sole geometric truth is **PDF points in page display space**: origin at
the top-left of the visible page box, x to the right, y down, after
`/Rotate`. Device pixels, CSS pixels, raster pixels, millimetres and
normalized fractions are derived views and are never stored as model
geometry.

The PDF default user space unit is `1/72 inch`
(`fex-de.unit.pdf-point-mm`, ISO 32000-1 § 8.3.2.3). Therefore:

```text
pt = mm × 72 / 25.4
mm = pt × 25.4 / 72
1 pt = 0.35277777777777775 mm
```

The existing geometry layer uses the same constant
(`MILLIMETER_PT = 72.0 / 25.4` in `tools/pdf_verify/placement.py`), and
`PageGeometry` owns the display/PDF mapping. No new conversion constant may
be introduced. A rule's `unit` records the unit of its value; conversion
happens only through the existing geometry layer.

A4 is 210 mm × 297 mm
(`fex-de.page.a4-width`, `fex-de.page.a4-height`), which corresponds to
595.2755905511812 pt × 841.8897637795276 pt
(`fex-de.page.a4-width-pt`, `fex-de.page.a4-height-pt`). These derived values
are for rule consumers; the page display box is always read from the PDF, not
assumed.

### 5.2 Page boxes and rotation

- If a page has no CropBox, the effective CropBox is the MediaBox
  (`fex-de.page.cropbox-default`, ISO 32000-1 § 14.11.2.1).
- A CropBox that extends beyond the MediaBox is reduced to its intersection
  with the MediaBox (`fex-de.page.cropbox-intersection`).
- `/Rotate` is a multiple of 90 degrees clockwise and defaults to 0
  (`fex-de.page.rotate-multiple-of-90`, ISO 32000-1 Table 30). Preflight
  normalizes it to 0, 90, 180 or 270.
- `displaySize` is `(cropWidth, cropHeight)` for 0°/180° and
  `(cropHeight, cropWidth)` for 90°/270°.
- CropBox offsets are never assumed to be zero. CropBox and rotation are
  preserved through import and export.

### 5.3 Rounding

- **Machine suggestion rectangles only** are rounded once to the canonical
  1/8 pt grid, with ties away from zero, before suggestion ids and conflicts
  are computed (`packages/feldexa_core/lib/src/model/field.dart:792-794`,
  `field.dart:996-1006`; `contracts/recognition-output.md:76`).
- **Confirmed-field geometry is never quantized to the 1/8 pt grid.** A
  confirmed or corrected rectangle is preserved exactly in model space
  (FR-024; `field.dart:792-794` and `field.dart:996-1006`).
- The serializer's 3-decimal representation is a persistence-boundary
  formatting rule, not a geometry quantization
  (`specs/001-scanned-form-workflow/data-model.md:59`).
- Page display size and intermediate geometry are not rounded to the 1/8 pt
  grid.
- Raster-to-display suggestion conversion must not introduce more than
  0.01 pt of rounding (`fex-de.hypothesis.ocr-conversion-tolerance`). This is
  a numerical bound, not a layout tolerance.
- The export plan conversion tolerance is 0.01 pt; the final artifact
  position tolerance is 1 mm at A4 scale (2.835 pt), per
  `coordinates-and-geometry.md` § 5 and SC-017.

### 5.4 No forced page format

A4 is an applicability and profile expectation, never a hard rejection of
another page format. A3, A5, landscape pages, rotated pages and non-A4
authority forms remain first-class. The geometry layer reads each page's own
boxes and rotation.

## 6. Soft evidence and hard gates

1. **Unknown numeric tolerance is soft for numeric thresholding.** A rule
   with `null` `lowerTolerance`/`upperTolerance`, `verified_secondary`,
   `hypothesis` or no rule at all must not be used as a numeric threshold
   gate and must never reject a candidate or change a stored rectangle. It
   may only order, rank or explain candidates.
2. **Structural invariants and numeric thresholds are different.** Every
   `hardGate: true` rule declares `hardGateKind`:
   - `structural_invariant` states an exact structural requirement. The
     CropBox default, the CropBox/MediaBox intersection and the
     multiple-of-90 rotation rule are structural invariants; their `null`
     numeric tolerances are not numeric thresholds and do not weaken the
     invariant. They are explicitly authorized by inspected ISO 32000-1, not
     by an unvalidated source.
   - `numeric_threshold` states a numeric gate. It must have a numeric
     `nominalValue`, a numeric `lowerTolerance` and a numeric
     `upperTolerance`. A rule with an unknown numeric tolerance may never be
     this kind.
3. **Hypotheses are never gates.** Every `hypothesis` has
   `hardGate: false` and `evidenceWeight <= 0.35`. It may inform ranking and
   diagnostics, never geometric rejection.
4. **Hard gates are exceptional.** `hardGate: true` is allowed only for
   `verified_source` or `corpus_validated` rules backed by inspected full
   text. In FEX-DE 0.1 the hard gates are the PDF point unit
   (`numeric_threshold`, zero tolerance) and the three PDF structural
   invariants (CropBox default, CropBox intersection, rotation multiple of
   90). No layout preference, label distance, checkbox size, font size or
   contrast value is a hard gate.
5. **No threshold or ground-truth changes.** This contract does not change
   any recognition threshold, corpus label, page geometry or export
   tolerance. A rule that conflicts with a measured result is reported, not
   silently forced.
6. **No form-specific hardcodes.** General detector code must not contain a
   form name, a field id or a per-document exception. Later slices may use
   the catalog as evidence, but must implement general logic.
7. **No second pipeline.** Rules feed the existing recognition pipeline and
   its evidence model. They do not create a parallel detector, a second OCR
   path or a cloud fallback.

## 7. Corpus relation

- A rule that claims empirical validation must set `corpusVersion` to the
  corpus manifest or split identifier used for validation.
- Development, validation and holdout data are separated by form family and
  template ancestry. Related pages and scans of the same template stay in
  the same split.
- A rule validated on one form is not a nationwide rule. Family-specific
  behavior must be expressed as applicability conditions, not as a global
  default.
- Ground-truth coordinates never flow into the raster path. A
  corpus-validated rule records its evidence; it does not copy reference
  coordinates into the detector.
- The baseline `02fe555` (Wohngeld: checkbox 202/0/0, label 57.1 %, coverage
  90.5 %, CER 1.4 %, type 3.08 %, export verified, FAIL only on the label
  gate) is recorded as `EMPIRICAL_MEASUREMENT`. It is a comparison point,
  not a rule and not a threshold change.

## 8. Versioning

- `sources.json` has `schemaVersion` (catalog structure), `catalogId`,
  `generatedAt` and `accessDate`.
- `rules.json` has `schemaVersion`, `ruleSetVersion` and `generatedAt`.
- A source change is a new `version` or a new entry; edition, validity and
  access date are never silently rewritten.
- A rule change is a new `ruleId` or a documented revision with a new
  `sourceVersion`/`corpusVersion`. Rule ids are stable and unique.
- Withdrawn sources remain in the catalog with `validity.status:
  withdrawn` and `supersededBy`, so a historical rule can still be traced.
  DIN 676 is recorded this way.
- The catalogs are reviewed together with the corpus and the rule validator.
  A rule with a stale `sourceVersion` fails validation.

## 9. Source access, copyright and no invention

- Paywalled standards are recorded with `metadata_only` or `abstract_only`.
  No clause text, table or measurement is invented. No DIN section number is
  cited unless it was actually inspected.
- Protected full texts are not copied into the repository. The catalog stores
  titles, URLs, access dates, scope summaries and short factual citations
  only.
- A blocked source is recorded as `blocked` with `not_inspected` and is never
  used to back a rule.
- Every rule has a concrete `sourceLocation`. “According to DIN” without a
  location is not a rule.
- Access dates are part of the evidence. A later slice must re-check a
  volatile source before relying on it, without rewriting the historical
  access record.

## 10. Non-goals

- No change to the recognition pipeline, detector parameters, thresholds,
  ground truth, corpus labels or export behavior.
- No second pipeline, cloud OCR, extra AI model or productive web service.
- No form-specific hardcodes in the general detector.
- No claim that a paywalled standard was fully inspected.
- No legal advice and no claim that a technical standard is legally binding
  without a legal reference.
- No general “German form is always A4” rule; A4 is a profile expectation.

## 11. Validator and acceptance

Run:

```sh
python3 tools/evaluation/fex_de/validate_fex_de.py
python3 tools/evaluation/fex_de/test_validate_fex_de.py
```

Exit codes for the validator: `0` valid, `1` validation errors, `2` usage or
unreadable/invalid JSON.

The validator checks, among other things:

- required fields, types, enums, patterns and dates;
- unique source and rule ids;
- every rule's source exists and `sourceVersion` equals the source version;
- the rule authority equals the source authority;
- `verified_source` requires inspected full text;
- `verified_secondary` requires corroborating sources and a readable
  primary source;
- `derived_verified` names its inputs and every input source resolves;
- `corpus_validated` names a corpus version, and every other rule keeps
  `corpusVersion: null`;
- `hardGate` is limited to verified full-text or corpus-validated rules;
- every hard gate declares `hardGateKind`; a `numeric_threshold` gate must
  have numeric nominal and tolerance values, while a
  `structural_invariant` gate may use non-numeric semantics and null
  numeric tolerances;
- hypotheses are `ENGINEERING_HYPOTHESIS`, never hard gates, at most 0.35
  evidence weight, and never claim a corpus version;
- blocked sources never back a rule;
- numeric tolerances are ordered and string-valued rules have null
  tolerances;
- malformed rules (missing fields, wrong types, non-object entries) produce
  a clean error list and exit 1 instead of a traceback; exit 2 is reserved
  for usage and unreadable/invalid JSON.

The JSON Schema files under `tools/evaluation/fex_de/schema/` document the
structure. The Python validator is authoritative for the cross-field policy.

## Appendix A — Initial catalog size

| Item | Count |
| --- | --- |
| Sources | 29 |
| Verified / derived rules in `rules` | 14 |
| Engineering hypotheses in `hypotheses` | 5 |
| Total rule records | 19 |

The counts are checked by reading the catalogs; they are not thresholds.

## Appendix B — Source category coverage

| Category | Source ids |
| --- | --- |
| Paper formats and typography | `iso-216-2007`, `din-5008-2020`, `din-1450-2024`, `din-1451-1-2018`, `din-8581-1-2024`, `din-676-1995` |
| PDF and accessibility formats | `iso-32000-1-2008`, `iso-14289-1-2014`, `iso-19005-2-2011` |
| Accessibility law and standards | `en-301-549-3-2-1`, `en-301-549-4-1-1`, `wcag-2-1`, `wcag-2-2`, `bitv-2-0`, `bgg`, `eu-2021-1339` |
| Tax and form law / administrative rules | `ao-150`, `bmf-vordrucke-2022`, `bayern-vordruckbekanntmachung-justiz-2026` |
| Scanning | `bsi-tr-03138-1-5` |
| FIM / XÖV semantic standards | `fim-docs`, `xdatenfelder-3-0-0`, `xzufi-2-3-1`, `xoev-handbuch-4-1-0` |
| Official form-design guidance | `servicestandard-bund`, `sachsen-styleguide-formulare`, `bayern-formularleitfaden-2020` |
| Internal evidence | `feldexa-engineering-hypotheses`, `feldexa-baseline-02fe555` |

## Appendix C — Access limitations

| Source | Status | Consequence |
| --- | --- | --- |
| `iso-216-2007` | `abstract_only` | A4 nominal dimensions are `verified_secondary`; ISO tolerances are `null`. |
| `din-5008-2020`, `din-1450-2024`, `din-1451-1-2018`, `din-8581-1-2024`, `din-676-1995` | `metadata_only` | Scope and status are recorded; no clause-level measurement or layout value is asserted. |
| `iso-14289-1-2014`, `iso-19005-2-2011`, `wcag-2-2` | `abstract_only` | No rule is derived from their full text. |
| `bayern-formularleitfaden-2020` | `blocked` | Content is `not_inspected`; no rule is derived. |
| `xdatenfelder-3-0-0` | `metadata_only` | Metadata and examples are recorded; the full specification PDF was not inspected. |

No rule in `rules.json` cites a blocked source. `verified_secondary` rules
name their corroborating official source and keep unverified tolerances
`null`.

## Appendix D — Rule inventory

| Rule id | Source | Status | Use |
| --- | --- | --- | --- |
| `fex-de.unit.pdf-point-mm` | ISO 32000-1 | `verified_source` | Exact PDF point conversion. |
| `fex-de.page.cropbox-default` | ISO 32000-1 | `verified_source` | Absent CropBox means MediaBox. |
| `fex-de.page.cropbox-intersection` | ISO 32000-1 | `verified_source` | Clip CropBox to MediaBox. |
| `fex-de.page.rotate-multiple-of-90` | ISO 32000-1 | `verified_source` | Normalize page rotation. |
| `fex-de.page.a4-width` | ISO 216 | `verified_secondary` | A4 nominal width; tolerance unknown. |
| `fex-de.page.a4-height` | ISO 216 | `verified_secondary` | A4 nominal height; tolerance unknown. |
| `fex-de.page.a4-width-pt` | ISO 216 + ISO 32000-1 | `derived_verified` | A4 width in points. |
| `fex-de.page.a4-height-pt` | ISO 216 + ISO 32000-1 | `derived_verified` | A4 height in points. |
| `fex-de.accessibility.text-contrast-normal` | WCAG 2.1 | `verified_source` | 4.5:1 normal text. |
| `fex-de.accessibility.text-contrast-large` | WCAG 2.1 | `verified_source` | 3:1 large text. |
| `fex-de.accessibility.nontext-contrast` | WCAG 2.1 | `verified_source` | 3:1 non-text contrast. |
| `fex-de.accessibility.wcag-level-web` | EN 301 549 V3.2.1 | `verified_source` | WCAG 2.1 AA mapping. |
| `fex-de.form.tax-paper-format` | BMF 2022 | `verified_source` | A4 portrait for paper tax forms. |
| `fex-de.scan.quality-control` | BSI TR-03138 | `verified_source` | Scan quality control required. |
| `fex-de.hypothesis.export-position-tolerance` | Internal | `hypothesis` | 1.00 mm export measurement. |
| `fex-de.hypothesis.ocr-conversion-tolerance` | Internal | `hypothesis` | 0.01 pt conversion bound. |
| `fex-de.hypothesis.snap-tolerance` | Internal | `hypothesis` | 2 pt editor snap. |
| `fex-de.hypothesis.min-field-size` | Internal | `hypothesis` | 4 pt model minimum. |
| `fex-de.hypothesis.analysis-dpi` | Internal | `hypothesis` | 200 dpi analysis resolution. |

Of the four hard gates, `fex-de.unit.pdf-point-mm` is the only
`numeric_threshold` (zero tolerance); the three CropBox/rotation rules are
`structural_invariant` gates. See §6.

## Appendix E — Change control

Any change to this contract requires:

1. a new or updated source entry with an access date and concrete location;
2. a rule entry whose `sourceVersion` matches the source;
3. validator and test success;
4. a report that states the access limitations and does not claim
   unverified content;
5. no change to product thresholds or ground truth in this slice.

A later slice that promotes a hypothesis to a validated rule must add a new
rule or change its `validationStatus` with a `corpusVersion`, a report and
the measurement evidence. It may not simply flip `hardGate`.
