# Cross-form recall reconstruction validation — BAföG and Bürgergeld

| Field | Value |
|---|---|
| Task | `FEX-DE-CROSSFORM-RECALL` |
| Branch | `fex-de-crossform-recall` |
| Base | `main` `10ebb5d` (recall reconstruction default OFF) |
| Evidence head | `a693db8` (tree `01a0538`) |
| Candidate | this commit (report-only commit on top of the evidence head) |
| Flag | `FEX_DE_RECALL_RECONSTRUCTION=0` vs `=1` |
| Device | `emulator-5554`, AVD `T025_Pixel7_API35_KVM_20261115`, API 35 |
| Corpus | `fex-de-0.1-pilot-2026-12-03`, manifest `b088f9d` |
| Forms / pages | 26 (10 BAföG, 16 Bürgergeld) / 99 |
| OFF run | `reports/fex-de/corpus/run-20261206-crossform-recall-off` — PASS, evidence `cf8791e` |
| ON run | `reports/fex-de/corpus/run-20261206-crossform-recall-on` — PASS, evidence `7d8a97a` |
| Structural diff | `reports/fex-de/corpus/run-20261206-crossform-recall-diff.json` — `843c69d` |
| Ground truth | `specs/001-scanned-form-workflow/reports/artifacts/2026-12-04-fex-de-gt` (BAföG 1, Bürgergeld uh1) |

Both runs use the same source tree, fixture hashes and staging contract; only the
compile-time recall define changes. The integration test drove the real import and
production editor analysis on every page. The flag is read in the production
analysis call; `ANALYSIS_RECALL:0` and `ANALYSIS_RECALL:1` appear in the two logs.

## 1. Totals

| Family | Forms | OFF suggestions | ON suggestions | Additions | Labeled additions | Append-only forms |
|---|---:|---:|---:|---:|---:|---:|
| BAföG | 10 | 386 | 405 | 19 | 19 | 10 / 10 |
| Bürgergeld | 16 | 1022 | 1022 | 0 | 0 | 0 / 16 |
| **Total** | **26** | **1408** | **1427** | **19** | **19** | **26 / 26** |

All 26 forms are append-only by exact page and rectangle: every OFF suggestion is
present in ON with the same page, rectangle, type and label. The 19 BAföG additions
are prepended above existing rows, so suggestion ids below shift (this is the
assembly's sorted id assignment, not a field change). The 16 Bürgergeld forms are
byte-identical field-for-field, with 0 id shifts.

Cost: production analysis 1,161,189 ms → 1,262,699 ms (+8.7 %); peak resident
856 MB → 902 MB (+5.4 %).

## 2. Per-form structural diff

| Form | Family | Pages | OFF | ON | Additions | Addition types | Append-only | Id shifts | Flagged additions |
|---|---|---:|---:|---:|---:|---|---|---:|---:|
| bafoeg-formblatt-1 | bafoeg | 8 | 84 | 87 | 3 | date 2, text 1 | yes | 20 | 0 |
| bafoeg-formblatt-10 | bafoeg | 4 | 30 | 32 | 2 | date 1, text 1 | yes | 13 | 0 |
| bafoeg-formblatt-2 | bafoeg | 2 | 43 | 44 | 1 | text 1 | yes | 28 | 0 |
| bafoeg-formblatt-3 | bafoeg | 6 | 72 | 74 | 2 | date 1, text 1 | yes | 22 | 0 |
| bafoeg-formblatt-4 | bafoeg | 2 | 22 | 25 | 3 | date 2, text 1 | yes | 17 | 0 |
| bafoeg-formblatt-5 | bafoeg | 2 | 4 | 5 | 1 | text 1 | yes | 4 | 0 |
| bafoeg-formblatt-6 | bafoeg | 2 | 30 | 32 | 2 | date 1, text 1 | yes | 19 | 0 |
| bafoeg-formblatt-7 | bafoeg | 4 | 29 | 31 | 2 | date 2 | yes | 0 | 1 |
| bafoeg-formblatt-8 | bafoeg | 2 | 39 | 41 | 2 | date 1, text 1 | yes | 23 | 0 |
| bafoeg-formblatt-9 | bafoeg | 2 | 33 | 34 | 1 | date 1 | yes | 1 | 0 |
| buergergeld-anlage-bb | buergergeld | 2 | 32 | 32 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-ek | buergergeld | 4 | 70 | 70 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-hg | buergergeld | 2 | 27 | 27 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-kdu | buergergeld | 3 | 83 | 83 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-ki | buergergeld | 5 | 57 | 57 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-meb | buergergeld | 4 | 51 | 51 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-se | buergergeld | 3 | 44 | 44 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-sv | buergergeld | 2 | 19 | 19 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-uf | buergergeld | 7 | 164 | 164 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-uh1 | buergergeld | 3 | 52 | 52 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-uh2 | buergergeld | 3 | 52 | 52 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-uh3 | buergergeld | 4 | 69 | 69 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-ve | buergergeld | 2 | 18 | 18 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-vm | buergergeld | 6 | 92 | 92 | 0 | — | yes | 0 | 0 |
| buergergeld-anlage-wep | buergergeld | 7 | 92 | 92 | 0 | — | yes | 0 | 0 |
| buergergeld-hauptantrag | buergergeld | 8 | 100 | 100 | 0 | — | yes | 0 | 0 |

## 3. The 19 additions

| Form | Page | Type | Label | Flags | Local caption |
|---|---|---|---:|---|---|
| bafoeg-formblatt-1 | p0 | text | Förderungsnummer (falls vorhanden) | — | yes |
| bafoeg-formblatt-1 | p5 | date | Datum, Unterschrift/Namensangabe der/des gesetzlichen VertreterinNertreters (bei Minderjährigen) | — | yes |
| bafoeg-formblatt-1 | p5 | date | Datum, UnterschriftUNamensangabe durch die auszubildende Person | — | yes |
| bafoeg-formblatt-10 | p0 | text | Förderungsnummer (nur falls vorhanden) | — | yes |
| bafoeg-formblatt-10 | p2 | date | Datum, UnterschriftU/Namensangabe der auszubildenden Person | — | yes |
| bafoeg-formblatt-2 | p0 | text | Förderungsnummer (falls vorhanden) | — | yes |
| bafoeg-formblatt-3 | p0 | text | Förderungsnummer (falls vorhanden) | — | yes |
| bafoeg-formblatt-3 | p3 | date | Datum, UnterschrifUNamensangabe durch die erklärende Person | — | yes |
| bafoeg-formblatt-4 | p0 | text | Förderungsnummer (falls vorhanden) | — | yes |
| bafoeg-formblatt-4 | p1 | date | Datum, UnterschriftUNamensangabe durch die auszubildende Person | — | yes |
| bafoeg-formblatt-4 | p1 | date | Datum, Unterschrift/Namensangabe durch den anderen Elternteil | — | yes |
| bafoeg-formblatt-5 | p0 | text | Förderungsnummer (falls vorhanden) | — | yes |
| bafoeg-formblatt-6 | p0 | text | Förderungsnummer (falls vorhanden) | — | yes |
| bafoeg-formblatt-6 | p1 | date | Datum, Unterschrift/Namensangabe durch die auszubildende Person | — | yes |
| bafoeg-formblatt-7 | p0 | date | Datum, UnterschriftUNamensangabe durch die auszubildende Person Datum, UnterschrifUNamensangabe durch die gesetzliche | long-label | yes |
| bafoeg-formblatt-7 | p3 | date | Datum, UnterschriftUNamensangabe durch die Einkommen beziehende Person | — | yes |
| bafoeg-formblatt-8 | p0 | text | Förderungsnummer (falls vorhanden) | — | yes |
| bafoeg-formblatt-8 | p1 | date | Datum, Unterschrift/Namensangabe durch die auszubildende Person | — | yes |
| bafoeg-formblatt-9 | p1 | date | Datum, Unterschrift/Namensangabe durch die auszubildende Person | — | yes |

Every addition is labeled and matched a nearby local caption (`labelLocal` true for
19/19). There are **0 unlabeled, 0 duplicate, 0 checkbox-containing, 0
printed-text-inside, 0 empty and 0 label-not-local** additions.

Two shape families account for all additions:

* **8 top writing boxes** under an in-cell `Förderungsnummer` caption (BAföG forms
  1, 2, 3, 4, 5, 6, 8, 10). These are true blanks that the frozen detector missed
  because the caption splits the cell.
* **11 signature/date bands** under `Datum, Unterschrift/Namensangabe …` captions,
  mostly at page ends.

One addition is flagged: BAföG 7 p0 `s_p0_0008` carries a label that concatenates
the left and the right signature caption (“… durch die auszubildende Person Datum,
Unterschrift … durch die gesetzliche”). Its rectangle is the left band only, so the
right caption is borrowed. Five further labels carry OCR slash joins
(`UnterschriftUNamensangabe`, `VertreterinNertreters`); those joins also occur in
ordinary OCR labels and are not caption borrowing.

## 4. Ground-truth forms

The committed extractor artifacts are not the T403 v3 GT; absolute rates are
conservative because a product suggestion rectangle can include the label while the
widget GT is the writing box. The OFF→ON delta and the addition classification are
the evidence.

| Form | GT fields | OFF TP / FP / FN | ON TP / FP / FN | Precision | Recall | Type acc. | Label acc. | Additions true-new / duplicate / false |
|---|---:|---|---|---|---|---|---|---|
| bafoeg-formblatt-1 | 235 | 43 / 41 / 192 | 46 / 41 / 189 | 0.5119 → 0.5287 | 0.1830 → 0.1957 | 1.0000 → 0.9348 | 0.5116 → 0.5000 | 3 / 0 / 0 |
| buergergeld-anlage-uh1 | 44 | 38 / 14 / 6 | 38 / 14 / 6 | 0.7308 → 0.7308 | 0.8636 → 0.8636 | 0.7368 → 0.7368 | 0.7105 → 0.7105 | 0 / 0 / 0 |

* BAföG 1: 43 → 46 TP, **41 → 41 FP**, 192 → 189 FN; 3 additions, all matched GT,
  0 duplicate, 0 false. The three additions are the `Förderungsnummer` box and the
  two signature bands. Field recall improves 18.30 % → 19.57 %, precision 51.19 % →
  52.87 %.
* Bürgergeld uh1: exactly unchanged (52 suggestions, 38 TP, 14 FP, 6 FN, 0
  additions), so the flag does not disturb an already-covered form.
* Type accuracy on BAföG 1 drops 100 % → 93.48 % and aggregate type accuracy
  87.65 % → 84.52 %; the three added fields are typed `text`/`date` where GT says
  `multiline`/`text`.
* Label accuracy on BAföG 1 drops 51.16 % → 50.00 %; only 1 of the 3 added labels
  is normalized-correct (the `Förderungsnummer`; the two signature labels carry OCR
  slash joins). Fully correct fields are unchanged at 22.

## 5. False additions and borrowed captions

* **False additions on GT forms: 0.** The three BAföG 1 additions all match GT
  widgets on the same page with IoU ≥ 0.74.
* **Structural false-addition signals: 0.** No addition overlaps an existing field
  or another addition, contains a checkbox, covers printed text, has an empty/short
  rectangle, or lacks a local caption.
* **Borrowed caption: 1** (BAföG 7 p0, left signature band labelled with both left
  and right captions). It is a true field with a wrong, overlong label, not a false
  field.
* **Type mismatch: 3 / 3 added GT fields** — the signature bands become `date`
  although the GT widget is `text`, and the top box becomes `text` although GT is
  `multiline`. This is a general typing-gate issue: a combined “Datum,
  Unterschrift” line is not a pure date field.

## 6. Other gates

| Gate | Result |
|---|---|
| Integration OFF / ON | PASS, 26/26 forms, 99/99 pages, all tests passed |
| Privacy checks | PASS in both runs (log and source) |
| `flutter analyze --no-pub` | PASS, no issues (124.4 s) |
| `dart format --set-exit-if-changed .` | PASS, 448 files, 0 changed |
| `flutter test` recognition | 694 passed |
| `flutter test` application | 227 passed |
| Corpus tool tests | driver contract, predictions, selector, recall diff: OK |
| Export / placement | Not provided by the corpus harness; product export/placement code unchanged |

## 7. Assessment and recommendation

The flag generalizes beyond Wohngeld: every addition is a real writing band, and
the 16 Bürgergeld forms are untouched. There are no false fields, no duplicates and
no geometry damage. But the added fields are not clean enough for the stated
activation gate:

1. **Type regression.** All 11 signature bands are typed `date`; the GT signature
   fields are `text`. Combined date+signature captions need a general typing rule
   (`multiline`/`text`, not `date`).
2. **One borrowed caption.** BAföG 7 p0 merges the left and right signature
   captions into one label. A caption line must be split at large horizontal gaps
   and the span with the greatest x-overlap with the band selected.
3. **OCR label joins.** Five signature labels contain `UN`/`N` joins from OCR
   (`UnterschriftUNamensangabe`). This is a baseline label-repair issue that the new
   fields inherit, not a recall-specific caption choice, but it lowers label
   accuracy.

**Recommendation: keep `FEX_DE_RECALL_RECONSTRUCTION` OFF for now.** Apply the two
general fixes above (signature typing gate and caption-span split), optionally add
slash label repair, and rerun this exact 26-form harness. Activate when the three
BAföG 1 additions are type- and label-correct, the long-label flag is gone, and all
26 forms remain append-only with zero false additions.

If the owner explicitly accepts imperfect types/labels on otherwise true added
fields, ON would be safe from a false-field/geometry standpoint — but it does not
meet the strict no-regression activation rule on the current evidence.
