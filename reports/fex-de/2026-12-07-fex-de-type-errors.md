# FEX-DE field-type error analysis (task `type-errors`, 2026-12-07)

Evidence-only. Baseline `main` `3a8b4a0` (PR #501 merge). No product code,
scorer, ground truth or threshold is changed. The reclassification scenarios
below are lab measurements over the product run, not an activation.

## 1. Inputs

| Artefact | Value |
|---|---|
| Run | `reports/t403/run-20261206-main-e2e-501/wohngeld-run.json` |
| Run SHA-256 | `7ec73324…c8377` |
| Reference | `reports/t403/lab-fex-de-textmissing/field-gt-v3.json` |
| Reference SHA-256 | `2411a3b7…f0994` |
| Suite / engine / class | `wohngeld-mz-2023` / `mlkit-latin-bundled-v1` / `EMULATOR` |
| Production baseline for additions | `run-20261206-main-e2e-498/wohngeld-run.json` (323 suggestions) |
| Repro script | `reports/fex-de/2026-12-07-fex-de-type-errors.py` |
| Machine-readable data | `reports/fex-de/2026-12-07-fex-de-type-errors.json` |

The official one-to-one IoU ≥ 0.5 matching was recomputed from scratch:
same-page candidate pairs, sort by IoU descending then GT order then run
order, greedy one-to-one. It reproduces the committed parity scorer:
365 matched pairs, 23 unmatched GT fields, 6 unmatched predictions,
type-agnostic precision 0.98383, recall 0.94072, F1 0.96179.

## 2. Rebuilt numbers (do not trust the prior estimate)

| Metric | Recomputed | Note |
|---|---:|---|
| Suggestions / GT fields | 371 / 388 | |
| Matched pairs | 365 | IoU ≥ 0.5 |
| Type accuracy | **285 / 365 = 78.08 %** | 80 wrong-type pairs |
| Matched GT with a label claim | 353 | |
| Normalized label accuracy | **272 / 365 = 74.52 %** | official v3 comparator |
| Normalized label match | 272 / 353 = 77.05 % | claims only |
| Exact label match | 270 / 353 = 76.49 % | claims only |
| Fully correct fields | 225 / 388 = 57.99 % | type + label |
| Strong-type gate (T403 scorer) | **7 / 156 = 4.487 %** | gate 5 % |

The prompt's `278 / 359` does **not** reproduce as an official metric. It is
exactly `(285 - 7) / (365 - 6)`: same-type pairs minus the strong-type
mismatches over matched pairs minus the unmatched predictions. That hybrid
mixes the v3 matching with the strong-type list and is not the official
same-type / matched-pairs definition. `359` is also the T403 qualification
scorer's labeled denominator, and `316 / 359 = 88.02 %` is its own legacy
nearest-line label association (not the v3 one-to-one comparison). The run's
actual v3 type matching is `285 / 365 = 78.08 %`. The earlier `285 / 365` in
the cross-form report is confirmed, not estimated.

The strong-type mismatch is `7 / 156 = 0.0448718`. Only one more mismatch
would fail: `8 / 156 = 0.05128`. The gate has 0.513 pp headroom.

## 3. All 80 wrong types

Confusion matrix (GT type → predicted type, matched pairs):

| GT \ predicted | text | number | date | multiline | checkbox | signature |
|---|---:|---:|---:|---:|---:|---:|
| text | 49 | 0 | 6 | 46 | 0 | 0 |
| number | 9 | 9 | 0 | 9 | 0 | 0 |
| date | 3 | 0 | 11 | 0 | 0 | 0 |
| multiline | 5 | 0 | 2 | 11 | 0 | 0 |
| checkbox | 0 | 0 | 0 | 0 | 202 | 0 |
| signature | 0 | 0 | 0 | 0 | 0 | 3 |

Primary cause split (one cause per pair):

| Cause | Count | Sub-cause |
|---|---:|---|
| Label ownership | **36** | page-4 table fragment 21, sibling/foreign caption 7, stacked header anchor 5, missing caption 3 |
| Geometric classification | **33** | 30 tall single-line cells typed multiline, 3 wide/short multiline cells typed text |
| Insufficient date rule | **5** | 1 missing `ab wann` question cue, 4 multi-role date enumerations |
| Insufficient number rule | **4** | quantity nouns `Grad` / `Pflegegrad` |
| Missing semantic evidence | **2** | percent context outside the caption |

### 3.1 Label ownership (36)

Page-4 table fragments (21, all product labels are column or row fragments,
GT label is `Art der Einnahmen, z. B.` or the amount caption):

- text→multiline: `p04-text-001, -003, -004, -006, -007, -009, -010, -012,
  -013, -015, -016, -018` (labels `(Name, Vorname)`, `Sachleistungen`,
  `Haushaltsmitglied`, instruction prose).
- number→multiline: `p04-numb-001 … p04-numb-009` (label `- in Euro -`).

Missing caption (3): `p04-numb-010, -011, -012` (empty product label).

Stacked header anchor (5): `p02-date-001` (upper date band labelled
`Geburtsort`), `p02-text-006, -012, -018, -024` (lower `Geburtsort` band
labelled with the full `Geburtsdatum, Geburtsort` block and typed date).

Sibling/foreign caption (7): `p02-text-007, -010, -028, -026` (stacked or
option text above the cell), `p06-mult-001` (instruction sentence),
`p07-date-001` (`Behörde)` fragment), `p07-mult-004` (`Für wen?` instead of
`folgende/n Person/Leistungsträger (…, Anschrift)`).

### 3.2 Geometric classification (33)

- text→multiline (30): `p01-text-002, -003, -009; p02-text-001, -004, -013,
  -016, -020, -023, -031, -032, -037; p03-text-006, -007, -010, -012;
  p04-text-019, -020, -021, -022; p05-text-002, -003, -004, -006, -008, -010,
  -012; p07-text-002, -003, -004`. Correct caption; the box is a tall table
  row or a tall single-line cell.
- multiline→text (3): `p01-mult-003` (aspect 15.1 > the 8× cap),
  `p02-mult-001` (height 18.6 < the 24 pt floor), `p05-mult-002`
  (aspect 13.0 > 8×).

### 3.3 Insufficient date rule (5)

- `p01-date-002` (`Ab wann?`, date→text): the question word is not a date
  cue on the original-candidate path.
- `p02-text-038` (`Name, Vorname, Geburtsdatum`, text→date),
  `p08-text-001` (`Ort, Datum`, text→date),
  `p05-mult-003`, `p05-mult-004`
  (`An wen? (Name, Vorname, Geburtsdatum, Anschrift)`, multiline→date): a
  date noun inside a multi-role enumeration forces date.

### 3.4 Insufficient number rule (4)

`p05-numb-007 … p05-numb-010` (`Schwerbehinderung (Grad der Behinderung)`,
`Pflegegrad`, number→text). The frozen keyword lexicon v1 has no quantity
noun for `Grad` and the amount class is only used on the reconstruction path.

### 3.5 Missing semantic evidence (2)

`p02-numb-001, p02-numb-002` (`Antragsteller(in)`, number→text). The numeric
cue is the printed `%` next to the box, not the caption.

## 4. Reconstructed additions: 48, not 50; 9 wrong types confirmed

Comparing the 371 suggestions to the production run with 323 suggestions by
geometry (IoU < 0.5 against every baseline prediction) gives exactly
**48 appended candidates**, all at zero IoU; no baseline prediction is lost
(append-only). The prompt's `50` is two candidates higher than the measured
difference; the measured baseline is 323 → 371.

All 48 are matched to the v3 reference. Type result:

| | Count |
|---|---:|
| Wrong type before | **9** |
| Correct type before | 39 / 48 = 81.25 % |
| Correct after gate-safe rules (R8) | 46 / 48 = 95.83 % |
| Correct after R8 + stacked anchor (D) | 46 / 48 = 95.83 % |

The 9 wrong additions:

| GT field | Suggestion | Before | Cause |
|---|---|---|---|
| `p01-text-002` | `s_p0_0008` | text→multiline | geometric |
| `p01-text-003` | `s_p0_0009` | text→multiline | geometric |
| `p02-mult-001` | `s_p1_0059` | multiline→text | geometric |
| `p02-numb-001` | `s_p1_0082` | number→text | percent context |
| `p02-numb-002` | `s_p1_0084` | number→text | percent context |
| `p06-mult-001` | `s_p5_0006` | multiline→text | label ownership |
| `p07-text-003` | `s_p6_0019` | text→multiline | geometric (IBAN) |
| `p07-text-004` | `s_p6_0020` | text→multiline | geometric (BIC) |
| `p08-text-001` | `s_p7_0002` | text→date | date enumeration |

After the gate-safe rules the two survivors are `p03-text-004`
(`Wenn ja, welche Transferleistung?`, a deliberate rule harm) and
`p08-text-001` (kept date to protect the strong-type gate; see §6).

## 5. Strong-type gate: the 7 mismatches

| Suggestion | Expected | Actual | Label | Cause | Fixable now? |
|---|---|---|---|---|---|
| `s_p0_0041` | date | text | `Ab wann?` | date question cue missing | yes (date rule) |
| `s_p1_0025` | checkbox | text | `divers` | label ownership (option word) | yes (relabel) |
| `s_p1_0036` | checkbox | text | `divers` | label ownership | yes (relabel) |
| `s_p1_0047` | checkbox | text | `divers` | label ownership | yes (relabel) |
| `s_p1_0050` | checkbox | multiline | `nein` | label ownership (option word) | yes (relabel) |
| `s_p1_0078` | date | multiline | `Name, Vorname, Geburtsdatum` | metric rule: date noun in enumeration | no, scorer rule only |
| `s_p2_0003` | date | text | `Wenn ja, wer? (… Geburtsdatum)` | metric rule: same | no, scorer rule only |

The 7 are not all product type bugs: four are wrong captions (`divers`,
`nein`) and two are a coarse scorer rule that treats any caption containing
`datum` as a date field. `s_p1_0078` and `s_p2_0003` are typed correctly
relative to v3 (text) but cannot leave the strong mismatch without changing
the scorer (forbidden here).

## 6. The gate trap: fixing types can fail the gate

The strong expectation is computed from the **product label**, not the
reference. Every caption that contains `datum` expects `date`, and a
`text`/`multiline` prediction is incompatible. Demoting the multi-role date
fields to their v3 type therefore adds strong mismatches:

| Scenario | v3 type accuracy | Strong mismatches | Gate |
|---|---:|---:|---|
| Current run | 285 / 365 = 78.08 % | 7 / 156 = 4.487 % | pass (0.51 pp) |
| R6 ≠ date demotion allowed | 356 / 365 = 97.53 % | **10 / 156 = 6.410 %** | **FAIL** |
| R8 gate-safe (no date demotion) | **352 / 365 = 96.44 %** | **6 / 156 = 3.846 %** | pass |
| D = R8 + stacked anchor | **358 / 365 = 98.08 %** | 6 / 153 = 3.922 % | pass |
| C = R8 + 4 owner relabels | 352 / 365 = 96.44 % | **2 / 152 = 1.316 %** | pass (best) |

R6 is faster on type accuracy but **breaks the 5 % gate**. R8 is the
recommended activation subset: no existing date claim is demoted, so the gate
falls from 7 to 6 mismatches. D adds the stacked-header anchor ownership fix
and reaches 98.08 % at 3.92 %. C is the safest gate state (1.32 %) and needs
the four option-word relabels, not a type change.

## 7. Reference-data limit of the text/multiline label

GT `text` and GT `multiline` are not separable by the product's height/aspect
test:

- **52 of 101** matched GT text fields would pass the product multiline test
  `height ≥ max(2.2 × line, 24) and 80 ≤ width < 8 × height`.
- **6 of 18** matched GT multiline fields fail that same test.

Example: `p02-text-037` (`Name, Vorname, Geburtsdatum`, text, 195 × 40.9)
and `p02-mult-004` (`Name, Vorname, Anschrift`, multiline, 195 × 41.6) are
geometrically indistinguishable. The reference type follows the sibling
edition's AcroForm widget intent, not this print geometry. Any rule that
tries to match the v3 type by geometry alone will overfit; the general
signal is the caption's free-text semantics (`Anschrift`, `Grund`, open
follow-up) plus row context.

## 8. Proposed general rules (no form-specific hardcodes)

Rule order for non-checkbox fields. Constants are the measured lab
parameters; none is a form field name.

1. **G1 Signature.** A caption containing `Unterschrift`, `Namensangabe`,
   `unterschrieben` is `signature`. Already 3/3; keep first.
2. **D1 Date head.** A date claim needs a date noun or date question at the
   **head** of the caption (`Datum`, `Geburtsdatum`, `Sterbedatum`,
   `Einzugsdatum`, `wann`, `ab wann`, `seit wann`, `bis wann`). A person,
   place, address or status role before it (`Name`, `Vorname`, `Ort`,
   `Geburtsort`, `Anschrift`, `Familienstand`, …) blocks the date claim.
   Multi-role enumerations (`Name, Vorname, Geburtsdatum`,
   `An wen? (…, Geburtsdatum, Anschrift)`, `Ort, Datum`) are text or
   multiline, not date.
3. **N1 Amount / quantity.** Existing amount cues plus general quantity
   nouns and compounds: `Grad`, `Pflegegrad`, `-grad`, `Anteil`, `Prozent`,
   `Quote`, `-anzahl`, `Wert`, `Euro`, `Cent`, `-betrag`, `-summe`, `-miete`,
   `-einkommen`, `-entgelt`, `-zahlung`. Apply when no date/signature/keyword
   class claims the caption.
4. **N2 Unit context.** An empty caption under a column header that contains
   `Euro`/`Cent`/`Prozent` and whose x-band contains the field centre is
   `number`. A narrow field (width ≤ 90 pt) with a `%` glyph whose centre lies
   in the last 20 pt of the box (or up to 15 pt right of it) and inside its
   vertical span is `number`.
5. **F1 Free text.** A caption containing `Anschrift`, `Straße`, `Hausnr.`,
   `PLZ`, `Postleitzahl`, `Wohnungsnr.`, `Grund`, or an open follow-up
   `Wenn/Falls ja, welche(r) …` is `multiline`.
6. **S1 Single-line default.** Without G1/D1/N1/N2/F1 the field is `text`.
   A box is `multiline` by geometry only when it is **not row-normalised**
   (its height differs from the row median by more than 25 %) and the
   caption carries no structured value claim. This replaces the current
   height/aspect-only test for labelled fields.
7. **A1 Stacked-header anchor (ownership).** When a caption block has *k*
   printed lines and a cell has *k* vertically stacked writing bands (same
   x-band, gap ≤ 3 pt), the *j*-th line is the typing anchor of the *j*-th
   band. Use the anchor text for D1/N1/F1 and as the displayed label. This is
   the only way to separate `Geburtsdatum,` from `Geburtsort` in the same
   block.
8. **L1 Option-word relabel (ownership).** A non-checkbox field whose caption
   is a known option word (`divers`, `nein`, `ja`, …) must adopt its row or
   column header caption instead. This removes three `divers` and one `nein`
   strong mismatches.

Measured effect of the rules, applied in the lab to the 371 suggestions:

| Change | Changes | Matched fixes | Harms |
|---|---:|---:|---:|
| multiline→text (S1) | 49 | 46 | 0 (3 changes are unmatched false predictions) |
| text→number (N1/N2) | 9 | 9 | 0 |
| multiline→number (N1) | 9 | 9 | 0 |
| text→multiline (F1) | 6 | 4 | 2 (`p02-text-030` label ownership, `p03-text-004` ambiguity) |
| text→date (D1) | 1 | 1 | 0 |
| **R8 total** | **74** | **69** | **2** |
| **D total** (adds 4 date→text, 1 text→date, removes the `p02-text-030` harm) | **78** | **74** | **1** |
| C (R8 + 4 L1 relabels) | 4 labels | 4 strong | 0 |

Remaining after D (7): `p02-text-038`, `p05-mult-003`, `p05-mult-004`,
`p08-text-001` (kept wrong for the metric gate), `p03-text-004` (rule
ambiguity), `p07-date-001`, `p07-mult-004` (label ownership outside the
stacked block).

## 9. Dart port spec

Target files (product, not changed in this task):

- `packages/feldexa_recognition/lib/src/field_typing.dart`
- `packages/feldexa_recognition/lib/src/keyword_lexicon.dart` (read-only
  v1 lexicon; do not edit its classes)
- `packages/feldexa_recognition/lib/src/field_assembly.dart`

Port shape:

1. Add `_ValueClaim _classifyCaption(String text, {required bool multilineGeometry, required bool measurementValue})`
   and call it from both `_buildTypedAssignment` (original candidates) and
   `_reconstructedAssignment` (appended bands). One precedence table:
   `checkbox → signature → date-head → amount/quantity → unit-context →
   free-text → default text`.
2. Extend `_isAmountCaption` with the general quantity set in N1. Keep the
   frozen v1 keyword classes unchanged; the amount class runs only when
   `keywordType == null` (same slot as today's `measurementValue`).
3. Generalise `_isTextDateCaption` from `wer/wen/wem` to the D1 role set and
   run it **before** the keyword class on the original path, so
   `An wen? (…, Geburtsdatum, …)`, `Name, Vorname, Geburtsdatum` and
   `Ort, Datum` cannot become date. Add `ab wann` / `seit wann` as date
   questions in the same helper.
4. Replace the labelled-field `_isMultilineGeometry` call with S1:
   keep `_isMultilineGeometry` only as the unlabelled/neutral fallback.
   Add `_isRowNormalized(rect, pageFields)` with the 25 % row-median test.
5. Add `_stackedHeaderAnchor(candidate, caption, pageFields)` for A1 and use
   its line text as `typingText` (and, for display, as `labelText`). This is
   a label-ownership step, not a type override; it must run before typing.
6. Add `_isOptionWordCaption` + L1 in the label-assignment pass. A
   non-checkbox field captured with an option word adopts the row/column
   header. This is what removes the three `divers` and one `nein` strong
   mismatches.
7. Flag: `FEX_DE_TYPE_RULES` (default `0` until reviewed). Add
   `FEX_DE_TYPE_DATE_DEMOTION` (default `0`). R8 activates with
   `TYPE_RULES=1, DATE_DEMOTION=0`; the aggressive R6 path requires
   `DATE_DEMOTION=1` and **must not** ship before the strong-type scorer
   treats multi-role date captions as text. Keep the flag fail-open-free:
   only the exact trimmed `0` disables.
8. Tests (product): synthetic caption cases for each rule, a negative case
   for each blocking role, a stacked `Geburtsdatum,`/`Geburtsort` pair with
   two bands, the row-normalisation case, the `%`/`- in Euro -` context, the
   option-word relabel, and an unchanged checkbox/signature golden. Add a
   lab test that replays this script's JSON and asserts R8 ≥ 95 % v3 type
   accuracy and strong mismatch ≤ 5 % on the pinned run.

Acceptance for the port: v3 type accuracy ≥ 95 % on the pinned run, strong
mismatch ≤ 5 % (R8: 3.85 %), fully correct ≥ 264 / 388 = 68.04 %, no change
to checkbox (202/202), signature (3/3), date/number filled-type legs or the
scorer/GT.

## 10. Assumptions and constants

- The reference is v3 (`field-gt-v3.json`); its `labelRect` uses `xPt/yPt`
  keys and is not accepted by the closed `tools/metrics/field_metrics.dart`
  schema, so the analysis uses the committed Python parity matcher.
- `359` is the T403 qualification scorer's labelled denominator; it is not
  the v3 matched-pair count (365).
- The addition baseline is the 323-suggestion run; the measured addition
  count is 48, not 50.
- Lab constants introduced (not product constants): date role set
  (name/vorname/ort/geburtsort/anschrift/familienstand/…), amount/quantity
  set, free-text set, stacked gap 3 pt, row-median tolerance 25 %, `%` width
  cap 90 pt, unit adjacency 15 pt.
- No product file, scorer, GT or threshold was modified.

## 11. Reproduction

```sh
python3 reports/fex-de/2026-12-07-fex-de-type-errors.py \
  --run  reports/t403/run-20261206-main-e2e-501/wohngeld-run.json \
  --gt   reports/t403/lab-fex-de-textmissing/field-gt-v3.json \
  --out  reports/fex-de/2026-12-07-fex-de-type-errors.json
```

Expected summary: matched 365, type 285 → R8 352 → D 358,
strong 7/156 → R8 6/156, additions 48 with 9 wrong before and 2 after R8.
