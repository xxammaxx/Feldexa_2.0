# T403 label inventory and general sibling-ownership lab (2026-12-07)

| Field | Value |
|---|---|
| Task | `inventory-sibling` |
| Baseline | `main` `3a8b4a0` |
| Run | `reports/t403/run-20261206-main-e2e-501/wohngeld-run.json` |
| Ground truth | `reports/t403/lab-fex-de-textmissing/field-gt-v3.json` (`t403-wohngeld-print-v3-full`, 388 fields) |
| Evidence | `reports/fex-de/2026-12-07-t403-label-inventory.json`, `tools/research/recognition_optimizer/tools/label_inventory_lab.py` |
| Product code | none changed |

This report is evidence only. The scorer, the ground truth, and the product pipeline are unchanged.
All counts were recomputed from the run and GT, not taken from prior estimates.

## 1. Reproduction

### Official qualification label metric (the 88.02 % number)

```bash
~/flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run <run.json> --pdf <Wohngeldantrag.pdf> --checkbox-gt <checkbox-gt.json>
```

Result: **371 suggestions, 359 labeled, 316 matched, 43 mismatched, 0 without source,
accuracy 316/359 = 0.880223, verdict FAIL**. Mismatches by page: 1:5, 2:15, 3:3,
4:11, 5:0, 6:5, 7:2, 8:2. The Python lab reproduces the same 43 ids exactly
(`labRecompute.qualification`).

This metric is a **local text-line proximity check**: the product label is accepted
when it equals, contains, or is contained by the nearest extracted text line (or a
field-owned caption block). It is not a GT label comparison.

### Official field-GT matching and label comparison

Greedy one-to-one, same page, IoU >= 0.5, highest IoU first, ties by GT index then
prediction index; label comparison uses the official `_normalizeLabel` semantics.

- 388 GT fields, 371 suggestions, **365 matched pairs**, 23 unmatched GT, 6 unmatched suggestions, 0 duplicate associations.
- Label accuracy **272/365 = 0.745205**; **93 matched labels differ**.
- Detection: 365 TP, 6 FP, 23 FN (type-agnostic).

The two metrics disagree because they answer different questions: the qualification
scorer asks "was the label read near this field?", the field-GT scorer asks "is this
the right caption for this field?". The ownership defects are visible in the second.

## 2. All 43 official mismatches, with expected GT label and proven cause

`expected` is the field-GT label of the one-to-one match; `actual` is the product
label. Full geometry, OCR raw observation, row group, and neighbours are in the JSON
(`inventory.wrong43.fields`).

| Field id | Page | Type | Expected GT label | Actual label | Cause |
|---|---:|---|---|---|---|
| `s_p0_0031` | 1 | checkbox | Student/in oder Auszubildende/r | UStudent/in oder Auszubildender | `ocr_glyph_error` |
| `s_p0_0035` | 1 | checkbox | aus sonstigen Gründen nicht erwerbstätig | Jaus sonstigen Gründen nicht erwerbstäig | `ocr_glyph_error` |
| `s_p0_0036` | 1 | text | None | Derzeit ausgeübte Tätigkeit | `false_positive_duplicate` |
| `s_p0_0037` | 1 | checkbox | ja | 2 Haben Sie in den letzten zwölf Monaten bereits Wo… | `question_heading_borrowed` |
| `s_p0_0038` | 1 | checkbox | nein | 2 Haben Sie in den letzten zwölf Monaten bereits Wo… | `question_heading_borrowed` |
| `s_p1_0002` | 2 | text | Geburtsdatum, Geburtsort | Geburtsort | `stacked_header_partial` |
| `s_p1_0003` | 2 | text | Familienstand | Geschlecht | `stacked_header_wrong_owner` |
| `s_p1_0011` | 2 | checkbox | k.A. | kA. | `ocr_glyph_error` |
| `s_p1_0014` | 2 | text | Familienstand | Geschlecht | `stacked_header_wrong_owner` |
| `s_p1_0033` | 2 | checkbox | k.A. | kA. | `ocr_glyph_error` |
| `s_p1_0040` | 2 | date | Geburtsdatum, | Geburtsdatum, Geburtsort | `stacked_header_overreach` |
| `s_p1_0045` | 2 | multiline | Name, Vorname, | erhöhen oder verringern? | `prose_or_instruction` |
| `s_p1_0046` | 2 | date | Geburtsdatum, | Geburtsdatum, Geburtsort | `stacked_header_overreach` |
| `s_p1_0048` | 2 | text | Staatsange hörigkeit | Staatsangehörigkeit | `scorer_gt_soft_hyphen` |
| `s_p1_0049` | 2 | text | Verhältnis zur antragstellen den Person | Verhältnis zur antragstellenden Person | `scorer_gt_soft_hyphen` |
| `s_p1_0050` | 2 | multiline | Derzeit ausgeübte | nein | `option_word_borrowed` |
| `s_p1_0051` | 2 | text | Geburtsdatum, | Grund für die Änderung | `borrowed_caption_other_field` |
| `s_p1_0054` | 2 | checkbox | k.A. | kA | `ocr_glyph_error` |
| `s_p1_0056` | 2 | checkbox | ja | Dia | `ocr_glyph_error` |
| `s_p1_0076` | 2 | checkbox | ja | Bei nicht nur vorübergehend getrennt lebenden Elter… | `row_heading_borrowed` |
| `s_p2_0001` | 3 | checkbox | ja | 10 Ist ein Haushaltsmitglied innerhalb der letzten … | `question_heading_borrowed` |
| `s_p2_0044` | 3 | checkbox | hilfe nach SGB VIII* | Leistungen der Kinder- und Jugend- hilfe nach SGB VI | `ocr_glyph_error` |
| `s_p2_0046` | 3 | checkbox | Ausbildungsgeld (SGB III) | Ausbildungsgeld (SGB II) | `ocr_glyph_error` |
| `s_p3_0001` | 4 | multiline | Art der Einnahmen, z. B. | (Name, Vorname) | `table_cell_fragment` |
| `s_p3_0007` | 4 | multiline | Art der Einnahmen, z. B. | Sachleistungen | `table_cell_fragment` |
| `s_p3_0018` | 4 | multiline | Art der Einnahmen, z. B. | Sachleistungen | `table_cell_fragment` |
| `s_p3_0029` | 4 | multiline | Art der Einnahmen, z. B. | Sachleistungen | `table_cell_fragment` |
| `s_p3_0030` | 4 | multiline | Höhe der (Brutto-) Einnahmen bzw. der positiven Ein… | - in Euro - | `table_cell_fragment` |
| `s_p3_0035` | 4 | multiline | Höhe der (Brutto-) Einnahmen bzw. der positiven Ein… | - in Euro - | `table_cell_fragment` |
| `s_p3_0040` | 4 | multiline | Art der Einnahmen, z. B. | Sachleistungen | `table_cell_fragment` |
| `s_p3_0041` | 4 | multiline | Höhe der (Brutto-) Einnahmen bzw. der positiven Ein… | - in Euro - | `table_cell_fragment` |
| `s_p3_0046` | 4 | multiline | Höhe der (Brutto-) Einnahmen bzw. der positiven Ein… | - in Euro - | `table_cell_fragment` |
| `s_p3_0051` | 4 | multiline | Art der Einnahmen, z. B. | Haben Sie oder ein anderes Haushaltsmitglied innerh… | `table_cell_fragment` |
| `s_p3_0067` | 4 | checkbox | ja | nein | `option_word_borrowed` |
| `s_p5_0005` | 6 | checkbox | sonstige(r) Nutzungsberechtigte(r) (z. B. Inhaber(i… | O sonstige(r) Nutzungsberechtigte(r) (z. B. Inhaber… | `ocr_glyph_error` |
| `s_p5_0009` | 6 | number | Gesamtfläche des Wohnraums | (Falls Sie in Untermiete wohnen, geben Sie bitte nu… | `prose_or_instruction` |
| `s_p5_0015` | 6 | checkbox | ja | vereinbart?ja | `merged_question_option` |
| `s_p5_0021` | 6 | checkbox | von anderen Personen entgeltlich (bitte Vertrag vor… | von anderen Personen entgeltlich (bitte Vertrag vor… | `ocr_glyph_error` |
| `s_p5_0025` | 6 | text | None | Wurde der Wohnraum mit öffentlichen Mitteln geförde… | `false_positive_duplicate` |
| `s_p6_0003` | 7 | text | Seit wann? | Behörde) | `borrowed_caption_other_field` |
| `s_p6_0018` | 7 | text | folgende/n Person/Leistungsträger (Name, Vorname, A… | Für wen? (Name, Vorname) | `borrowed_caption_other_field` |
| `s_p7_0003` | 8 | multiline | None | Änderungen oder Ergänzungen unter Nummer(n) | `false_positive_duplicate` |
| `s_p7_0006` | 8 | multiline | None | Die Fragen, die Hinweise und die Erklärung in deuts… | `false_positive_duplicate` |

Cause counts: `ocr_glyph_error` 10, `table_cell_fragment` 10, `false_positive_duplicate` 4,
`question_heading_borrowed` 3, `borrowed_caption_other_field` 3,
`stacked_header_wrong_owner` 2, `stacked_header_overreach` 2, `prose_or_instruction` 2,
`scorer_gt_soft_hyphen` 2, `option_word_borrowed` 2, `stacked_header_partial` 1,
`row_heading_borrowed` 1, `merged_question_option` 1.

### Proven mechanisms

- **ocr_glyph_error** (10): the right printed line was selected but OCR altered it:
  `UStudent…`, `Jaus…`, `kA.`/`kA` for `k.A.`, `Dia` for `ja`,
  `SGB II` for `SGB III`, `SGB VI` for `SGB VIII`, `O sonstige… Dauervwohnrechts`,
  doubled `))`, and a merged `vereinbart?ja`.
- **option_word_borrowed** (2 official, 5 in the wider GT audit): a neighbouring
  checkbox option word became the label (`nein` on a `ja` box; `nein` on a
  `Derzeit ausgeübte` cell). The three `divers` cases are official *matches* because
  `divers` is a real nearby line, but they are GT-wrong; they belong to the same class.
- **question_heading_borrowed** (3): `ja`/`nein` boxes took the row question above
  them (`2 Haben Sie…`, `10 Ist ein Haushaltsmitglied…`).
- **row_heading_borrowed** (1): a `ja` box took the `Bei nicht nur vorübergehend
  getrennt lebenden Eltern…` heading.
- **stacked_header_wrong_owner** (2): `Geschlecht` labelled `Familienstand` cells;
  `Geschlecht` is the header of the option block below, not of the write-in cell.
- **stacked_header_partial / overreach** (3): `Geburtsort` alone, or
  `Geburtsdatum, Geburtsort` on a cell whose repeated header is only `Geburtsdatum,`.
- **borrowed_caption_other_field** (3): `Grund für die Änderung` (belongs to the
  multiline field below), `Behörde)` fragment, and `Für wen? (Name, Vorname)`
  (belongs to the text field 103 pt above).
- **table_cell_fragment** (10, page 4): the earnings table cells took row/column
  fragments (`(Name, Vorname)`, `Sachleistungen`, `- in Euro -`, or the paragraph
  below) instead of `Art der Einnahmen, z. B.` or the Euro column header.
- **prose_or_instruction** (2): a paragraph or instruction became the label.
- **scorer_gt_soft_hyphen** (2): product labels `Staatsangehörigkeit` and
  `Verhältnis zur antragstellenden Person` are semantically correct; GT v3 stores
  soft hyphens (`Staatsange\xadhörigkeit`, `antragstellen\xadden Person`) that the
  official normalizer turns into a word break. These are scorer/GT artifacts.
- **false_positive_duplicate** (4): two suggestions cover `ja`/`nein` checkbox pairs
  (`s_p0_0036`, `s_p5_0025`); two duplicate the `Ort, Datum` text fields at IoU
  0.345 (`s_p7_0003`, `s_p7_0006`).

## 3. All 12 unlabeled suggestions, with expected GT label and cause

| Field id | Page | Type | Expected GT label | Cause | Detail |
|---|---:|---|---|---|---|
| `s_p0_0029` | 1 | checkbox | Selbständige/r | `merged_option_line` | production OCR merged four option labels into one line without separa… |
| `s_p1_0019` | 2 | checkbox | weiblich | `option_word_missing_from_ocr` | text layer has 'weiblich' at distance 0; production OCR nearest is 'd… |
| `s_p1_0022` | 2 | checkbox | k.A. | `short_abbreviation_suppressed` | 'k.A.' present in text layer at distance 0; label left empty (short a… |
| `s_p1_0043` | 2 | checkbox | k.A. | `short_abbreviation_suppressed` | 'k.A.' present in text layer at distance 0; label left empty (short a… |
| `s_p1_0064` | 2 | checkbox | ja | `merged_option_line` | production OCR merged ja/nein as 'Dia Onein' at 0.49 confidence; no s… |
| `s_p1_0065` | 2 | checkbox | nein | `merged_option_line` | production OCR merged ja/nein as 'Dia Onein' at 0.49 confidence; no s… |
| `s_p1_0070` | 2 | checkbox | ja | `low_confidence_ocr` | production OCR read the option as 'Da' at 0.37 confidence; label reje… |
| `s_p2_0033` | 3 | checkbox | ja | `low_confidence_ocr` | production OCR read the option as 'ja' at 0.48 confidence; label reje… |
| `s_p3_0052` | 4 | text | Höhe der (Brutto-) Einnahmen bzw. der positiven Einkünfte (… | `table_header_lost` | page-4 Euro column header not available to production analysis; numbe… |
| `s_p3_0057` | 4 | text | Höhe der (Brutto-) Einnahmen bzw. der positiven Einkünfte (… | `table_header_lost` | page-4 Euro column header not available to production analysis; numbe… |
| `s_p3_0063` | 4 | text | Höhe der (Brutto-) Einnahmen bzw. der positiven Einkünfte (… | `table_header_lost` | page-4 Euro column header not available to production analysis; numbe… |
| `s_p4_0029` | 5 | checkbox | Verfolgung oder ihnen Gleich gestellte im Sinne des Bundes … | `remote_multiline_option_not_attached` | three-line option caption sits 58-84 pt above the box; production att… |

Cause counts: `merged_option_line` 3, `table_header_lost` 3,
`short_abbreviation_suppressed` 2, `low_confidence_ocr` 2,
`option_word_missing_from_ocr` 1, `remote_multiline_option_not_attached` 1.

The nine checkbox cases all have a printed option word at the box (text-layer distance
0.0 in eight of nine). The label was lost on the production side: merged option lines
(`Arbeitnehmer/in USelbständige/r…`, `Dia Onein`), low-confidence single tokens
(`Da` 0.37, `ja` 0.48), short abbreviations (`k.A.`), a missing OCR line (`weiblich`),
or a three-line option 58-84 pt above the box. The three page-4 number cells have no
label because the Euro column header is not available to production analysis.

## 4. Sibling ownership: independent identification

Method: for every GT-wrong matched pair, compare the product label with every other
GT label on the page (exact normalized equality, then high token overlap) and keep
the pairs where the borrowed label belongs to a nearby field, not to a repeated
equivalent header. This yields the same narrow class the earlier run called
"sibling field label": **3 `divers` + 2 `nein` + `Grund für die Änderung` +
`Für wen? (Name, Vorname)`**.

| Suggestion | Page | Type | Expected GT label | Actual label | Own caption (rule) | Borrowed owner | GT wrong |
|---|---:|---|---|---|---|---|---|
| `s_p1_0025` | 2 | text | Familienstand | divers | Familienstand | p02-chk-007 | yes |
| `s_p1_0036` | 2 | text | Familienstand | divers | Familienstand | p02-chk-012 | yes |
| `s_p1_0047` | 2 | text | Familienstand | divers | Familienstand | p02-chk-016 | yes |
| `s_p1_0050` | 2 | text | Derzeit ausgeübte | nein | Derzeit ausgeübte | p02-chk-022 | yes |
| `s_p3_0067` | 4 | checkbox | ja | nein | ja | p04-chk-035 | yes |
| `s_p1_0051` | 2 | text | Geburtsdatum, | Grund für die Änderung | Geburtsdatum, | p02-mult-001 | yes |
| `s_p6_0018` | 7 | multiline | folgende/n Person/Leistungsträger (Name, Vo… | Für wen? (Name, Vorname) | folgende/n Person/Leistungsträger (Name… | p07-text-002 | yes |

All seven are GT-wrong. Only four are in the official 43 (`s_p1_0050`,
`s_p3_0067`, `s_p1_0051`, `s_p6_0018`); the three `divers` cases are official
matches because `divers` is physically near the field.

### Structural evidence per case

- **Row membership.** Each borrowed label sits in the same row band as the field
  (vertical overlap or <= 8 pt gap). `divers` is the option word directly above the
  `Familienstand` write-in cell; `nein` is the option of the `ja` box next to it.
- **Column membership / projection.** The borrowed line has projection 0.605-1.0
  onto the field, so pure projection cannot reject it. The own caption also has
  projection 1.0 but is farther: `Familienstand` 105-182 pt above, `Derzeit
  ausgeübte` 182 pt above, `Geburtsdatum,` 198 pt above.
- **Shared frames / spatial barriers.** The borrowed option words belong to a
  checkbox option block (two or more boxes under an option-group header); the
  `Geschlecht` header is rejected by that test, which leaves `Familienstand`.
- **Mutually consistent field-text relations.** A text line can have one owner.
  `divers` is already the caption of `p02-chk-007/-012/-016`; `nein` is the caption
  of `p04-chk-038`; `Grund für die Änderung` is the caption of `p02-mult-001`;
  `Für wen? (Name, Vorname)` is the caption of `p07-text-002`. The product assignment
  therefore duplicates an already-owned caption.
- **Non-crossing / monotone assignment.** The seven assignments are monotone in x and
  y: fields left-to-right and top-to-bottom receive captions in the same order.
  The borrowed assignments violate one-to-one ownership, not geometric order.

## 5. Prototype general ownership rule and measurement

The prototype is in `tools/research/recognition_optimizer/tools/label_inventory_lab.py`.
It uses only page text lines and field boxes; no GT labels, ids, form family, or
vocabulary. See `portSpec` in the JSON for the full algorithm.

**Full reselection** (always replace the product label with the rule caption):
46 fixes, 36 losses, 272 -> 282 correct out of 365 (net +10). The losses are mostly
page-4 table cells and combined captions such as `Wenn ja, wer? (Name, Vorname)`,
so full reselection is not safe.

**Guarded override** (replace only when the current label's source line is another
field's option, an option-group header, below the field, or owned by another field):
**12 changed, 10 fixes, 0 losses**, 272 -> 282 correct out of 365. The same result
holds under the official normalizer (272 -> 282).

| Field | Page | Type | Before | After (rule) | GT |
|---|---:|---|---|---|---|
| `s_p1_0050` | 2 | multiline | nein | Derzeit ausgeübte | Derzeit ausgeübte |
| `s_p1_0036` | 2 | text | divers | Familienstand | Familienstand |
| `s_p1_0051` | 2 | text | Grund für die Änderung | Geburtsdatum, | Geburtsdatum, |
| `s_p6_0018` | 7 | text | Für wen? (Name, Vorname) | folgende/n Person/Leistungsträger (Name, Vorname, A… | folgende/n Person/Leistungsträger (Name, Vorn… |
| `s_p1_0047` | 2 | text | divers | Familienstand | Familienstand |
| `s_p1_0014` | 2 | text | Geschlecht | Familienstand | Familienstand |
| `s_p1_0025` | 2 | text | divers | Familienstand | Familienstand |
| `s_p3_0067` | 4 | checkbox | nein | ja | ja |
| `s_p0_0035` | 1 | checkbox | Jaus sonstigen Gründen nicht erwerbstäig | aus sonstigen Gründen nicht erwerbstätig | aus sonstigen Gründen nicht erwerbstätig |
| `s_p6_0003` | 7 | text | Behörde) | Seit wann? | Seit wann? |

The two remaining guarded changes are already-wrong page-4/table labels
(`s_p3_0001`, `s_p1_0045`); they are neutral, not losses.

**Sibling measurement:** **7/7 fixed, 0 losses**. Two further stacked-header
ownership cases (`s_p1_0003`, `s_p1_0014`, `Geschlecht` -> `Familienstand`) are
also fixed. The full reselection additionally fixes `s_p1_0002`, `s_p1_0040`, and
`s_p1_0046`, but it loses 36 other labels, so those three are left for a table/stack
stage.

### Important measurement caveat

The official qualification metric would move **316 -> 317** if the guarded labels
were adopted: 4 of the 43 become source-line matches, but the three `divers` fields
would become semantically correct yet no longer match the nearest line (`Familienstand`
is far above). The official proximity check cannot reward a correct remote header.
This is why the ownership result is reported against field-GT, and why the official
label gate must not be used as the ownership KPI.

## 6. Dart port specification

Target: the post-OCR field-assembly label-ownership stage. Ship as a guarded
correction, not a full relabel.

1. Build caption candidates from the page text layer. Exclude numeric/unit value
   lines, group headings wider than 0.4 page width, parenthetical helper lines, and
   (for non-checkbox fields) a line that is another checkbox's nearest right caption.
2. Non-checkbox near header: gap <= 140 pt, x-projection >= 0.45 of the narrower
   box; near-ties by projection and line width. Compose the caption block by stacking
   contiguous lines with >= 0.6 x-overlap and <= 12 pt vertical gap; join a trailing
   hyphen.
3. If no near header: take the widest aligned column-header line above the field
   (remote table header), not a one-off subheader.
4. Else inline line inside the field, then same-row left caption within 15 pt.
5. Checkbox: nearest same-row line to the right within 60 pt (exclude numbers/units/
   group headings/prose), one continuation line after a trailing hyphen; else a
   same-row left line within 40 pt.
6. Guard: replace only when the current label's source line is (a) another
   checkbox's nearest right caption, (b) an option-group header for >= 2 checkboxes,
   (c) below the field (not for signatures), or (d) inside/owned by another field and
   more than 15 pt closer to that field. Never override when the rule caption and the
   current label contain one another or the caption is a punctuation fragment.

Parameters: near header gap 140 pt, min projection 0.45, stack overlap 0.6, stack gap
12 pt, checkbox right/left gaps 60/40 pt, group heading fraction 0.4, option-group
lookahead 35 pt, owner margin 15 pt. All are geometric; no form-specific hardcodes.

Measured effect: 7/7 sibling swaps and 2 stacked-header ownership cases fixed, 10
guarded fixes total, 0 losses, field-GT 272/365 -> 282/365. Risks: page-4 earnings
table still needs column/row role reconstruction; remote headers are a partial
substitute when the production analysis path loses a table header; GT v3 has
inconsistent repeated-header labels and soft-hyphen artifacts; the official
proximity metric does not measure this improvement.

## 7. Evidence files

- `reports/fex-de/2026-12-07-t403-label-inventory.json` — all 43 and 12 records with
  geometry, expected/actual label, OCR raw observation, row group, neighbours, cause;
  sibling cases; full and guarded measurements; port spec.
- `tools/research/recognition_optimizer/tools/label_inventory_lab.py` — stdlib-only
  reproduction of the qualification label metric, field-GT matching, and ownership
  rule (`labRecompute` in the JSON).

Commands:

```bash
python3 tools/research/recognition_optimizer/tools/label_inventory_lab.py \
  --run <run.json> --gt <field-gt-v3.json> --pdf <Wohngeldantrag.pdf> \
  --out reports/fex-de/2026-12-07-t403-label-inventory.json
```
