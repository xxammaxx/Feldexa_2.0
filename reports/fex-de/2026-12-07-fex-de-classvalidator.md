# FEX-DE classification validation (task `class-validator`, 2026-12-07)

Independent audit of the three T403 error-classification reports. Evidence only; no product code, scorer, GT or threshold was changed.

| Field | Value |
|---|---|
| Task | `class-validator` |
| Baseline | `main` `3a8b4a0` |
| Run | `reports/t403/run-20261206-main-e2e-501/wohngeld-run.json` (SHA-256 `7ec73324…c8377`) |
| Reference | `reports/t403/lab-fex-de-textmissing/field-gt-v3.json` (SHA-256 `2411a3b7…f0994`) |
| Fixture | `Wohngeldantrag.pdf` (SHA-256 `57f4f3f9…1463`, 8 pages) |
| Audited reports | `fex-de-labelinventory`, `fex-de-cluster68`, `fex-de-typeerr` (2026-12-07) |
| Evidence | `reports/fex-de/2026-12-07-fex-de-classvalidator.{md,json}` and `2026-12-07-fex-de-classvalidator-audit.py` |

## 1. Verdict

The core classifications and measurements of all three reports are reproducible from the raw run, the v3 reference and the PDF. **No classification is overturned.** The audit found **17 corrections** (14 substantive, 3 rounding/definition notes), all in narrative wording, derived-count composition, or one metric reconciliation; none changes the 43/12 inventory, the 7 sibling swaps, the 9 added-type cases, the page-4/6/8 cluster counts, the guarded-rule 10/0 result, or the R8/D type results.

| Report | Core result audited | Status |
|---|---|---|
| Inventory | official 371/359/316/43/0; field-GT 365/272/93; 43+12 records; 7 siblings; guarded 10 fixes/0 losses | **PASS** (with C1-C6, C16) |
| Cluster | page 4 25 wrong/0 missing; page 6 5 wrong/14 missing; page 8 0 wrong/2 missing; V0-V6; detection | **PASS** (with C7-C14) |
| Type | 365 pairs, 285/365 type, 80 wrong types, 48 additions/9 wrong, strong 7/156, R8/D metrics | **PASS** (with C15) |

## 2. Independent recomputation

### 2.1 Official qualification scorer (Dart, authoritative)

Rerun of `tools/metrics/wohngeld_qualification.dart` on the same run, PDF and checkbox GT:

```
T403 verdict=FAIL suggestions=371 labels=0.880 checkboxes=1.000 cer=0.014
exit 1
```

Counts: 371 suggestions, 359 labeled, **316 matched, 43 mismatched, 0 no-source**, accuracy `316/359 = 0.8802228`, verdict FAIL. Per page mismatched: 1:5, 2:15, 3:3, 4:11, 5:0, 6:5, 7:2, 8:2. Strong-type: **156 strong, 7 mismatches (4.487%)**. Checkboxes: 202/202, precision and recall 1.0.

### 2.2 Field-GT matching and label accuracy

Independent greedy one-to-one matcher (same page, IoU >= 0.5, highest IoU first, ties GT then prediction order), official `_normalizeLabel` semantics:

* **365 matched pairs**, 23 unmatched GT, 6 unmatched predictions, 0 duplicate associations.
* **272/365 = 0.745205 label-correct**, **93 wrong pairs**.
* 353 matched pairs carry a product label: 272/353 = 0.770538 normalized, 270/353 = 0.764873 exact.
* Per-page (GT / matched / correct / wrong / missing): 1: 50/49/41/8/1; 2: 85/85/51/34/0; 3: 51/51/42/9/0; 4: 80/80/55/25/0; 5: 55/50/43/7/5; 6: 40/26/21/5/14; 7: 21/20/15/5/1; 8: 6/4/4/0/2.
* Type-agnostic: 365 TP, 6 FP, 23 FN; precision 0.98383, recall 0.94072, F1 0.96179.

### 2.3 Official 43 vs the field-GT 93

The two metrics are not the same error set:

* Of the 43 official mismatches, **38 are field-GT label-wrong pairs**, **1 is field-GT label-correct** (`s_p5_0021`, doubled `))`), and **4 are unmatched false-positive suggestions** (`s_p0_0036`, `s_p5_0025`, `s_p7_0003`, `s_p7_0006`).
* **55** field-GT label-wrong pairs are *not* in the official 43 because the proximity metric accepts another nearby line.
* Of the 316 qualification-correct suggestions, **271** are field-GT label-correct and **45** are not (43 paired non-correct + 2 unpaired); **1** field-GT-correct suggestion (`s_p5_0021`) is qualification-mismatched. The cluster report's `44` is only the total difference `316 - 272`.

### 2.4 Type accuracy and additions

* **285/365 = 0.780822** same-type pairs; **80 wrong types**; confusion matrix exactly as in the type report.
* Baseline run `run-20261206-main-e2e-498` has 323 suggestions; the current run adds **48** geometric candidates (all at IoU 0.0 against every baseline prediction); **0** baseline predictions are lost (all 323 have a >=0.5 counterpart).
* All 48 additions match a GT field; **9** are type-wrong before, 39 correct; R8 and D each correct **46/48**.

## 3. Inventory audit

### 3.1 The 43 official mismatches and the 12 unlabeled suggestions

All 43 records and all 12 records are present with the correct suggestion id, page, product type, geometry (within 0.01 pt of the 2-decimal JSON), expected GT label, actual label, and GT pairing. 39 of the 43 pair to the recomputed one-to-one GT field; the 4 `false_positive_duplicate` records are unmatched suggestions with `gtFieldId: null` by design. The 12 unlabeled records all have `labelText: null` and pair to the stated GT field. **0 discrepancies.**

Cause counts recompute exactly:

* 43: `ocr_glyph_error` 10, `table_cell_fragment` 10, `false_positive_duplicate` 4, `question_heading_borrowed` 3, `borrowed_caption_other_field` 3, `stacked_header_wrong_owner` 2, `stacked_header_overreach` 2, `prose_or_instruction` 2, `scorer_gt_soft_hyphen` 2, `option_word_borrowed` 2, `stacked_header_partial` 1, `row_heading_borrowed` 1, `merged_question_option` 1.
* 12: `merged_option_line` 3, `table_header_lost` 3, `short_abbreviation_suppressed` 2, `low_confidence_ocr` 2, `option_word_missing_from_ocr` 1, `remote_multiline_option_not_attached` 1.

The causes are supported by the raw evidence: the 10 glyph cases have a clean text-layer line equal to the GT label and a production-OCR variant equal to the product label; the soft-hyphen cases have U+00AD in GT; the page-4 fragments take the person cell, bullet example, unit line or paragraph; the heading cases take a printed question/heading; the 12 unlabeled cases have the printed option word at the box (eight of nine) or a three-line caption 58-84 pt above; the three page-4 number cells have no in-cell caption and a header 337-395 pt above.

Corrections: `nein` owner is p04-chk-035 (C1); the 'same row band' claim is false for 4/7 (C2); the glyph mechanism list wrongly includes `vereinbart?ja` (C5); `table_header_lost` is a misnomer (C6).

### 3.2 Sibling ownership: all seven cases

| Suggestion | Page | GT field | Expected GT | Actual | Borrowed owner | Before | After guard | Verdict |
|---|---:|---|---|---|---|---|---|---|
| `s_p1_0025` | 2 | `p02-text-017` | Familienstand | divers | `p02-chk-007` (divers) | GT-wrong | Familienstand | **PASS** |
| `s_p1_0036` | 2 | `p02-text-019` | Familienstand | divers | `p02-chk-012` (divers) | GT-wrong | Familienstand | **PASS** |
| `s_p1_0047` | 2 | `p02-text-029` | Familienstand | divers | `p02-chk-016` (divers) | GT-wrong | Familienstand | **PASS** |
| `s_p1_0050` | 2 | `p02-text-026` | Derzeit ausgeübte | nein | `p02-chk-022` (nein) | GT-wrong | Derzeit ausgeübte | **PASS** |
| `s_p3_0067` | 4 | `p04-chk-037` | ja | nein | `p04-chk-035` (nein) | GT-wrong | ja | **PASS** |
| `s_p1_0051` | 2 | `p02-text-030` | Geburtsdatum, | Grund für die Änderung | `p02-mult-001` (Grund für die Änderung) | GT-wrong | Geburtsdatum, | **PASS** |
| `s_p6_0018` | 7 | `p07-mult-004` | folgende/n Person/Leistungsträger (Name, Vorname, Anschrift) | Für wen? (Name, Vorname) | `p07-text-002` (Für wen? (Name, Vorname)) | GT-wrong | folgende/n Person/Leistungsträger (Name, Vorname, Anschrift) | **PASS** |

All seven are true swaps: the actual label equals another near GT field's label; all pair to the expected GT field; all are GT-wrong before; the guarded rule fixes 7/7 with 0 losses. The structural bullets in the inventory report are not literally true for all seven (C1/C2): `s_p1_0050`, `s_p3_0067`, `s_p1_0051` and `s_p6_0018` have vertical gaps 20.8-110.0 pt, and the `nein` borrowed by `s_p3_0067` belongs to `p04-chk-035`, not `p04-chk-038`.

### 3.3 Guarded rule and projection

* Rerun: **12 changed, 10 fixes, 0 losses, 272 -> 282** field-GT correct. The 10 fixes are the 7 siblings plus `s_p1_0014` (stacked header), `s_p0_0035` (glyph), `s_p6_0003` (borrowed caption). The two neutral changes (`s_p3_0001`, `s_p1_0045`) were already wrong and remain wrong. All 10 after-labels equal GT under the official normalizer, so **282** also holds under the official comparator.
* **Only `s_p1_0014` is fixed by the guarded rule among the two stacked-header cases.** `s_p1_0003` has the correct rule caption (`Familienstand`) but `guarded_override` does not trigger (no reason); it is fixed only by full reselection (C3).
* Full reselection: **46 fixes / 36 losses / 282 correct**; it fixes `s_p1_0002`, `s_p1_0040`, `s_p1_0046` as stated.
* Official projection: applying the 12 after-labels to the lab qualification matcher gives **317 matched / 42 mismatched** (`317/359 = 0.883008`): +4 matched (`s_p3_0001`, `s_p3_0067`, `s_p0_0035`, `s_p6_0003`) and -3 divers (`s_p1_0036`, `s_p1_0047`, `s_p1_0025`). **PASS.**

## 4. Cluster audit (page 4, 6, 8)

### 4.1 Counts and per-field lists

Independent per-page recomputation gives exactly:

| Cluster | GT | Matched | Correct | Wrong | Missing |
|---|---:|---:|---:|---:|---:|
| Page-4 income table | 80 | 80 | 55 | **25** | **0** |
| Page 6 rent/cost table | 40 | 26 | 21 | **5** | **14** |
| Page 8 signing blocks | 6 | 4 | 4 | **0** | **2** |

The wrong and missing id sets match the report exactly. Page 4 wrong: `p04-text-001, -003, -004, -006, -007, -009, -010, -012, -013, -015, -016, -018`, `p04-numb-001..012`, `p04-chk-037`. Page 6 wrong: `p06-chk-005, p06-mult-001, p06-numb-001, p06-chk-013, p06-chk-015`. Page 6 missing: `p06-numb-002..007, p06-numb-009..014, p06-text-001, p06-text-003`. Page 8 missing: `p08-text-002, p08-text-003`.

All 126 `perField` entries have the correct GT label, product label, prediction id, IoU and status (0 mismatches). Page 8 has the one type mismatch with a correct label: `p08-text-001` is GT `text`, predicted `date`, label `Ort, Datum`.

### 4.2 Variant table and hypotheses

The rerun reproduces the variant table exactly:

| Variant | Correct / 365 | Fixed vs product | Regressed vs product | Page 4 | Page 6 | Page 8 |
|---|---:|---:|---:|---|---|---|
| V0_baseline | 294/365 | 34 | 12 | 56/80 | 25/26 | 3/4 |
| V1_header_stack | 305/365 | 45 | 12 | 67/80 | 25/26 | 3/4 |
| V2_guidance_header | 301/365 | 41 | 12 | 63/80 | 25/26 | 3/4 |
| V3_stack_guidance | 312/365 | 52 | 12 | 74/80 | 25/26 | 3/4 |
| V4_stack_guidance_ownership | 318/365 | 59 | 13 | 80/80 | 25/26 | 3/4 |
| V5_plus_instruction | 318/365 | 59 | 13 | 80/80 | 25/26 | 3/4 |
| V6_plus_option_hygiene | 318/365 | 59 | 13 | 80/80 | 25/26 | 3/4 |

* **H1 (V1 vs V0):** +11 fixes, 0 regressions. Incremental amount fixes are `p04-numb-001..011` (11/12); `p04-numb-012` remains wrong and is fixed only by H3. V1's page-4 *total* fixed vs product is 12, but that includes the baseline-fixed `p04-chk-037`. **C8:** '12/12 amount cells' and P1's `fixed: 12` (p04-numb-001..012) overcount by one.
* **H2 (V2 vs V0):** +7 fixes, 0 regressions. Standalone income fixes are 7/12 (`p04-text-001, -003, -004, -006, -007, -009, -010`); the 8th page-4 total fix is `p04-chk-037`. With H3 ownership all 12 income cells are correct. **C9:** '8/12 standalone' and P2's note overcount by one.
* **H3 (V4 vs V3):** net +6 correct = 10 gross fixes - 4 gross regressions. Page-4 fixes: 5 remaining income (`p04-text-012, -013, -015, -016, -018`) + 1 amount (`p04-numb-012`), 0 page-4 regressions; page-4 25/25 requires H1+H2+H3. Gross new product-correct losses are `p01-date-002`, `p01-text-007`, `p02-mult-004`, `p02-mult-005`; net product-regression count +1 because V4 recovers `p02-text-006`, `p02-text-012`, `p05-numb-010`. **C10/C11:** '6 income cells' should be 5 income + 1 amount; `p07-text-003` is a pre-existing V0/V3 regression, not a new H3 regression.
* **H4 (V5):** no change beyond V4 (0 fixes/0 regressions) — PASS.
* **H5 (V0 clean text):** fixes exactly the four page-6 wrong labels `p06-chk-005`, `p06-mult-001`, `p06-chk-013`, `p06-chk-015`; `p06-numb-001` remains wrong — PASS.
* **H6 (V0 option pair):** fixes `p04-chk-037` — PASS.

### 4.3 Detection potential

The rerun reproduces all 16 cluster detection rows exactly (bestIoU, surface, cellHeightRatio, gate): `prototype_found` 2 (`p06-numb-002`, `p06-text-003`, IoU 0.521, gate pass), `weak_geometry` 11, `no_prototype` 3 (`p06-text-001`, `p08-text-002`, `p08-text-003`). The zero-recovery conclusion for P6 survives.

**C12:** 'eleven cells ... fail the blank-band gate' is wrong: 9 fail; `p06-numb-012` (0.552) and `p06-numb-014` (0.561) pass the gate but fail IoU >= 0.5 (0.456/0.457).

### 4.4 Page 8 and reconciliation

* `s_p7_0003` spans y 592.9-650.1 and `s_p7_0006` y 698.0-755.5; the two GT writing fields have IoU 0.3463/0.3453 with those suggestions (C13: 0.35/0.36 is a 2-dp rounding). p08-text-001 is a date/text type mismatch with the correct label. **PASS.**
* **C7:** the '44 of 316 correct claims do not survive' statement is off by one as a claim count. Exact: 271 of 316 are field-GT-correct, 45 are not (43 paired non-correct + 2 unpaired), and 1 field-GT-correct suggestion (`s_p5_0021`) is qualification-mismatched.

## 5. Type audit

### 5.1 Matching, type accuracy, 80 wrong types

Recomputed from raw run + GT: **365 pairs**, **285/365 = 0.780822** same-type, **80 wrong types**. The 80 `(gtId, sugId, gtType, predType)` rows and the full confusion matrix match the report exactly.

Cause split, recomputed from the 80 rows: **label ownership 36** (page-4 table fragment 21, sibling/foreign caption 7, stacked-header anchor 5, missing caption 3), **geometric classification 33** (30 tall single-line text->multiline, 3 wide/short multiline->text), **insufficient date rule 5** (1 `ab wann`, 4 multi-role enumerations), **insufficient number rule 4** (`Grad`/`Pflegegrad`), **missing semantic evidence 2** (`%` context). All id lists match the report. **PASS.**

The 5 stacked-anchor rows are `p02-date-001`, `p02-text-006`, `p02-text-012`, `p02-text-018`, `p02-text-024`; the 7 sibling/foreign are `p02-text-007, -010, -026, -028`, `p06-mult-001`, `p07-date-001`, `p07-mult-004`; the 3 missing captions are `p04-numb-010..012`.

### 5.2 Additions: 48, not 50; nine wrong types

Independent geometry against the 323-suggestion baseline: **48 additions**, all at zero IoU, append-only (0 baseline predictions lost); all 48 match a GT field; **9 type-wrong before**, 39 correct. The nine cases:

| GT field | Suggestion | Page | GT type | Predicted | Cause |
|---|---|---:|---|---|---|
| `p01-text-002` | `s_p0_0008` | 1 | text | multiline | row_height_or_aspect |
| `p01-text-003` | `s_p0_0009` | 1 | text | multiline | row_height_or_aspect |
| `p02-mult-001` | `s_p1_0059` | 2 | multiline | text | row_height_or_aspect |
| `p02-numb-001` | `s_p1_0082` | 2 | number | text | unit_or_percent_context |
| `p02-numb-002` | `s_p1_0084` | 2 | number | text | unit_or_percent_context |
| `p06-mult-001` | `s_p5_0006` | 6 | multiline | text | sibling_or_foreign_caption |
| `p07-text-003` | `s_p6_0019` | 7 | text | multiline | row_height_or_aspect |
| `p07-text-004` | `s_p6_0020` | 7 | text | multiline | row_height_or_aspect |
| `p08-text-001` | `s_p7_0002` | 8 | text | date | multi_role_enumeration |

After R8 the two survivors are `p03-text-004` (rule harm) and `p08-text-001` (kept date for the gate); R8 and D each give 46/48. **PASS.**

### 5.3 Strong gate and R8/D/C

| Scenario | Type correct / 365 | Strong mismatches | Gate |
|---|---:|---:|---|
| Current run | 285 (78.08%) | 7/156 = 4.487% | pass (0.513 pp) |
| R6 aggressive date demotion | 356 (97.53%) | 10/156 = 6.410% | **FAIL** |
| R8 gate-safe | 352 (96.44%) | 6/156 = 3.846% | pass |
| D = R8 + stacked anchor | 358 (98.08%) | 6/153 = 3.922% | pass |
| C = R8 + 4 owner relabels | 352 (96.44%) | 2/152 = 1.316% | pass |

R8: 74 changes, **69 fixes, 2 harms** (`p02-text-030`, `p03-text-004`); fully correct 225 -> 264. D: 78 changes, **74 fixes, 1 harm** (`p03-text-004`); fully correct 267. These match the report. **C15:** D's 153 denominator (vs 156) is a real metric change because 3 anchored labels leave the strong set; the 3.92% is arithmetically correct but not directly comparable to 4.49%.

### 5.4 Geometry evidence and the 278/359 hybrid

* `52/101` matched GT `text` fields pass the product multiline test; `6/18` matched GT `multiline` fields fail it. **PASS.**
* `278/359` is exactly `(285-7)/(365-6)` and is not an official metric. **PASS.**

## 6. Sample verification (24 individual fields)

Every row below was checked against the raw run suggestion and the v3 reference. The sibling (7) and added-type (9) tables above cover the remaining required cases; together **40 row verifications** (some fields overlap tables) were performed, exceeding the required 20 individual + 7 sibling + 9 added-type.

| Suggestion | Page | Cause | Product label | GT label | Independent evidence |
|---|---:|---|---|---|---|
| `s_p0_0031` | 1 | ocr_glyph_error | 'UStudent/in oder Auszubildender' | 'Student/in oder Auszubildende/r' | clean text line `Student/in oder Auszubildende/r` @0.0; production OCR `…UStudent/in oder Auszubildender` @0.0 |
| `s_p0_0035` | 1 | ocr_glyph_error | 'Jaus sonstigen Gründen nicht erwerbstäig' | 'aus sonstigen Gründen nicht erwerbstätig' | clean text `aus sonstigen Gründen nicht erwerbstätig` @4.2; production OCR `…Jaus…erwerbstäig` @0.0 |
| `s_p0_0037` | 1 | question_heading_borrowed | '2 Haben Sie in den letzten zwölf Monaten bere | 'ja' | product label = question heading `2 Haben Sie…` @19.1; GT = option `ja` |
| `s_p1_0002` | 2 | stacked_header_partial | 'Geburtsort' | 'Geburtsdatum,\nGeburtsort' | product label = second header line `Geburtsort`; GT = full stacked block `Geburtsdatum, Geburtsort` |
| `s_p1_0003` | 2 | stacked_header_wrong_owner | 'Geschlecht' | 'Familienstand' | product label = header `Geschlecht` @6.8; GT `Familienstand`; Geschlecht belongs to the checkbox block |
| `s_p1_0040` | 2 | stacked_header_overreach | 'Geburtsdatum, Geburtsort' | 'Geburtsdatum,' | product label = full block `Geburtsdatum, Geburtsort`; GT repeated header is only `Geburtsdatum,` |
| `s_p1_0048` | 2 | scorer_gt_soft_hyphen | 'Staatsangehörigkeit' | 'Staatsange\xad\nhörigkeit' | GT contains U+00AD (`Staatsange\xadhörigkeit`); product label is the correct unbroken word |
| `s_p1_0051` | 2 | borrowed_caption_other_field | 'Grund für die Änderung' | 'Geburtsdatum,' | product label = caption of p02-mult-001 (`Grund für die Änderung`); GT is the field's own `Geburtsdatum,` |
| `s_p1_0056` | 2 | ocr_glyph_error | 'Dia' | 'ja' | clean text `ja` @0.0; production OCR `Dia` @0.0 |
| `s_p1_0076` | 2 | row_heading_borrowed | 'Bei nicht nur vorübergehend getrennt lebenden | 'ja' | product label = row heading `Bei nicht nur vorübergehend…` @63.4; GT `ja` |
| `s_p2_0001` | 3 | question_heading_borrowed | '10 Ist ein Haushaltsmitglied innerhalb der le | 'ja' | product label = question heading `10 Ist ein Haushaltsmitglied…` @61.9; GT `ja` |
| `s_p2_0046` | 3 | ocr_glyph_error | 'Ausbildungsgeld (SGB II)' | 'Ausbildungsgeld (SGB III)' | clean text `Ausbildungsgeld (SGB III)` @6.0; production OCR `Ausbildungsgeld (SGB II)` @1.4 |
| `s_p3_0001` | 4 | table_cell_fragment | '(Name, Vorname)' | 'Art der Einnahmen, z. B.' | product label = person-column fragment `(Name, Vorname)` @30.6 left; GT = income column header |
| `s_p3_0030` | 4 | table_cell_fragment | '- in Euro -' | 'Höhe der (Brutto-) Einnahmen bzw. der positiv | product label = unit line `- in Euro -` @166.3; GT = 10-line amount header |
| `s_p5_0005` | 6 | ocr_glyph_error | 'O sonstige(r) Nutzungsberechtigte(r) (z. B. I | 'sonstige(r) Nutzungsberechtigte(r) (z. B. Inh | clean text has correct option; production OCR adds `O ` prefix and `Dauervwohnrechts` |
| `s_p5_0009` | 6 | prose_or_instruction | '(Falls Sie in Untermiete wohnen, geben Sie bi | 'Gesamtfläche des Wohnraums' | product label = instruction `(Falls Sie in Untermiete wohnen…)` left 11.5; GT `Gesamtfläche des Wohnraums` |
| `s_p5_0015` | 6 | merged_question_option | 'vereinbart?ja' | 'ja' | production OCR `26 Wurde … vereinbart?ja` @0.0; question tail + option merged |
| `s_p5_0021` | 6 | ocr_glyph_error | 'von anderen Personen entgeltlich (bitte Vertr | 'von anderen Personen entgeltlich (bitte Vertr | clean text has single `)`; production OCR has doubled `))`; GT correct |
| `s_p0_0029` | 1 | merged_option_line | None | 'Selbständige/r' | label null; production OCR merged `Arbeitnehmer/in USelbständige/rBeamter/Beamtin…` @0.0 |
| `s_p1_0019` | 2 | option_word_missing_from_ocr | None | 'weiblich' | label null; clean text `weiblich` @0.0; production OCR has no `weiblich` near (nearest `divers` @6.3) |
| `s_p3_0052` | 4 | table_header_lost | None | 'Höhe der (Brutto-) Einnahmen bzw. der positiv | label null; amount header 337.1 pt above (outside caption reach); production OCR contains the header lines |
| `s_p4_0029` | 5 | remote_multiline_option_not_attached | None | 'Verfolgung oder ihnen Gleich\xad\ngestellte i | label null; three-line option caption at y372.8-398.6, 57.8-83.6 pt above the box |
| `s_p5_0006` | 6 | INSTRUCTION_MERGED (cluster) | 'Bitte legen Sie den Mietvertrag oder eine Mie | '(Name, Vorname, ggf. Geburtsname, Anschrift)' | product label = merged instruction + caption block; GT = `(Name, Vorname, ggf. Geburtsname, Anschrift)` |
| `s_p5_0019` | 6 | OPTION_GLYPH_PREFIX (cluster) | 'D ausschließlich beruflich oder gewerblich ge | 'ausschließlich beruflich oder gewerblich genu | product label = `D ausschließlich…`; clean text has no `D ` prefix |

## 7. Corrections (exact)

**C1 — inventory, §4 structural evidence**  
Wrong: 'nein' is the caption of p04-chk-038  
Correct: 'nein' is the caption of p04-chk-035 (rect x443.71,y569.98; product source line x452.59,y570.38); p04-chk-038 is x511.30,y611.26  
Impact: documentation only

**C2 — inventory, §4 structural evidence, row membership**  
Wrong: Each borrowed label sits in the same row band (vertical overlap or <=8 pt gap)  
Correct: Only the three divers lines are at 0.0; s_p1_0050 is 20.77 pt below, s_p3_0067 34.68 pt above, s_p1_0051 39.49 pt below, s_p6_0018 110.01 pt above. The correct general statement is 'same column/projection band, often with a larger vertical gap'.  
Impact: documentation only; swap classification unchanged

**C3 — inventory, §5 last paragraph and §6 measured effect**  
Wrong: Two stacked-header ownership cases (s_p1_0003, s_p1_0014) are fixed; 2 stacked-header cases in the 10 guarded fixes  
Correct: Only s_p1_0014 is fixed by the guarded rule; s_p1_0003 has the correct rule caption but guarded_override does not trigger. The 10 fixes = 7 sibling + s_p1_0014 + s_p0_0035 + s_p6_0003.  
Impact: the 10/0 measurement is unaffected; the composition description is corrected

**C4 — inventory, §5 neutral changes**  
Wrong: two remaining guarded changes are page-4/table labels (s_p3_0001, s_p1_0045)  
Correct: s_p3_0001 is page-4 table; s_p1_0045 is a page-2 multiline field with a prose label. Both remain wrong/neutral.  
Impact: documentation only

**C5 — inventory, §2 ocr_glyph_error mechanism**  
Wrong: the 10 glyph cases include a merged 'vereinbart?ja'  
Correct: s_p5_0015 ('vereinbart?ja') is cause merged_question_option; the 10 glyph cases are s_p0_0031, s_p0_0035, s_p1_0011, s_p1_0033, s_p1_0054, s_p1_0056, s_p2_0044, s_p2_0046, s_p5_0005, s_p5_0021.  
Impact: documentation only

**C6 — inventory, §3 unlabeled table_header_lost**  
Wrong: page-4 Euro column header not available to production analysis  
Correct: productionOcr page 4 contains the full header lines; production and control pixels are byte-identical. The three cells are empty because the header is 337-395 pt above and outside caption reach. 'Remote header out of reach' is the accurate cause.  
Impact: cause label/wording; count unchanged

**C7 — cluster, §1 reconciliation**  
Wrong: 44 of the 316 correct claims do not survive the pairing  
Correct: 271 of 316 are field-GT-correct; 45 are not (43 paired non-correct + 2 unpaired); 1 field-GT-correct suggestion (s_p5_0021) is qualification-mismatched. 44 is the total difference 316-272, not a claim count.  
Impact: metric reconciliation only

**C8 — cluster, §7 H1 detail, §8 P1**  
Wrong: 12/12 amount cells become correct; fixed 12 including p04-numb-012  
Correct: 11/12 amount cells: p04-numb-001..011. p04-numb-012 remains wrong under V1 and is fixed only by V4/H3. V1 page-4 total fixed vs product is 12 including p04-chk-037.  
Impact: H1/P1 measured potential corrected from 12 to 11

**C9 — cluster, §7 H2 detail, §8 P2 note**  
Wrong: 8/12 income cells standalone; 8 fixed by H2 alone  
Correct: 7/12 income cells: p04-text-001, -003, -004, -006, -007, -009, -010. The 8th page-4 total fix is p04-chk-037 (baseline). 12/12 with H3 ownership is correct.  
Impact: H2/P2 measured potential corrected from 8 to 7

**C10 — cluster, §7 H3 detail**  
Wrong: fixes the remaining 6 income cells  
Correct: H3 fixes 5 remaining income cells (p04-text-012, -013, -015, -016, -018) plus 1 amount cell (p04-numb-012); 25/25 page-4 needs H1+H2+H3.  
Impact: composition wording only

**C11 — cluster, §7 H3 detail**  
Wrong: Outside page 4 it adds one regression (p07-text-003, IBAN)  
Correct: Gross new product-correct losses are p01-date-002, p01-text-007, p02-mult-004, p02-mult-005 (4); net product-regression count +1 because V4 recovers p02-text-006, p02-text-012, p05-numb-010. p07-text-003 was already wrong in V0/V3 and is not a new H3 regression. The ruled-table-column guard recommendation stands.  
Impact: risk statement corrected; net +1 is right, identity/gross count was wrong

**C12 — cluster, §4 detection prose**  
Wrong: Eleven weak-geometry cells fail the blank-band gate  
Correct: 9 fail the gate; p06-numb-012 (0.552) and p06-numb-014 (0.561) pass the gate but fail IoU>=0.5 (0.456/0.457).  
Impact: prose only; P6 zero-recovery conclusion unchanged

**C13 — cluster, §5 page 8**  
Wrong: small writing fields IoU 0.35/0.36  
Correct: Exact IoU 0.3463/0.3453 (0.35 at two decimals for both).  
Impact: rounding only

**C14 — cluster, §7 H1/H2/H3 cluster-effect column**  
Wrong: page4 +12 amount labels / +8 income labels standalone mix incremental and product-baseline counts  
Correct: The variant-table parentheticals are vs the product baseline (V1 +12 page-4 total including p04-chk-037; V2 +8 including p04-chk-037). The H-row incremental fixes vs the previous variant are 11 (H1) and 7 (H2).  
Impact: label the baseline in the H rows

**C15 — type, §6 D strong gate**  
Wrong: D 6/153 is presented next to current 7/156 without noting the denominator change  
Correct: The 3-field denominator change (156->153) comes from anchored labels leaving the strong set; the 3.92% is arithmetically correct but not directly comparable to the 4.49% current gate.  
Impact: comparability caveat only

**C16 — inventory, §4 sibling table Type column**  
Wrong: Type column is ambiguous  
Correct: It shows the GT type; for s_p6_0018 GT is multiline while the product suggestion is text, and for s_p1_0050 GT is text while the product suggestion is multiline. The ownership facts are unaffected.  
Impact: documentation only

**C17 — cluster, §1 official metrics**  
Wrong: Ambiguous label claims = 4 without definition  
Correct: Peripheral benchmark metric; not defined in the report and not re-derived here. It does not affect any classification claim.  
Impact: none

## 8. Reproduction

```sh
# official scorer (exit 1, 371/359/316/43/0)
~/flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run reports/t403/run-20261206-main-e2e-501/wohngeld-run.json \
  --pdf reports/t403/run-20261206-main-e2e-501/Wohngeldantrag.pdf \
  --checkbox-gt reports/t403/run-20261206-main-e2e-501/checkbox-gt.json \
  --output /tmp/audit-qualification.json

# inventory lab (12 changed / 10 fixes / 0 losses / 272->282)
python3 tools/research/recognition_optimizer/tools/label_inventory_lab.py \
  --run <run> --gt <gt> --pdf <pdf> --out <out>

# cluster variants (V0..V6) and detection
runtime/venv311-fex09c/bin/python reports/fex-de/2026-12-07-cluster-page68-lab.py <run> <gt> <pdf> <out>
runtime/venv311-fex09c/bin/python reports/fex-de/2026-12-07-cluster-page68-detect.py <run> <gt> <pdf> <out> <raster_dir>

# type rules (285/352/356/358; strong 7/6/10/6; additions 48)
python3 reports/fex-de/2026-12-07-fex-de-type-errors.py --run <run> --gt <gt> --out <out>

# independent audit of this report
python3 reports/fex-de/2026-12-07-fex-de-classvalidator-audit.py \
  --run <run> --gt <gt> \
  --inventory <inventory.json> --cluster <cluster.json> --type <type.json> \
  --out <audit.json>
```

Audit output: `matched=365, labelCorrect=272, labelWrong=93, typeCorrect=285, allChecksPass=true` (10/10 structural checks).

## 9. Assumptions

* The PDF text layer is the same `pdftotext -bbox-layout` output used by the audited reports.
* The one-to-one matcher uses the official tie order: IoU descending, then GT index, then prediction index.
* The guarded-rule measurement is a lab projection; no product code is changed or activated.
* `ambiguousClaims = 4` is a peripheral official benchmark metric and was not re-derived (C17).

