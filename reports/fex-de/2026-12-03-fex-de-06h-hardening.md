# FEX-DE-06H: Korpus-Verifier/Sicherheits-Härtung

- Task: FEX-DE-06H (issue #452), umbrella #440, follow-up to FEX-DE-06 (#446)
- Date: 2026-12-03
- Worktree: `fex-de-06h-hardening`, branch `fex-de-06h-hardening`
- Base commit: `992efbbe0661c03ade3d66d89016076d2364248a`
- Provider disclosure: `SAME_PROVIDER` — deepseek/deepseek-flash
- Report location: `reports/fex-de/2026-12-03-fex-de-06h-hardening.md`
  (`reports/fex-de/` is the repository convention for FEX-DE reports)
- Amendment: FEX-DE-06H-P3 (#456) corrected the wording and test evidence
  noted in reviews A/B; the follow-up evidence is
  `reports/fex-de/2026-12-04-fex-de-06h-p3.md`.

## Result

**PASS — the FEX-DE-06H hardening items are implemented and bounded; this
report was later corrected for the wording/test-evidence nits in reviews A/B.**
Review A's date-default heuristic (a date equal to its own default is accepted
without a `/DV` provenance check) remains an accepted, documented heuristic,
not a completed fix. No corpus PDF, document content, ground-truth geometry or
product code was changed. The frozen manifest was re-frozen as schema 1.1.0 only because a new
`blankEvidence.textLayerScan` field and a schema bump were required; the
rebuild is byte-identical.

| Check | Result |
|---|---|
| Verifier on host corpus | `PASS`, 57/57 forms, 327 pages |
| SHA-256 / size / pages / AcroForm | 57/57 |
| Page size / rotation / PDF version re-derived | 57/57, 0 mismatches |
| Provenance re-validated | 57/57 (offline structural checks) |
| Text-layer / AcroForm-value scan | 57/57, 0 personal-data matches |
| Calculated zeros with verified `AFSimple_Calculate` | 7/7 (2 + 5) |
| Corpus tests | 45/45 at 06H; 52/52 after the P3 follow-up |
| Repository guards | 19/19 pass |
| Deterministic manifest rebuild | byte-identical |
| Manifest SHA-256 (schema 1.1.0) | `b088f9db02af50280ad3869fbdff995cadd14e1568a6b7be6ebb14692b6a89f5` |

## P3 disposition

### 1. `textLayerPersonalData` is now measured, not hardcoded

`fex_de_common.py` adds a documented heuristic scanner (`pdftotext-utf8-regex-v1`):

- patterns: e-mail, IBAN, phone, German street address with house number,
  `Herr/Frau <name>`, `Name:/Vorname:/... <name>`, and `Muster*` markers;
- context classification in a ±2-line window: matches inside an authority
  letterhead block (`Landeshauptstadt`, `Amt für`, `Behörde`, `Gericht`, …) or
  generic role mailboxes are `official-contact`; matches near `Musterstadt`,
  `Mustermann`, … are `fictional-example`; everything else, including every
  detected person name, is `personal-data`;
- `build_manifest.py` scans the `pdftotext` output **and** the AcroForm
  `value`/`defaultvalue` strings, writes per-entry evidence
  (`method`, `personalDataMatches`, `personalDataCategories`,
  `contextualMatches`) and refuses to freeze a form with a personal-data hit;
- `verify_manifest.py` re-runs the scan independently, requires the stored
  counts/categories to match, and fails on any `personal-data` match.

Current 57 forms: 0 personal-data matches. The BAföG MUSTER page yields 7
`fictional-example` context markers; the München SGB XII form yields 5
`official-contact` matches (two authority e-mail addresses and official
addresses). Those entries remain `textLayerPersonalData: false` with machine
readable evidence, not a bare assertion.

### 2. Numeric zero is accepted only with a verified calculation action

`classify_field_value(field, calculated_zero_verified=False)` now returns
`unconfirmed-zero` for a numeric zero unless the caller verified the action.
`field_calculation_action()` resolves the field's `/AA /C` entry with `qpdf
--show-object`, walks `/Parent` up to five levels, supports direct and indirect
`/AA` dictionaries plus inline and indirect actions, and requires
`/S /JavaScript` with `AFSimple_Calculate`. Both builder and verifier refuse an
unconfirmed zero. The corpus's seven zero values all resolve to
`AFSimple_Calculate("SUM", …)`. The FEX-DE-06H-P3 follow-up replaced the
wrong-reason negative leg with a genuine `/V (0)` field fixture: with the
action it passes, without `/AA /C` it fails on `unconfirmed-zero`.

### 3. Verifier re-derives geometry and provenance

- `_pdfinfo()` re-derives page count, first-page width/height, rotation and PDF
  version; width/height are compared to the two-decimal manifest values,
  rotation and version exactly.
- `_verify_provenance()` re-validates HTTPS source/download URLs with a host, a
  non-blank publisher, the schema-pinned HTTP 200 status, the `localPath`
  family directory, and uniqueness of download URLs.
- **Explicit boundary:** live HTTP re-fetching is deliberately not part of the
  default verifier. It would make verification network-dependent and
  non-deterministic; the recorded status/URLs remain bound by the manifest and
  the PDF bytes by SHA-256. Review B's six live HTTP 200 spot checks remain the
  external evidence for remote availability.

### 4. Committed report sanitized

- Replaced the absolute host path with `FEX_DE_CORPUS_DIR="<host-corpus-root>/corpus/fex-de"`.
- Replaced the ambiguous "eleven publisher hosts" with the exact split:
  eleven download-URL hosts, ten source-page hosts, twelve in the union.
- Documented the report location under `reports/fex-de/` and added a note that
  the manifest was later re-frozen as schema 1.1.0.
- `grep` for the host username in `reports/` and `tools/corpus/fex-de/` returns
  no source matches.

### 5. Negative tests

Added genuine negative/positive tests:

- scanner: personal e-mail/IBAN/phone/address/person-name hits; official
  contact context and fictional `Muster` context stay non-personal;
- calculated zero: unconfirmed zero is not an allowed kind, a synthetic PDF
  without `/AA /C` fails verification, the same PDF with
  `AFSimple_Calculate` passes;
- verifier: wrong page width, wrong rotation, wrong PDF version, blank
  publisher, duplicate download URL, text-scan count drift, and a personal
  text-layer fixture all fail.

## Commands and exit codes

Run from the worktree root; `<host-corpus-root>` is the host-local run prefix.

| Command | Exit | Evidence |
|---|---:|---|
| `FEX_DE_CORPUS_DIR=<host-corpus-root>/corpus/fex-de python3 tools/corpus/fex-de/verify_manifest.py` | 0 | `PASS`, 57/57/57, geometry/provenance/text-layer 57/57/57, personal-data 0 |
| `python3 -m unittest tools/corpus/fex-de/test_verify_manifest.py tools/corpus/fex-de/test_extract_reference.py` | 0 | 45 tests OK |
| `python3 -m unittest discover -s tools/repo -p 'test_*.py'` | 0 | 19 guards OK |
| `python3 tools/corpus/fex-de/build_manifest.py --candidates <scout-json> --corpus-dir <host-corpus>/corpus/fex-de --output /tmp/manifest-final.json --base-commit 992efbbe0661c03ade3d66d89016076d2364248a` | 0 | identical to committed manifest (cmp exit 0) |
| `python3 -m py_compile tools/corpus/fex-de/{fex_de_common,build_manifest,verify_manifest,extract_reference,test_verify_manifest,test_extract_reference}.py` | 0 | compile OK |

Verifier output:

```
PASS: FEX-DE corpus manifest fex-de-0.1-pilot-2026-12-03 (schema 1.1.0)
  forms=57 families=11 pages=327 filled-values=9
  splits=development:26 validation:14 holdout:17
  sha256/page/acroform verified=57/57/57
  geometry/provenance/text-layer verified=57/57/57 text-personal-data=0
  freeze=frozen-pending-rights-clearance
```

## Manifest re-freeze

The manifest changed in these ways:

- `schemaVersion` 1.0.0 → 1.1.0 and schema `$id`/title updated;
- `freeze.baseCommit` → `992efbbe0661c03ade3d66d89016076d2364248a`;
- `freeze.verification` names geometry and text-layer checks;
- every entry gains `blankEvidence.textLayerScan`;
- all four entries with non-empty values have the note text clarified to
  "calculated zeros with verified calculation actions";
- one limitation entry is rewritten to name the verified
  `AFSimple_Calculate` actions, and one limitation entry is added for the
  heuristic text-layer scan caveat.

All 57 PDF hashes, sizes, page counts, page geometry, AcroForm summaries, split
membership and terms are unchanged. The rebuild from the host corpus is
byte-identical (`b088f9db…`).

## Residual limitations

- The text-layer scanner is heuristic. It detects structured identifiers and
  label-adjacent names, not free-form applicant names in arbitrary prose; it is
  not a semantic NER model. A filled text field is still rejected independently
  by the AcroForm value classifier.
- Official-contact classification can hide a personal contact printed inside
  an authority letterhead block; any `Muster*` token in the ±2-line window also
  makes every hit non-fatal. The label list omits labels such as
  `Antragsteller`, `Versicherte/r` and `Steuerpflichtige/r`. The evidence
  records context counts so a reviewer can inspect them; this is not a semantic
  guarantee.
- Review A's date-default heuristic remains: a date equal to its own default is
  accepted as `date-default` without a `/DV` provenance check. It is documented
  and unchanged by this hardening.
- The phone pattern intentionally excludes slash-separated numbers to avoid
  matching date periods (`08/2025`); phone numbers written only with `/` may be
  missed.
- Address detection targets German street suffixes plus house number; foreign
  or unusual address formats are not detected.
- Page size/rotation/version checks use `pdfinfo`'s first-page values, matching
  the manifest's declared model; mixed page sizes inside one PDF are not
  modelled beyond the verified page count.
- Live HTTP provenance is not re-fetched by default (see P3 item 3); the
  verifier is offline and deterministic.
- No page-by-page visual review of all 327 pages was performed; this limitation
  carried over from FEX-DE-06.
- Kindergeld KG14 still makes qpdf exit 3 with a warning; the verifier accepts
  that warning mode only when a page count is printed, cross-checked with
  `pdfinfo`. The `/AA /C` object probe accepts qpdf exit 3 only with non-empty
  output; the builder now requires `pdftotext` exit 0.
- The text-scan evidence is replayable only with a compatible poppler
  `pdftotext` extraction; a version difference is caught as a count/category
  mismatch, not silently normalized.

## Changed files

- `tools/corpus/fex-de/fex_de_common.py` — scanner, contexts, verified-zero classification, `/AA /C` probe.
- `tools/corpus/fex-de/build_manifest.py` — scan integration, refusal on hits, schema 1.1.0.
- `tools/corpus/fex-de/verify_manifest.py` — geometry/provenance/text-layer re-derivation, verified zeros.
- `tools/corpus/fex-de/manifest.schema.json` — schema 1.1.0 + `textLayerScan`.
- `tools/corpus/fex-de/manifest.json` — re-frozen manifest.
- `tools/corpus/fex-de/test_verify_manifest.py` — 13 new verifier/scanner/calc tests at 06H; 7 more added by the P3 follow-up (52 total).
- `tools/corpus/fex-de/test_extract_reference.py` — unconfirmed-zero expectation; P3 follow-up verifies the extractor reports `calculated-zero` for a real action.
- `reports/fex-de/2026-12-03-fex-de-06-corpus.md` — sanitized path/wording and report location.
- No PDF, no document content, no ground-truth geometry, no product recognition
  code, no threshold change.
