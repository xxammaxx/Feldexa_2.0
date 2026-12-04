# FEX-DE GT audit — Wohngeld corpus GT 1.1.0

**Task:** REC-OPT-GT-AUDIT · **Status:** read-only audit, no GT/product/threshold edits

## Inputs

| Role | Path | Identity |
| --- | --- | --- |
| Corpus run | `reports/fex-de/corpus/2026-12-04-smoke-2forms-r2/forms/wohngeld-bayern-mietzuschuss.json` | 333 suggestions, EMULATOR |
| Ground truth | `worktrees/fex-de-corpus-gt/specs/001-scanned-form-workflow/reports/artifacts/2026-12-04-fex-de-gt/wohngeld/wohngeld-bayern-mietzuschuss.json` | GT JSON sha256 `cf8ca6b307a8...`, schema 1.1.0 |
| Corpus edition | `corpus/fex-de/wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf` | sha256 `35a760c0c3b4...`, 8 pages, 387 widgets |
| Diagnostics | `reports/recognition-optimizer/diagnostics/report.json` | re-ran CLI, byte-identical (397 findings) |
| T403 print fixture | `reports/t403/run-20261204-label-words-r2/Wohngeldantrag.pdf` | sha256 `57f4f3f98671...`, 8 pages, 0 widgets |

Method: re-read the PDF text layer (`pdftotext -bbox-layout`), PDF widget/vector geometry (`qpdf`, `mutool`, `pdf_vector_boxes.py`), the GT JSON and the run predictions. Re-ran the diagnostics CLI in the shared venv and reproduced `report.json` exactly. Every one of the 42 `gt_reference_defect` findings was then checked against the printed form, not accepted from its class name.

## Executive summary

- The diagnostics reports **42 `gt_reference_defect`**: 30 `alternate_candidate`, 5 `no_reference_label`, 7 `unverified_reference`.
- Independent recomputation: **8 real GT defects**, **2 GT-incomplete + product-error**, **25 product label errors**, **7 diagnostics artifacts**, **0 edition mismatches**.
- So **34 of 42 (81%)** are not resolved by a GT value correction alone: 7 are pure status artifacts, 25 are product label/type errors, and 2 have an incomplete GT label plus a wrong product claim.
- The four Wohngeld numbers are four different measurements. Only corpus field_metrics `0.4907` and the product-labelText baseline `0.4907` are the same measurement. T403 `0.640138` is not comparable to any corpus number.

## 1. The 42 reported findings

### Reported rule vs independent result

| Reported rule | Count | Real GT defect | GT incomplete + product error | Product label error | Diagnostics artifact |
| --- | ---: | ---: | ---: | ---: | ---: |
| `alternate_candidate` | 30 | 7 | 2 | 21 | 0 |
| `no_reference_label` | 5 | 1 | 0 | 4 | 0 |
| `unverified_reference` | 7 | 0 | 0 | 0 | 7 |
| **Total** | **42** | **8** | **2** | **25** | **7** |

### All 42 fields

| GT id | Page | Rule | GT label | Prediction label | Independent class | Reason / evidence |
| --- | ---: | --- | --- | --- | --- | --- |
| `p01-check-008` | 1 | `alternate_candidate` | weiblich | männlich | **real_gt_defect** | GT repeats 'weiblich'; printed box is 'männlich' (systematic in 6 Geschlecht groups). |
| `p01-check-017` | 1 | `alternate_candidate` | ja | bewilligt oder beantragt? | **product_label_error** | Prediction claims the question tail, not the 'ja' option caption. |
| `p01-radio-007` | 1 | `alternate_candidate` | getrennt lebend | nichteheliche Lebensgemeinschaft | **real_gt_defect** | GT repeats 'getrennt lebend'; printed box is 'nichteheliche Lebensgemeinschaft'. |
| `p02-check-028` | 2 | `alternate_candidate` | ja • | bewilligt oder beantragt? | **product_label_error** | Prediction claims the question tail, not the 'ja •' option caption. |
| `p02-text-001` | 2 | `alternate_candidate` | Geburtsdatum,⏎Geburtsort | Geburtsort | **product_label_error** | Prediction 'Geburtsort' on the date sub-field; date/place labels are swapped. |
| `p02-text-002` | 2 | `alternate_candidate` | Name, Vorname,⏎ggf. Geburtsname | ggf. Geburtsname | **product_label_error** | Prediction is only the second line 'ggf. Geburtsname'; GT label is the full header. |
| `p02-text-003` | 2 | `alternate_candidate` | Staatsange­⏎hörigkeit | hörigkeit | **product_label_error** | Prediction is only the fragment 'hörigkeit'; GT label is the full header. |
| `p02-text-004` | 2 | `alternate_candidate` | Verhältnis zur⏎antragstellen­⏎den Person | den Person | **product_label_error** | Prediction is only the last line 'den Person'; GT label is the full header. |
| `p02-text-007` | 2 | `alternate_candidate` | Geburtsdatum,⏎Geburtsort | Geburtsdatum, | **product_label_error** | Prediction 'Geburtsdatum,' on the place sub-field; date/place labels are swapped. |
| `p02-text-009` | 2 | `alternate_candidate` | Geburtsdatum,⏎Geburtsort | Geburtsdatum, | **product_label_error** | Prediction 'Geburtsdatum,' on the place sub-field; labels are swapped. |
| `p02-text-013` | 2 | `alternate_candidate` | (z. B. ledig, verheiratet) | Familienstand | **real_gt_defect** | GT kept only the example line; the field's header is 'Familienstand'. |
| `p02-text-014` | 2 | `alternate_candidate` | Geburtsdatum,⏎Geburtsort | Geburtsdatum, | **product_label_error** | Prediction 'Geburtsdatum,' on the place sub-field; labels are swapped. |
| `p02-text-017` | 2 | `alternate_candidate` | Verhältnis zur⏎antragstellen­⏎den Person | Verhältnis zur | **product_label_error** | Prediction is only the first line 'Verhältnis zur'; GT label is the full header. |
| `p02-text-018` | 2 | `alternate_candidate` | Derzeit ausgeübte⏎Tätigkeit | Derzeit ausgeübte | **product_label_error** | Prediction is only the first line 'Derzeit ausgeübte'; GT label is the full header. |
| `p02-text-019` | 2 | `alternate_candidate` | Geschlecht | Familienstand | **real_gt_defect** | GT used the 'Geschlecht' sub-header; the free-text field belongs to 'Familienstand'. |
| `p02-text-020` | 2 | `alternate_candidate` | Geburtsdatum,⏎Geburtsort | Geburtsdatum, | **product_label_error** | Prediction 'Geburtsdatum,' on the place sub-field; labels are swapped. |
| `p02-text-021` | 2 | `alternate_candidate` | Geburtsdatum,⏎Geburtsort | Geburtsdatum, | **product_label_error** | Prediction 'Geburtsdatum,' on the place sub-field; labels are swapped. |
| `p02-text-022` | 2 | `alternate_candidate` | Geschlecht | Familienstand | **real_gt_defect** | GT used the 'Geschlecht' sub-header; the free-text field belongs to 'Familienstand'. |
| `p02-text-023` | 2 | `alternate_candidate` | Geburtsdatum,⏎Geburtsort | Geburtsdatum, | **product_label_error** | Prediction 'Geburtsdatum,' on the place sub-field; labels are swapped. |
| `p02-text-026` | 2 | `alternate_candidate` | Verhältnis zur⏎antragstellen­⏎den Person | Verhältnis zur | **product_label_error** | Prediction is only the first line 'Verhältnis zur'; GT label is the full header. |
| `p02-text-027` | 2 | `alternate_candidate` | Derzeit ausgeübte⏎Tätigkeit | Derzeit ausgeübte | **product_label_error** | Prediction is only the first line 'Derzeit ausgeübte'; GT label is the full header. |
| `p02-text-029` | 2 | `alternate_candidate` | Verhältnis zur⏎antragstellen­⏎den Person | Verhältnis zur | **product_label_error** | Prediction is only the first line 'Verhältnis zur'; GT label is the full header. |
| `p02-text-032` | 2 | `alternate_candidate` | Staatsange­ | Staatsange- hörigkeit | **real_gt_defect** | GT stored only the first fragment 'Staatsange-'; printed header is 'Staatsange- + hörigkeit'. |
| `p02-text-034` | 2 | `alternate_candidate` | Geschlecht | Familienstand | **real_gt_defect** | GT used the 'Geschlecht' sub-header; the free-text field belongs to 'Familienstand'. |
| `p03-check-017` | 3 | `no_reference_label` | — | Asylbewerberleistung | **real_gt_defect** | GT label is missing; printed line 'Asylbewerberleistung' is 9 pt from the widget. |
| `p04-text-022` | 4 | `no_reference_label` | — | betreuungskosten ggf. bitte auf geson- | **product_label_error** | Prediction copies a distant unrelated line; GT has no label for this shared-column cell. |
| `p04-text-024` | 4 | `no_reference_label` | — | Haben Sie oder ein anderes Haushaltsmitglied innerhalb der letzten zwölf Monate eine | **product_label_error** | Prediction copies a distant section line; GT has no label for this shared-column cell. |
| `p04-text-026` | 4 | `no_reference_label` | — | Haushaltsmitglied | **product_label_error** | Prediction copies a far left-cell caption; GT has no label for this shared-column cell. |
| `p04-text-029` | 4 | `no_reference_label` | — | Haben Sie oder ein anderes Haushaltsmitglied innerhalb der letzten zwölf Monate eine | **product_label_error** | Prediction copies a distant section line; GT has no label for this shared-column cell. |
| `p05-check-013` | 5 | `alternate_candidate` | Verfolgung oder ihnen Gleich­⏎gestellte im Sinne des Bundes­⏎entschädigungsgesetzes | entschädigungsgesetzes | **gt_incomplete_and_product_error** | GT drops the first option line 'Opfer nationalsozialistischer'; prediction is only the last-line fragment. |
| `p05-text-011` | 5 | `alternate_candidate` | behinderung⏎(Grad der⏎Behinderung) | Behinderung) | **gt_incomplete_and_product_error** | GT drops the first header line 'Schwer-'; prediction is only the last-line fragment 'Behinderung)'. |
| `p05-text-015` | 5 | `alternate_candidate` | Pflege­⏎grad | grad | **product_label_error** | Prediction is only the line fragment 'grad'; GT label 'Pflege- + grad' is correct. |
| `p05-text-024` | 5 | `alternate_candidate` | Wenn ja, wer?⏎(Name, Vorname) | (Name, Vorname) | **product_label_error** | Prediction is only the second line '(Name, Vorname)'; GT label is the full header. |
| `p05-text-025` | 5 | `alternate_candidate` | Verwandt­⏎schaftsverhältnis | schaftsverhältnis | **product_label_error** | Prediction is only the line fragment 'schaftsverhältnis'; GT label is correct. |
| `p05-text-027` | 5 | `alternate_candidate` | Wenn ja, wer?⏎(Name, Vorname) | (Name, Vorname) | **product_label_error** | Prediction is only the second line '(Name, Vorname)'; GT label is the full header. |
| `p06-text-009` | 6 | `unverified_reference` | — | — | **diagnostics_artifact** | GT widget is a real printed box; verification=unverified is a status, not a defect; product made no prediction. GT label is also missing (Tier 2). |
| `p06-text-012` | 6 | `unverified_reference` | — | — | **diagnostics_artifact** | GT widget is a real printed box; verification=unverified is a status, not a defect; product made no prediction. |
| `p06-text-013` | 6 | `unverified_reference` | — | — | **diagnostics_artifact** | GT widget is a real printed box; verification=unverified is a status, not a defect; product made no prediction. |
| `p06-text-014` | 6 | `unverified_reference` | — | — | **diagnostics_artifact** | GT widget is a real printed box; verification=unverified is a status, not a defect; product made no prediction. |
| `p06-text-016` | 6 | `unverified_reference` | — | — | **diagnostics_artifact** | GT widget is a real printed box; verification=unverified is a status, not a defect; product made no prediction. |
| `p06-text-017` | 6 | `unverified_reference` | — | — | **diagnostics_artifact** | GT widget is a real printed box; verification=unverified is a status, not a defect; product made no prediction. |
| `p06-text-018` | 6 | `unverified_reference` | — | — | **diagnostics_artifact** | GT widget is a real printed box; verification=unverified is a status, not a defect; product made no prediction. |

### What the independent classes mean

- **Real GT defect (8):** GT value is provably wrong and the prediction is a valid correct value. These are `p01-check-008`, `p01-radio-007`, `p02-text-013`, `p02-text-019`, `p02-text-022`, `p02-text-034`, `p02-text-032`, `p03-check-017`.
- **GT incomplete + product error (2):** `p05-text-011` and `p05-check-013`. GT dropped the first line of the printed header/option, but the prediction is only a later-line fragment. Correcting GT alone would not make the pair match.
- **Product label error (25):** the prediction is a wrong option, a swapped Geburtsdatum/Geburtsort sub-field, a distant caption, or a strict substring of the correct multi-line label. Four of these (`p04-text-022/024/026/029`) sit on GT cells whose label is intentionally absent.
- **Diagnostics artifact (7):** `p06-text-009/012/013/014/016/017/018`. Each GT widget is a real printed input box; `verification=unverified` only says the extractor had no label/vector confirmation. Product made no prediction. A verification status is not a wrong reference value. For `p06-text-009` the GT label is also missing (Tier 2), so the class is a diagnostic rule artifact while the label-completeness gap is a separate finding.
- **No edition mismatch among the 42.** The T403 print edition is excluded from the corpus run and is not involved in any of these findings.
- 15 of the 42 also carry a secondary `wrong_type` class (product proposed `date`/`multiline` where GT says `text`); none carries `field_geometry`. The primary cause is label extraction/assignment, not box geometry.

## 2. Measurement reconciliation

### The measured values

| Measurement | Value | Numerator / denominator | Edition | Candidate set | Observation / scorer | Comparable to |
| --- | ---: | ---: | --- | --- | --- | --- |
| t403_label_accuracy | 0.640138 | 185/289 | T403 print fixture 57f4f3... | all labeled suggestions (289) | T403 raster run + PDF text layer; wohngeld_qualification.dart: nearest same-page text line within 140 pt, case/umlaut fold plus substring containment | only to the T403 baseline |
| t403_coverage | 0.857567 | 289/337 | T403 print fixture | all suggestions | T403 run; labeled / suggestions | T403 only |
| t403_exact_only_independent | 0.574 | 166/289 | T403 print fixture | labeled suggestions | independent re-read of PDF text layer; folded exact equality to nearest line (no substring/adjacent-line tolerance) | sensitivity check only; not the official metric |
| corpus_label_accuracy | 0.4907 | 106/216 | corpus AcroForm 35a760... | 224 IoU-matched GT/prediction pairs; 216 with a GT label | corpus run predictions (emulator OCR); field_metrics.dart normalized label equality; missing prediction label counts wrong | equal to assignment production-labelText baseline; same denominator as assignment production-field 0.6528 |
| corpus_exact_match | 0.4667 | 98/210 | corpus AcroForm | matched pairs with both labels (210) | corpus run; field_metrics exact whitespace equality | corpus only |
| corpus_normalized_match | 0.5048 | 106/210 | corpus AcroForm | matched pairs with both labels (210) | corpus run; field_metrics normalized equality | corpus only |
| corpus_fully_correct | 0.2442 | 94/385 | corpus AcroForm | all 385 GT fields | corpus run; field_metrics: detected at IoU>=0.5, exact type (radio scored as checkbox), non-empty matching label | corpus only; not comparable to 106/216 label accuracy |
| assignment_gt_label_accuracy | 0.7568 | 280/370 | corpus AcroForm | 385 GT boxes; 370 with truth labels | PDF text layer observations (730); Python global assignment; canonical_text equality | not directly comparable to 106/216 (different field set/source); same solver as production-field 0.6528 |
| assignment_gt_candidate_aware | 0.8054 | 298/370 | corpus AcroForm | 370 truth-labelled GT fields; candidate labels from GT spans | PDF text layer; Python assignment; any extracted candidate counts | GT-field subset only |
| assignment_gt_text_confirmed | 0.9119 | 238/261 | corpus AcroForm | 261 text-confirmed GT fields | PDF text layer; Python assignment; canonical_text equality | within text-confirmed stratum only |
| assignment_production_field | 0.6528 | 141/216 | corpus AcroForm | 224 production boxes matched to GT; 216 with truth | PDF text layer; Python global assignment on production boxes; canonical_text equality | same field set and denominator as corpus label accuracy 0.4907; measures assignment method, not product labelText |
| assignment_production_candidate_aware | 0.6898 | 149/216 | corpus AcroForm | 216 matched truth fields | PDF text layer; Python assignment; candidate-aware | same subset only |
| assignment_production_text_confirmed | 0.877 | 107/122 | corpus AcroForm | 122 matched text-confirmed fields | PDF text layer; Python assignment | within matched text-confirmed subset only |
| product_labeltext_baseline | 0.4907 | 106/216 | corpus AcroForm | 224 matched boxes; 216 with truth | product OCR labelText; same assignment metric function; canonical_text equality | identical to field_metrics label accuracy |
| product_labeltext_candidate_aware | 0.588 | 127/216 | corpus AcroForm | 216 matched truth fields | product OCR labelText; candidate-aware | same subset only |
| product_labeltext_fuzzy | 0.5556 | 120/216 | corpus AcroForm | 216 matched truth fields | product OCR labelText; RapidFuzz ratio >=92 | same subset only |

### Explanation

- T403 0.640138 is 185/289 labelled suggestions, scored by proximity to a PDF text line on the print fixture, with substring containment. It is not GT-field label equality. An independent exact-equality re-read gives about 166/289 (0.574), so the official number is inflated by substring and adjacent-line matches.
- Corpus 0.4907 is 106/216 matched pairs with a GT label, scored against GT label equality. The same matched pairs give 98/210 exact and 106/210 normalized when both labels are present; the 216 denominator counts six GT-labelled pairs whose prediction has no label as wrong.
- Python assignment GT-field 0.7568 is 280/370 truth-labelled GT boxes with PDF text layer observations. It is an upper-bound-style assignment test on GT boxes and has a different field universe from 106/216.
- Python assignment production-field 0.6528 is 141/216: the Python solver on production boxes restricted to the 224 GT-matched pairs. It is not the product labelText accuracy. The product labelText on the same 216 fields is 0.4907, identical to field_metrics.
- Therefore 0.640138, 0.4907, 0.7568 and 0.6528 are four different measurements. Only 0.4907 (field_metrics) and 0.4907 (product labelText baseline) are the same measurement. 0.6528 and 0.4907 share a denominator but differ in label source. 0.7568 and 0.6528 share a solver but differ in field set. 0.640138 shares nothing with the corpus numbers.

### Comparability matrix

| Pair | Comparable? | Why |
| --- | --- | --- |
| T403 0.640138 vs corpus 0.4907 | **No** | Different document edition, different candidate set (all labeled suggestions vs matched GT pairs), different scorer (text-line proximity vs GT-label equality). |
| corpus 0.4907 vs product-labelText 0.4907 | **Yes, identical** | Same 224 matched pairs, same 216 label denominator, same field_metrics/assignment canonical comparison. |
| production-field 0.6528 vs product 0.4907 | **Yes, same field set** | Same 224 boxes / 216 truth labels; label source differs: Python solver on PDF text layer vs product OCR labelText. |
| GT-field 0.7568 vs production-field 0.6528 | **No** | Different field universe: 385 GT boxes / 370 truth vs 224 matched boxes / 216 truth. Same solver, different boxes and denominator. |
| fully-correct 94/385 vs label accuracy 106/216 | **No** | Fully correct requires detection + exact type + label over all GT fields; label accuracy is only matched, label-bearing pairs. |
| text-confirmed 238/261 vs 107/122 | **Same stratum, not same denominator** | Both text-confirmed only, but GT-field vs production-matched field sets. |

**One-line answer:** T403 `0.640138` is a print-edition text-proximity score; corpus `0.4907` is GT-label equality on 216 matched pairs; `0.7568` is the Python solver on 370 GT boxes; `0.6528` is the same solver on 216 production boxes. Only the two `0.4907` values are the same thing.

## 3. Document identity and layout

### Identity

| Property | Corpus AcroForm edition | T403 print fixture |
| --- | --- | --- |
| SHA-256 | `35a760c0c3b4a6ab...6970cfb2` | `57f4f3f98671a3c6...c21463` |
| Size | 770414 bytes | 525339 bytes |
| Pages / page size / rotation | 8 / 595.32 × 841.92 pt / 0 | 8 / 595.32 × 841.92 pt / 0 |
| Media box / crop box | (0,0,595.32,841.92) / same | (0,0,595.32,841.92) / same |
| AcroForm field layer | 387 widgets: 385 scored fields + 2 pushbuttons | `/Fields []` — no interactive widgets |
| JavaScript | yes | no |
| Subject | Mietzuschuss | Mietzuschuss - nur zum Ausdrucken |
| Creation / modification | 2015-11-26 / 2022-12-20 | 2018-04-13 / 2022-12-05 |
| Encryption | AES; print yes, copy no, change no | AES; print yes, copy no, change no |

Coordinate system: both run files and GT use page-display PDF points, top-left origin. The application rasterizes pages for OCR (150 dpi in the smoke/preprocess runs), but suggestion rectangles are normalized back to PDF points before output; there are no raster-pixel coordinates in the run or GT files.

### Layout comparison

- Same page grid: 8 pages, A4, rotation 0, identical crop/media boxes.
- Text layer: 3113 corpus words vs 3111 T403 words; 3055 matched by text; **80.3% at identical coordinates (≤1 pt), 94.6% within 2 pt**, 2.7% displaced more than 5 pt.
- Real displacements: page 1 `Familienstand` options shifted 6–30 pt; page 3 rows shifted 6–15 pt; a few lines re-wrapped or absent.
- Checkbox squares: 165/202 identical, 26/202 displaced more than 1 pt, max 28.4 pt.
- **Verdict:** the editions share the printed page grid and most text coordinates, but they do **not** share the interactive field layout (387 widgets vs 0) and some option positions differ. GT or predictions from one edition must never be scored against the other.
- The parent brief's statement “they do not share a layout” is correct for the field layout; for the printed page layout they are largely the same official template. This distinction matters because text-proximity scores can look transferable while field-level GT is not.

## 4. GT completeness and independence

| Check | Result |
| --- | --- |
| Source independence | GT extractor uses qpdf/mutool/pdfinfo only (AcroForm widgets + structured text + vector trace). No product output, no network. |
| Source binding | Source PDF sha256 `35a760...`; GT file sha256 `cf8ca6b307a8...`; schema/extractor 1.1.0. |
| Native widgets | 387 widgets; 385 fields + 2 pushbuttons excluded; hidden 0, out-of-page 0, zero-size 0, screen-only 0, calculation-helper 0. |
| Visible option controls | 202 printed vector squares map 1:1 to the 202 checkbox/radio widgets (188+14), max centre distance 1.11 pt. No visible option square is missing from GT. |
| Widget vs printed square | 20 page-2 checkbox widget rects are larger than the printed square (IoU 0.45, containment 1.0). This is annotation padding, not a missing field. |
| Radio/checkbox mapping | 14 radio widgets in 2 groups: Familienstand (7) and Tätigkeit (7). One Familienstand widget is mislabelled (`p01-radio-007`). |
| Multi-widget groups | 65 field names cover 156 widgets; GT scores each widget separately. No group-level label is evaluated as a unit. |
| Label metadata | labelRequired 385; labelAssigned 370; text-confirmed 261, ambiguous 109, none 15; verification: widget+text 156, widget+vector 215, unverified 14. |
| Missing labels | 15 fields have `label=null`; 14 fields have `verification=unverified`. Under the declared policy (`none` instead of guessing) these are limitations, not automatically defects. |
| Holdout sealing | Development 2 forms, validation 2 (Wohngeld is validation), holdout 2 sealed (`auslaender-aa-nationales-visum`, `kindergeld-kg1-antrag`). No holdout data was used. |

**Completeness verdict:** geometry coverage of visible option controls is complete. Label completeness is not complete: 15 missing labels, 14 unverified fields, 109 ambiguous labels, plus the systematic label errors listed below.

## 5. Objectively proven corrections (change list)

File for every row: `wohngeld/wohngeld-bayern-mietzuschuss.json` (GT schema 1.1.0). No GT file was edited.

### Tier 1 — 15 rows: 14 apply (provably wrong or missing value), 1 propose (inferential)

| Field id | Old | New | Status | Evidence |
| --- | --- | --- | --- | --- |
| `p01-check-008` | weiblich | männlich | apply | Printed Geschlecht1, page 1: left option weiblich (x≈261/460), right option männlich (x≈292/497); GT repeats weiblich for both. |
| `p02-check-001` | weiblich | männlich | apply | Printed Geschlecht4-1, page 2: left option weiblich (x≈261/460), right option männlich (x≈292/497); GT repeats weiblich for both. |
| `p02-check-006` | weiblich | männlich | apply | Printed Geschlecht4-2, page 2: left option weiblich (x≈261/460), right option männlich (x≈292/497); GT repeats weiblich for both. |
| `p02-check-010` | weiblich | männlich | apply | Printed Geschlecht4-3, page 2: left option weiblich (x≈261/460), right option männlich (x≈292/497); GT repeats weiblich for both. |
| `p02-check-014` | weiblich | männlich | apply | Printed Geschlecht4-4, page 2: left option weiblich (x≈261/460), right option männlich (x≈292/497); GT repeats weiblich for both. |
| `p02-check-018` | weiblich | männlich | apply | Printed Geschlecht4-5, page 2: left option weiblich (x≈261/460), right option männlich (x≈292/497); GT repeats weiblich for both. |
| `p01-radio-007` | getrennt lebend | nichteheliche Lebensgemeinschaft | apply | Printed Familienstand second-row right option at (343.1,492.3) is nichteheliche Lebensgemeinschaft; GT duplicates the first-row getrennt lebend option at (296.1,475.8). |
| `p02-text-006` | Geschlecht | Familienstand | propose | Inferential, not one of the 42 findings: the printed Familienstand column header sits at (260.3,67.7) with the example line at (260.3,76.5), and Geschlecht at (260.3,91.1) is the checkbox sub-header; no adjacent caption on this field alone proves the assignment. |
| `p02-text-013` | (z. B. ledig, verheiratet) | Familienstand | apply | Printed column header: Familienstand at (260.3,67.7) plus (z. B. ledig, verheiratet) at (260.3,76.5). Geschlecht at (260.3,91.1) is the checkbox sub-header below, not the free-text field. |
| `p02-text-019` | Geschlecht | Familienstand | apply | Printed column header: Familienstand at (260.3,67.7) plus (z. B. ledig, verheiratet) at (260.3,76.5). Geschlecht at (260.3,91.1) is the checkbox sub-header below, not the free-text field. |
| `p02-text-022` | Geschlecht | Familienstand | apply | Printed column header: Familienstand at (260.3,67.7) plus (z. B. ledig, verheiratet) at (260.3,76.5). Geschlecht at (260.3,91.1) is the checkbox sub-header below, not the free-text field. |
| `p02-text-034` | Geschlecht | Familienstand | apply | Printed column header: Familienstand at (260.3,67.7) plus (z. B. ledig, verheiratet) at (260.3,76.5). Geschlecht at (260.3,91.1) is the checkbox sub-header below, not the free-text field. |
| `p02-text-010` | Staatsange- | Staatsange-⏎hörigkeit | apply | Printed header spans Staatsange- at (346.4,67.7) and hörigkeit at (352.9,76.8); GT stored only the first fragment. |
| `p02-text-032` | Staatsange- | Staatsange-⏎hörigkeit | apply | Printed header spans Staatsange- at (346.4,67.7) and hörigkeit at (352.9,76.8); GT stored only the first fragment. |
| `p03-check-017` | — | Asylbewerberleistung | apply | Text-layer line Asylbewerberleistung at (461.1,259.8) lies 9 pt right of the widget rect (444.4,258.8); GT label is missing. |

### Tier 2 — propose: missing label with a visible shared/row caption (14 rows)

| Field id | Old | New | Status | Evidence |
| --- | --- | --- | --- | --- |
| `p04-text-022` | — | Höhe der (Brutto-) Einnahmen bzw. der positiven Einkünfte | propose-policy | Visible shared column header on page 4 (Einnahmen table); no adjacent per-row caption. GT policy currently leaves label none instead of guessing. |
| `p04-text-024` | — | Art der Einnahmen, z. B. Gehalt/Lohn, Renten, Arbeitslosengeld, Kindergeld, Zinsen, Unterhalt | propose-policy | Visible shared column header on page 4 (Einnahmen table); no adjacent per-row caption. GT policy currently leaves label none instead of guessing. |
| `p04-text-025` | — | Höhe der (Brutto-) Einnahmen bzw. der positiven Einkünfte | propose-policy | Visible shared column header on page 4 (Einnahmen table); no adjacent per-row caption. GT policy currently leaves label none instead of guessing. |
| `p04-text-026` | — | Art der Einnahmen, z. B. Gehalt/Lohn, Renten, Arbeitslosengeld, Kindergeld, Zinsen, Unterhalt | propose-policy | Visible shared column header on page 4 (Einnahmen table); no adjacent per-row caption. GT policy currently leaves label none instead of guessing. |
| `p04-text-027` | — | Höhe der (Brutto-) Einnahmen bzw. der positiven Einkünfte | propose-policy | Visible shared column header on page 4 (Einnahmen table); no adjacent per-row caption. GT policy currently leaves label none instead of guessing. |
| `p04-text-029` | — | Art der Einnahmen, z. B. Gehalt/Lohn, Renten, Arbeitslosengeld, Kindergeld, Zinsen, Unterhalt | propose-policy | Visible shared column header on page 4 (Einnahmen table); no adjacent per-row caption. GT policy currently leaves label none instead of guessing. |
| `p04-text-030` | — | Höhe der (Brutto-) Einnahmen bzw. der positiven Einkünfte | propose-policy | Visible shared column header on page 4 (Einnahmen table); no adjacent per-row caption. GT policy currently leaves label none instead of guessing. |
| `p06-text-009` | — | sonstige Kosten (z. B. Servicepauschale) | apply | Diagnostic rule artifact; GT label is also missing. Visible row caption at x=75 on page 6, same row as the empty input cell. |
| `p06-text-012` | — | ausschließlich beruflich oder gewerblich genutzt | apply | Visible row caption at x=75 on page 6, same row as the empty input cell; GT label is missing. |
| `p06-text-013` | — | anderen Personen entgeltlich (bitte Untermietvertrag vorlegen) oder unentgeltlich überlassen | apply | Visible row caption at x=75 on page 6, same row as the empty input cell; GT label is missing. |
| `p06-text-014` | — | von anderen Personen entgeltlich (bitte Vertrag vorlegen) oder unentgeltlich mitbewohnt | apply | Visible row caption at x=75 on page 6, same row as the empty input cell; GT label is missing. |
| `p06-text-016` | — | Kosten für Heizung und Warmwasser | apply | Visible row caption at x=75 on page 6, same row as the empty input cell; GT label is missing. |
| `p06-text-017` | — | Kosten für Haushaltsenergie (Strom-/Gasverbrauch für Haushaltsgeräte/Beleuchtung) | apply | Visible row caption at x=75 on page 6, same row as the empty input cell; GT label is missing. |
| `p06-text-018` | — | Garage/Stellplatz/Carport | apply | Visible row caption at x=75 on page 6, same row as the empty input cell; GT label is missing. |

### Tier 3 — completeness: truncated label, not required by the finding (4 rows)

| Field id | Old | New | Status | Evidence |
| --- | --- | --- | --- | --- |
| `p05-text-011` | behinderung⏎(Grad der⏎Behinderung) | Schwer-⏎behinderung⏎(Grad der⏎Behinderung) | apply | Printed header starts with Schwer-; GT dropped the first line. Product claim Behinderung) is only the last line, so this is also a product fragment error. |
| `p05-check-013` | Verfolgung oder ihnen Gleich-⏎gestellte im Sinne des Bundes-⏎entschädigungsgesetzes | Opfer nationalsozialistischer⏎Verfolgung oder ihnen Gleich-⏎gestellte im Sinne des Bundes-⏎entschädigungsgesetzes | apply | Printed option starts with Opfer nationalsozialistischer; GT dropped the first line. Product claim is only the last line. |
| `p02-text-028` | Geburtsdatum, | Geburtsort | apply | Printed second header line 'Geburtsort' labels the place sub-field; GT stored only the first line 'Geburtsdatum,'. |
| `p02-text-035` | Geburtsdatum, | Geburtsort | apply | Printed second header line 'Geburtsort' labels the place sub-field; GT stored only the first line 'Geburtsdatum,'. |

### Diagnostics rule corrections (not GT edits)

- Do not emit gt_reference_defect for verification=unverified alone; use a status field such as reference_unverified.
- Do not emit gt_reference_defect for label=null alone; emit reference_label_missing and only upgrade to a defect when a visible caption is confirmed.
- For labelAmbiguous fields, accept alternate_candidate only if the prediction is a complete canonical candidate and not a strict substring/fragment of the GT label; fragments are product label errors.
- Keep gt_reference_defect for cases where the GT value is provably wrong and the prediction is a valid correct value (the 8 real cases here).
- Report a separate product label extraction class for first/last-line fragments of multi-line labels; those account for 14 of the 42 findings.

### Illustrative effect of the Tier-1 corrections

No GT was edited. If the 15 Tier-1 rows were applied (14 apply + 1 proposed `p02-text-006`), field_metrics semantics would move from **106/216 (0.4907)** to **114/217 (0.5253)** label accuracy and from **94/385** to **102/385** fully correct. This is not a target and not a reason to edit GT: adding missing labels to the 15 unlabelled fields increases the denominator and can lower measured rates.

## 6. Verdict and next actions

- **Do not apply a bulk `gt_reference_defect` change.** The class is unreliable: 7/42 are pure status artifacts, 25/42 are product label errors, 2/42 are GT-incomplete with a wrong product claim.
- **Apply the 8 real GT corrections and the 6 additional provable same-root-cause corrections** (`p02-check-001/006/010/014/018`, `p02-text-010`); **propose** `p02-text-006` separately because its column-header reassignment is inferential. That is 8 + 6 apply + 1 propose = 15 Tier-1 rows.
- **Fix the diagnostics class first**; otherwise every future run will re-report the same 34 non-defects.
- **Keep editions separate.** T403 `0.640138` may be quoted only as the frozen print-fixture baseline. Corpus scores use only `35a760...` and GT `cf8ca6b307a8...`.
- **If a single corpus number is needed**, quote `field_metrics` label accuracy `106/216 = 0.4907` and fully correct `94/385 = 0.2442`; quote the Python assignment numbers only with their field-set definitions (370 GT boxes vs 216 production boxes).

## Limits

- The audit did not modify GT, product code or thresholds.
- T403 print fixture and corpus AcroForm edition are different documents; no cross-edition score is valid.
- The text-layer line grouping differs slightly between tools, so exact-only T403 count is approximate (166/289) while the official 185/289 uses the scorer's own text extraction.
- Tier-2 missing labels for the Einnahmen table use shared column headers; they are objectively visible but require the GT policy decision to replace label=none.
