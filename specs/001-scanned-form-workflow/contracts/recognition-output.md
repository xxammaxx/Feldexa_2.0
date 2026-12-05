# Contract: Recognition Output

**Feature**: `001-scanned-form-workflow` | **Package**: `packages/feldexa_recognition` | **Persistence**: suggestions are part of the document revision, encrypted at rest

This contract defines what page analysis produces, how uncertainty is represented, how failures are isolated, and how the output maps to evaluation metrics. Detection is deterministic and geometry-first; OCR is an auxiliary signal (constitution Principle IV).

---

## 1. Envelope

One envelope per page per analysis run.

```json
{
  "schemaVersion": 1,
  "analysisRunId": "8f14e45f-ceea-467f-a2a0-1f2c3d4e5f60",
  "pageIndex": 0,
  "pageSizePt": { "width": 595.28, "height": 841.89 },
  "rotation": 0,
  "status": "complete",
  "pageUncertain": false,
  "uncertaintyReason": null,
  "failure": null,
  "suggestions": [],
  "timings": { "rasterMs": 210, "ocrMs": 1180, "detectMs": 430 },
  "evidenceClass": "emulator"
}
```

| Field | Type | Rules |
| --- | --- | --- |
| `schemaVersion` | int | `1` |
| `analysisRunId` | UUID | one per analysis invocation; all page envelopes of that run share it |
| `pageIndex` | int | valid page, 0-based |
| `pageSizePt` | object | must equal the page display size |
| `rotation` | 0/90/180/270 | from page geometry |
| `status` | `"complete" \| "failed"` | `failed` requires `failure` |
| `pageUncertain` | bool | true when orientation/skew/contrast prevent reliable placement; UI marks the page and relies on user correction |
| `uncertaintyReason` | string? | `skew`, `orientation`, `low_contrast`, `structure`; required when `pageUncertain` is true |
| `failure` | object or null | see §4 |
| `suggestions` | array | may be empty on success; sorted deterministically |
| `timings` | object | integers ≥ 0; diagnostics only, not part of the model hash |
| `evidenceClass` | `simulated \| emulator \| device` | propagated to test reports |

`timings` and `evidenceClass` are excluded from canonical revision hashing and from equality comparisons used by goldens.

---

## 2. Suggestion object

```json
{
  "id": "s_p0_0007",
  "pageIndex": 0,
  "rect": { "x": 148.5, "y": 302.0, "width": 210.0, "height": 14.5 },
  "proposedType": "text",
  "confidence": 0.82,
  "uncertainty": 0.18,
  "labelText": "Name",
  "evidence": {
    "cues": ["underline", "ocr_alignment_right", "keyword_name"],
    "cueAgreement": 3,
    "skewDegrees": 0.4,
    "contrast": "normal",
    "ocrUsed": true
  },
  "conflictsWith": [],
  "resolution": "unresolved"
}
```

| Field | Type | Rules |
| --- | --- | --- |
| `id` | string | `s_p<pageIndex>_<zero-padded ordinal>`; ordinal assigned after deterministic sort; stable for a given run |
| `pageIndex` | int | equals envelope page |
| `rect` | Rect | display-space points; inside page bounds; rounded to 1/8 pt for stability |
| `proposedType` | enum | `text \| number \| date \| checkbox \| multiline \| signature` |
| `confidence` | double | `0.0 … 1.0`, two decimals |
| `uncertainty` | double | `1 − confidence`, two decimals |
| `labelText` | string? | nearest label, trimmed, max 200 chars; null when no label is credible; a printed label belongs to exactly one field, so a label on a shared row is assigned only to the nearest same-row candidate and the others stay null; an exact distance tie keeps the pre-existing deterministic tie order instead of duplicating the label; **exception**: checkboxes that share one label because they are the aligned group that label heads (all owners are checkboxes whose rows or columns overlap, e.g. a single „Ja“ heading over a checkbox row) keep it on every member of the group; **exception**: a printed table-column header above at least two x-aligned cells (vertical gap ≤ 300 pt, header width ≤ 2× a member cell width) is shared by those cells when a cell has no nearer credible label, and a cell with its own label keeps it; never logged |
| `evidence.cues` | string[] | closed vocabulary in §3; sorted, unique |
| `evidence.cueAgreement` | int | number of independent cue families supporting the candidate, ≥ 1 |
| `evidence.skewDegrees` | double | estimated page skew, −10…+10 |
| `evidence.contrast` | `"normal" \| "low"` | low contrast caps confidence (see §3.4) |
| `evidence.ocrUsed` | bool | false when OCR failed and geometry-only detection ran |
| `conflictsWith` | string[] | IDs with IoU ≥ 0.5; symmetric; both remain |
| `resolution` | enum | `unresolved \| confirmed \| rejected`; suggestions are persisted with `unresolved`; resolution is stored on the suggestion for audit |

### 2.1 Forbidden outputs

- No suggestion may cover a region whose raster is predominantly printed text (FR-016). A candidate must be predominantly empty background; the detector measures ink density and rejects candidates above 12 % ink coverage unless the cue is a bordered small square (checkbox) or a detected table cell with a printed label outside.
- No suggestion may be generated from OCR text alone. At least one geometric cue (line, box, grid, whitespace, alignment) must be present.
- No suggestion is ever auto-confirmed, auto-exported, or used to overwrite an existing confirmed field.

---

## 3. Cue vocabulary and typing rules

### 3.1 Cues

| Cue | Meaning | Source |
| --- | --- | --- |
| `underline` | horizontal rule directly below a candidate region | raster line detection |
| `box` | closed rectangle enclosing the candidate | raster line detection |
| `grid_cell` | candidate is a cell of a detected table grid | grid detection |
| `whitespace` | bounded empty background region adjacent to printed content | connected components |
| `alignment_left` | candidate left edge aligns with sibling candidates/labels | layout analysis |
| `label_below` | label is directly below the candidate (e.g., signature line) | OCR alignment |
| `ocr_alignment_right` / `ocr_alignment_below` | candidate is to the right of / below an OCR label line | OCR alignment |
| `keyword_<key>` | label lexeme implies a type (closed list below) | OCR label classifier |
| `small_square` | near-square region 4–20 pt with low ink and equal sides | geometry |
| `table_cell` | cell addressable individually within a grid | geometry |
| `signature_area` | large low-ink region labelled as signature | OCR + geometry |
| `numeric_context` | adjacent label/printed pattern implies digits | OCR |
| `date_context` | date mask (`TT.MM.JJJJ`) in the field's own label block | OCR |

Keyword lexicon v1 (case-insensitive, German, umlaut-normalized for matching, original text preserved for display): `name`, `vorname`, `nachname`, `familienname`, `geburtsdatum`, `geburtsort`, `datum`, `straße`, `strasse`, `hausnummer`, `plz`, `postleitzahl`, `ort`, `wohnort`, `telefon`, `telefax`, `e-mail`, `email`, `iban`, `bic`, `bank`, `konto`, `steuernummer`, `steuer-id`, `aktenzeichen`, `geschäftszeichen`, `antrag`, `betrag`, `summe`, `hoehe`, `miete`, `unterschrift`, `datum/unterschrift`, `monat`, `jahr`, `zeitraum`, `von`, `bis`.

### 3.2 Type inference precedence

1. Explicit closed cue: `small_square` → `checkbox`; `signature_area` → `signature`.
2. Label keyword: date keywords → `date`; numeric keywords (`betrag`, `summe`, `hoehe`, `miete`, `iban`, `steuernummer`, `plz`, `telefon`) → `number` except `plz`/`telefon`, which remain `text` (leading zeros, formatting); signature keywords → `signature`.
2a. Measurement value: a non-checkbox field whose selected label names a measurement (`Quadratmeter`/`Quadratmetern`, `qm`, `Fläche` or a compound ending in `Fläche`, or a unit `m²`/`m2`/`m 2`) → `number`, including long instruction sentences. A prose question (question mark or a leading question word such as `Wie`) remains `text`; a candidate that step 3 classifies as `multiline` stays `multiline`; a checkbox option stays `checkbox` through step 1. The unit need not be OCR-observable inside the field: the selected label is the observable evidence. The cue is `numeric_context`; no keyword-lexicon entry is added.
3. Geometry: height ≥ max(2.2 × single-line reference, 24 pt), width ≥ 80 pt and width < 8 × height → `multiline`, where the reference is the larger of the page's single-line median and the owning label's line height; aspect ratio 0.75–1.33 and height ≤ 20 pt → `checkbox`; single-line otherwise.
4. OCR content of a printed sample in the field's own label block (e.g., `TT.MM.JJJJ`) → `date`: only when the sample lies inside the candidate's selected (nearest credible) label, shares the candidate's row band, or shares the selected label's line and covers the candidate's column. A sample on another row types nothing (#335; report T389H §6).
5. Default → `text`.

`date` is never forced on a region labelled `Monat`, `Zeitraum`, `von`, `bis`; those remain `text` so the user is not forced into a fake date (spec assumption).

When same-position labels disagree, the conservative result is `text`. Date ownership is precise: a `date` claim among the same-position labels is not demoted by neutral co-labels (for example a stacked `Geburtsort` naming the sibling field, an item number, page prose), independent of their rank order; a competing `number`, numeric-looking or date-guarded `text`, or `signature` claim still keeps `text`.

### 3.3 Confidence model (normative inputs)

```text
base = 0.35
+ 0.12 per supporting cue family, capped at +0.48
+ 0.10 if a credible keyword matches the inferred type
+ 0.05 if geometry is well inside typical bounds for the type
- 0.25 if skewDegrees.abs() > 2.0
- 0.20 if contrast == low
- 0.15 if ocrUsed == false (geometry-only)
+ 0.10 if two independent OCR lines agree on the label
clamp(0.05 … 0.98), round to 2 decimals
```

`uncertainty = 1 − confidence`. Confidence is a UI/priority signal, not a probability claim; no surface may state a success rate from it.

### 3.4 Uncertainty presentation thresholds

| Confidence | UI treatment |
| --- | --- |
| ≥ 0.75 | solid suggestion outline |
| 0.50–0.74 | dashed suggestion outline |
| < 0.50 | dashed outline + "unsicher" badge + explanatory semantics label |

Confidence is never hidden for low-confidence suggestions (FR-083).

### 3.5 Page-level uncertainty

- `pageUncertain = true` when the deskew estimate is unreliable (`|skew| > 5°`, conflicting projections), orientation cannot be determined, contrast is very low despite a successful threshold, or the structure is partially unsupported.
- The page is **not** rotated or re-rendered to correct skew; its original appearance is preserved. Suggestions are placed on the unmodified page image, and the page is flagged in the page strip with a German explanation („Seite unsicher ausgerichtet – bitte Vorschläge prüfen“).
- Users can still confirm, reject, add, move, resize, and fill on an uncertain page (FR-020/FR-030).
- Page-level uncertainty is independent of per-suggestion confidence and never marks the page as failed.

---

## 4. Failure contract

```json
{
  "status": "failed",
  "failure": {
    "category": "ocr",
    "messageKey": "REC-002",
    "recoverable": true,
    "suggestionCount": 4
  }
}
```

| Category | Cause | Behavior |
| --- | --- | --- |
| `rasterization` | page could not be rendered for analysis | page marked failed; other pages unaffected; manual fields allowed |
| `ocr` | OCR engine unavailable/failed | geometry-only detection still runs; envelope may remain `complete` with `ocrUsed: false` and reduced confidence; `failed` only if geometry detection also fails |
| `unsupported_structure` | page is unreadable/damaged or has no analyzable structure | page marked failed with German explanation; manual fields allowed |
| `internal` | unexpected error | page marked failed; diagnostic code only (no content); retry offered |

Rules:
- A page failure never deletes suggestions from other pages (FR-017).
- Partial results on a failed page, if any, are discarded for that page only and reported as `suggestionCount` in the failure object for honesty.
- Failure messages are German and name the page and category, never a file name or content (FR-019/FR-084).
- Page analysis is cancellable; cancellation leaves the page `pending`, not `failed`.

---

## 5. Determinism

1. No randomness, no wall-clock input, no network, no locale-dependent collation.
2. Sort order: page index → rounded `y` → rounded `x` → type ordinal → ID. Ties after all keys are resolved by stable insertion order from the scan (top-left to bottom-right).
3. OCR blocks are sorted by `(roundedTop, roundedLeft)` before alignment matching.
4. Floating-point comparisons use epsilon `1e-6`; rectangles are rounded to 1/8 pt before IDs/conflicts are computed.
5. Same input bytes + same adapter versions + same parameters must produce byte-identical canonical JSON (`analysisRunId`, `timings`, and `evidenceClass` excluded).
6. Golden files are stored per fixture page; changes require an explicit review and a metric re-run note.

---

## 6. Overlap and conflict handling

- Conflict when `IoU(a, b) ≥ 0.5`, or when one rect contains the other's center and their centers are within 4 pt.
- Conflicts are symmetric and recorded in `conflictsWith`.
- Neither candidate is removed, merged, or auto-ranked out. The UI shows both with a conflict badge and requires per-candidate resolution (FR-025).
- Duplicate boxes are collapsed **inside the one geometry-first detector**, before the frozen inventory and its stable ids exist (IoU ≥ 0.5 or containment ≥ 0.8, with an area-ratio guard that keeps a checkbox inside a framed section distinct). The suggestion layer never merges, replaces or suppresses a suggestion.

### 6.1 One detector, no cross-pass replacement (T402)

The former T389E cross-pass composition (heuristic pass plus colour pass, with colour replacing a covered heuristic suggestion) is removed. Production has exactly one geometry-first path:

- one original render, one adaptive binary field mask (`FormFieldMaskBuilder`), one colour-agnostic detector (`FormFieldDetector`) and one frozen inventory;
- the OCR input is the rendered-page Rec. 601 luminance of that same render; the text mask built from that render and inventory is detection-only and never reaches OCR by default; OCR never creates, moves or renumbers a field id;
- native PDF form field rectangles are reliable **direct structure**. The detector appends a non-overlapping native rectangle to the frozen inventory; a native rectangle never removes a detected field, and no other source suppresses a suggestion;
- there is no cross-pass merge, no union of two suggestion lists, no suitability switch and no fallback list. A page whose mask carries no evidence is `pageUncertain` with `low_contrast`/`structure` and an empty or uncertain suggestion list, never a silent return to an older generator.

A mask/detector/typing fault is an ordinary `internal`/REC-002 page failure (`§4`). The §6 conflict rule and the envelope contract are unchanged.

> **Superseding note — FEX-DE-10H (2026-12-05).** Before product commit `b6bb79a`, this section named the text mask as the OCR input. From `b6bb79a`, the production OCR input is the rendered-page Rec. 601 luminance selected by the default `TextMaskConfig.ocrInputSource = originalPage`; the text mask remains detection-only. `OcrInputSource.textMask` restores the legacy mask hand-off only as an A/B/rollback flag. Field masking, the detector, the frozen inventory and the field ids are unchanged.


---

## 7. History and confirmed fields

- Confirming a suggestion creates a `ConfirmedField` with `provenance = machine`, `sourceSuggestionId`, and `suggestionConfidence`; the suggestion's `resolution` becomes `confirmed`.
- Rejecting sets `resolution = rejected`; undo restores `unresolved`. Rejected suggestions are excluded from review queues and export.
- Reanalysis generates a new `analysisRunId` and new suggestion IDs. Existing confirmed fields are preserved; new suggestions identical to an existing confirmed field (IoU ≥ 0.8 and same type) are marked `duplicate_of_confirmed` and default to hidden in the review stream, but remain auditable. They are never auto-confirmed.
- Suggestions and their resolution states are persisted in revisions so provenance survives reopening and export planning (Principle IV).

---

## 8. Evaluation mapping

| Metric | Rule |
| --- | --- |
| True positive | a GT field matches exactly one suggestion with `IoU ≥ 0.5` and identical type |
| False positive | suggestion matching no GT field, or a second suggestion matching an already-matched GT field |
| False negative | GT field with no matching suggestion |
| Type accuracy | correct type among matched pairs / matched pairs |
| Position accuracy | mean IoU among matched pairs; separately report the share with `IoU ≥ 0.75` |
| Relevant field | any GT input region in the frozen ground truth |
| Exclusion | none after scoring; excluded pages/forms must be declared before the run with a reason and reduce the reported denominator |

Evaluation uses the **production detector on the authoritative Android runtime**; Web results are `SIMULATED` and cannot feed SC-001. The metric definition version, corpus version, detector parameters, build mode, and device profile are recorded in the report.

---

## 9. Privacy

- `labelText` and OCR-derived labels are document content: encrypted at rest, never logged, never included in diagnostics, never sent anywhere (FR-079/FR-081).
- Timings, counts, cue names, and failure categories are non-sensitive and may appear in on-device diagnostics.
- Page images exist only in memory during analysis and are released after the page completes.
- Fixtures used for browser/unit tests are synthetic or rights-cleared; no real personal form data (Principle VI).
