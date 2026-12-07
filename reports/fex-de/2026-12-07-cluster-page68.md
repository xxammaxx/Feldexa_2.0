# FEX-DE cluster analysis: page-4 income table, page 6, page 8

Date: 2026-12-07 · Task: `cluster-page68` · Branch: `fex-de-cluster68` · Base: `3a8b4a0`

Evidence only. No product code, scorer, GT or threshold was changed. The
measurements use the existing Python relationship model in
`tools/research/recognition_optimizer` (deterministic caption blocks, geometric
and structural pair costs, capacitated SciPy assignment) on the same production
field boxes and the v3 reference.

## 1. Inputs and official metric reproduction

| Input | Value |
| --- | --- |
| Run | `reports/t403/run-20261206-main-e2e-501/wohngeld-run.json` (`7ec73324…`) |
| Reference | `reports/t403/lab-fex-de-textmissing/field-gt-v3.json` (`2411a3b7…`) |
| Fixture | `Wohngeldantrag.pdf` (`57f4f3f9…`, 8 pages) |
| Matching | official one-to-one, same page, IoU ≥ 0.5, greedy by IoU desc |
| Label comparison | `normalized_equal` (NFKC, umlaut folding, punctuation/whitespace collapse) |

Official result, recomputed from the run and the v3 reference:

| Metric | Value |
| --- | --- |
| GT fields / predictions | 388 / 371 |
| One-to-one matched pairs | **365** (23 GT unmatched, 6 predictions unmatched) |
| Matched pairs with a product label | 353 |
| Correct labels | **272** (74.52 % of 365, 77.06 % of 353 labeled) |
| Coverage | 353/365 = 96.71 % |
| End-to-end recall | 272/388 = 70.10 % |
| Precision / F1 | 272/359 = 75.77 % / 72.82 % |
| Fully correct fields | 225/388 = 57.99 % |
| Type accuracy | 285/365 = 78.08 % |
| Ambiguous label claims | 4 |

The assignment baseline (`371 suggestions, 359 labeled, 316 correct, 88.02 %`)
is the T403 qualification scorer. It uses a source-text association, not the
official one-to-one matcher; 44 of its "correct" claims do not survive the
one-to-one IoU ≥ 0.5 pairing. Both numbers are true for their own association;
this report uses the official one-to-one result for every per-field statement.

## 2. Cluster map

| Cluster | Page index | GT fields | Matched | Correct | Wrong label | Missing field |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Page-4 income table | 3 | 80 | 80 | 55 | **25** | 0 |
| Page 6 rent/cost table | 5 | 40 | 26 | 21 | **5** | **14** |
| Page 8 signing blocks | 7 | 6 | 4 | 4 | 0 | **2** |

Cluster total: 30 wrong labels and 16 missing fields (46 items). Page 8 also
has one type mismatch with a correct label (`p08-text-001`, reference text,
predicted date).

## 3. Page 4: income table (page index 3)

The table has 12 data rows. The left column is a person cell
(`Antragsteller(in)` / `Haushaltsmitglied` with `(Name, Vorname)`), the middle
column is `Art der Einnahmen, z. B.`, and the amount column is the ten-line
header `Höhe der (Brutto-) … - in Euro -`. Every row cell of a column shares the
column heading as its reference primary label. The heading of the middle column
sits above a 13-line bullet guidance list; the amount heading spans 9 caption
lines and ends with the unit line `- in Euro -`.

| Field | Type | Status | Reference primary label | Product label | Printed source / relation | Structural cause |
| --- | --- | --- | --- | --- | --- | --- |
| p04-text-001 | text | wrong | Art der Einnahmen, z. B. | (Name, Vorname) | “(Name, Vorname)” — left 29.5 pt, band 0.0 | ROW_OWNER_CROSS_COLUMN |
| p04-numb-001 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | - in Euro - | “- in Euro -” — above 19.1 pt, band 1.0 | UNIT_ANNOTATION |
| p04-text-003 | text | wrong | Art der Einnahmen, z. B. | Sachleistungen | “- Sachleistungen” — above 29.1 pt, band 1.0 | GUIDANCE_EXAMPLE |
| p04-numb-002 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | - in Euro - | “- in Euro -” — above 48.0 pt, band 1.0 | UNIT_ANNOTATION |
| p04-text-004 | text | wrong | Art der Einnahmen, z. B. | Haushaltsmitglied | “Haushaltsmitglied” — left 24.3 pt, band 0.0 | ROW_OWNER_CROSS_COLUMN |
| p04-numb-003 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | - in Euro - | “- in Euro -” — above 76.8 pt, band 1.0 | UNIT_ANNOTATION |
| p04-text-006 | text | wrong | Art der Einnahmen, z. B. | Sachleistungen | “- Sachleistungen” — above 86.8 pt, band 1.0 | GUIDANCE_EXAMPLE |
| p04-numb-004 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | - in Euro - | “- in Euro -” — above 105.8 pt, band 1.0 | UNIT_ANNOTATION |
| p04-text-007 | text | wrong | Art der Einnahmen, z. B. | Haushaltsmitglied | “Haushaltsmitglied” — left 24.3 pt, band 0.0 | ROW_OWNER_CROSS_COLUMN |
| p04-numb-005 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | - in Euro - | “- in Euro -” — above 135.2 pt, band 1.0 | UNIT_ANNOTATION |
| p04-text-009 | text | wrong | Art der Einnahmen, z. B. | Sachleistungen | “- Sachleistungen” — above 145.0 pt, band 1.0 | GUIDANCE_EXAMPLE |
| p04-numb-006 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | - in Euro - | “- in Euro -” — above 164.0 pt, band 1.0 | UNIT_ANNOTATION |
| p04-text-010 | text | wrong | Art der Einnahmen, z. B. | Haushaltsmitglied | “Haushaltsmitglied” — left 24.3 pt, band 0.0 | ROW_OWNER_CROSS_COLUMN |
| p04-numb-007 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | - in Euro - | “- in Euro -” — above 192.9 pt, band 1.0 | UNIT_ANNOTATION |
| p04-text-012 | text | wrong | Art der Einnahmen, z. B. | Sachleistungen | “- Sachleistungen” — above 202.7 pt, band 1.0 | GUIDANCE_EXAMPLE |
| p04-numb-008 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | - in Euro - | “- in Euro -” — above 221.7 pt, band 1.0 | UNIT_ANNOTATION |
| p04-text-013 | text | wrong | Art der Einnahmen, z. B. | Haushaltsmitglied | “Haushaltsmitglied” — left 24.3 pt, band 0.0 | ROW_OWNER_CROSS_COLUMN |
| p04-numb-009 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | - in Euro - | “- in Euro -” — above 250.6 pt, band 1.0 | UNIT_ANNOTATION |
| p04-text-015 | text | wrong | Art der Einnahmen, z. B. | Haben Sie oder ein anderes Hausha… | “Haben Sie oder ein anderes Haushaltsmitgl…” — below 65.8 pt, band 1.0 | PARAGRAPH_ADJACENT |
| p04-numb-010 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | — | not detected — prototype IoU None, gate None | COLUMN_HEADER_UNREACHED |
| p04-text-016 | text | wrong | Art der Einnahmen, z. B. | Haushaltsmitglied | “Haushaltsmitglied” — left 24.3 pt, band 0.0 | ROW_OWNER_CROSS_COLUMN |
| p04-numb-011 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | — | not detected — prototype IoU None, gate None | COLUMN_HEADER_UNREACHED |
| p04-text-018 | text | wrong | Art der Einnahmen, z. B. | Haben Sie oder ein anderes Hausha… | “Haben Sie oder ein anderes Haushaltsmitgl…” — below 7.5 pt, band 1.0 | PARAGRAPH_ADJACENT |
| p04-numb-012 | number | wrong | Höhe der (Brutto-) Einnahmen bzw. der positiven… | — | not detected — prototype IoU None, gate None | COLUMN_HEADER_UNREACHED |
| p04-chk-037 | checkbox | wrong | ja | nein | “nein” — above 34.4 pt, band 0.69 | OPTION_PAIR_MISMATCH |

Cause summary: 9 amount cells took only the unit line; 3 amount cells had no
label (header end 337–395 pt above); 6 income cells took the person-column row
caption; 4 income cells took a bullet guidance example; 2 income cells took the
question-14 paragraph; 1 checkbox took its neighbour's option word.

## 4. Page 6: rent/cost table (page index 5)

Wrong labels:

| Field | Type | Status | Reference primary label | Product label | Printed source / relation | Structural cause |
| --- | --- | --- | --- | --- | --- | --- |
| p06-chk-005 | checkbox | wrong | sonstige(r) Nutzungsberechtigte(r) (z. B. Inhab… | O sonstige(r) Nutzungsberechtigte… | not detected — prototype IoU None, gate None | OPTION_GLYPH_PREFIX |
| p06-mult-001 | multiline | wrong | (Name, Vorname, ggf. Geburtsname, Anschrift) | Bitte legen Sie den Mietvertrag o… | “Bitte legen Sie den Mietvertrag oder eine…” — overlap 0 pt, band 0.94 | INSTRUCTION_MERGED |
| p06-numb-001 | number | wrong | Gesamtfläche des Wohnraums | (Falls Sie in Untermiete wohnen, … | “(Falls Sie in Untermiete wohnen, geben Si…” — left 11.5 pt, band 0.0 | INSTRUCTION_INSTEAD_OF_CAPTION |
| p06-numb-002 | number | missing | Die Miete / das Nutzungsentgelt / der Mietwert … | — | not detected — prototype IoU 0.521, gate True | SHARED_CONTEXT_CAPTION |
| p06-numb-003 | number | missing | Kosten für Heizung und Warmwasser | — | not detected — prototype IoU 0.332, gate False | NARROW_VALUE_CELL |
| p06-numb-004 | number | missing | Kosten der eigenständig gewerblichen Lieferung … | — | not detected — prototype IoU 0.332, gate False | NARROW_VALUE_CELL |
| p06-numb-005 | number | missing | Kosten der Haushaltsenergie (Strom-/Gasverbrauc… | — | not detected — prototype IoU 0.375, gate False | NARROW_VALUE_CELL |
| p06-numb-006 | number | missing | Garage/Stellplatz/Carport | — | not detected — prototype IoU 0.379, gate False | NARROW_VALUE_CELL |
| p06-text-001 | text | missing | sonstige Kosten (z. B. Servicepauschale): | — | not detected — prototype IoU 0.0, gate None | NO_PROTOTYPE |
| p06-numb-007 | number | missing | sonstige Kosten (z. B. Servicepauschale): | — | not detected — prototype IoU 0.332, gate False | NARROW_VALUE_CELL |
| p06-chk-013 | checkbox | wrong | ja | vereinbart?ja | not detected — prototype IoU None, gate None | OPTION_LINE_MERGE |
| p06-numb-009 | number | missing | ausschließlich beruflich oder gewerblich genutzt | — | not detected — prototype IoU 0.294, gate False | NARROW_VALUE_CELL |
| p06-chk-015 | checkbox | wrong | ausschließlich beruflich oder gewerblich genutzt | D ausschließlich beruflich oder g… | not detected — prototype IoU None, gate None | OPTION_GLYPH_PREFIX |
| p06-numb-010 | number | missing | anderen Personen entgeltlich (bitte Untermietve… | — | not detected — prototype IoU 0.283, gate False | NARROW_VALUE_CELL |
| p06-numb-011 | number | missing | von anderen Personen entgeltlich (bitte Vertrag… | — | not detected — prototype IoU 0.291, gate False | NARROW_VALUE_CELL |
| p06-text-003 | number | missing | Wie hoch ist das monatliche Entgelt, das Sie fü… | — | not detected — prototype IoU 0.521, gate True | SHARED_CONTEXT_CAPTION |
| p06-numb-012 | number | missing | Kosten für Heizung und Warmwasser | — | not detected — prototype IoU 0.456, gate True | NARROW_VALUE_CELL |
| p06-numb-013 | number | missing | Kosten für Haushaltsenergie (Strom-/Gasverbrauc… | — | not detected — prototype IoU 0.424, gate False | NARROW_VALUE_CELL |
| p06-numb-014 | number | missing | Garage/Stellplatz/Carport | — | not detected — prototype IoU 0.457, gate True | NARROW_VALUE_CELL |

The 14 missing fields are all in the repeated rent/cost rows. The caption is
printed once at the left option row (or as a two-line question at the row
start), and the value cell is in the right-hand column; several cells also
contain a printed `Euro` unit.

| Field | Type | Reference label | Prototype IoU | Surface | Blank-band ratio | Gate | Cause |
| --- | --- | --- | --- | --- | --- | --- | --- |
| p06-numb-002 | number | Die Miete / das Nutzungsentgelt / der Mietw… | 0.521 | table_cell | 0.807 | True | prototype_found |
| p06-numb-003 | number | Kosten für Heizung und Warmwasser | 0.332 | table_cell | 0.412 | False | weak_geometry |
| p06-numb-004 | number | Kosten der eigenständig gewerblichen Liefer… | 0.332 | table_cell | 0.412 | False | weak_geometry |
| p06-numb-005 | number | Kosten der Haushaltsenergie (Strom-/Gasverb… | 0.375 | table_cell | 0.464 | False | weak_geometry |
| p06-numb-006 | number | Garage/Stellplatz/Carport | 0.379 | table_cell | 0.464 | False | weak_geometry |
| p06-text-001 | text | sonstige Kosten (z. B. Servicepauschale): | 0.0 | None | None | None | no_prototype |
| p06-numb-007 | number | sonstige Kosten (z. B. Servicepauschale): | 0.332 | table_cell | 0.407 | False | weak_geometry |
| p06-numb-009 | number | ausschließlich beruflich oder gewerblich ge… | 0.294 | table_cell | 0.373 | False | weak_geometry |
| p06-numb-010 | number | anderen Personen entgeltlich (bitte Untermi… | 0.283 | table_cell | 0.357 | False | weak_geometry |
| p06-numb-011 | number | von anderen Personen entgeltlich (bitte Ver… | 0.291 | table_cell | 0.364 | False | weak_geometry |
| p06-text-003 | number | Wie hoch ist das monatliche Entgelt, das Si… | 0.521 | table_cell | 0.639 | True | prototype_found |
| p06-numb-012 | number | Kosten für Heizung und Warmwasser | 0.456 | table_cell | 0.552 | True | weak_geometry |
| p06-numb-013 | number | Kosten für Haushaltsenergie (Strom-/Gasverb… | 0.424 | table_cell | 0.519 | False | weak_geometry |
| p06-numb-014 | number | Garage/Stellplatz/Carport | 0.457 | table_cell | 0.561 | True | weak_geometry |
| p08-text-002 | text | Ort, Datum | 0.0 | None | None | None | no_prototype |
| p08-text-003 | text | Ort, Datum | 0.0 | None | None | None | no_prototype |

Only `p06-numb-002` and `p06-text-003` are recovered by the existing geometry
prototype (IoU 0.52, gate pass). Eleven cells have weak geometry (IoU
0.28–0.46) and fail the blank-band gate (ratio 0.36–0.56 against 0.55);
`p06-text-001` has no prototype candidate.

## 5. Page 8: signing blocks (page index 7)

| Field | Type | Status | Reference primary label | Product label | Printed source / relation | Structural cause |
| --- | --- | --- | --- | --- | --- | --- |
| p08-text-002 | text | missing | Ort, Datum | — | not detected — prototype IoU 0.0, gate None | OVERSIZE_MULTILINE_BLOCK |
| p08-text-003 | text | missing | Ort, Datum | — | not detected — prototype IoU 0.0, gate None | OVERSIZE_MULTILINE_BLOCK |

Each signing block prints `Ort, Datum` above a writing line, next to a signature
field. The product detector emits one oversized multiline suggestion covering
the block caption, the `Ort, Datum` caption and the writing line
(`s_p7_0003`: y 592.9–650.1; `s_p7_0006`: y 698.0–755.5). The small writing
fields (IoU 0.35/0.36 with those suggestions) are never emitted. The geometry
prototype finds no candidate for either. `p08-text-001` is matched by a `date`
suggestion with the correct label, so it is a type error, not a label error.

## 6. Cause taxonomy (46 items)

| Cause | Count | Meaning |
| --- | ---: | --- |
| NARROW_VALUE_CELL | 11 | narrow right-hand value cell, shared left row caption, in-cell unit; detection gate rejects |
| UNIT_ANNOTATION | 9 | only the unit line of a multi-line shared column header |
| ROW_OWNER_CROSS_COLUMN | 6 | same-row caption of a different column (person column) |
| GUIDANCE_EXAMPLE | 4 | bullet example printed under a column heading |
| COLUMN_HEADER_UNREACHED | 3 | shared header outside the caption reach |
| PARAGRAPH_ADJACENT | 2 | question/instruction paragraph in the same column band |
| OPTION_GLYPH_PREFIX | 2 | stray clipboard glyph prefixed to an option label |
| SHARED_CONTEXT_CAPTION | 2 | cell recovered by the prototype; label is the row/shared question |
| OVERSIZE_MULTILINE_BLOCK | 2 | caption + `Ort, Datum` + writing line merged into one region |
| OPTION_PAIR_MISMATCH | 1 | left box of a ja/nein pair took the right option word |
| OPTION_LINE_MERGE | 1 | OCR merged the question tail with the option word |
| INSTRUCTION_MERGED | 1 | instruction sentence merged into the caption |
| INSTRUCTION_INSTEAD_OF_CAPTION | 1 | instruction chosen instead of the far-left row caption |
| NO_PROTOTYPE | 1 | writing line with no geometry candidate |

## 7. General hypotheses and measurements

Seven variants of the existing relationship model were run on the same 371
production boxes and scored against the 365 official matched pairs. The
baseline already differs from the product; `fixed`/`regressed` are therefore
against the product label, not against the lab baseline.

| Variant | Correct / 365 | Fixed vs product | Regressed vs product | Page 4 | Page 6 | Page 8 |
| --- | --- | --- | --- | --- | --- | --- |
| V0_baseline | 294/365 | 34 | 12 | 56/80 (1↑ 0↓) | 25/26 (4↑ 0↓) | 3/4 (0↑ 1↓) |
| V1_header_stack | 305/365 | 45 | 12 | 67/80 (12↑ 0↓) | 25/26 (4↑ 0↓) | 3/4 (0↑ 1↓) |
| V2_guidance_header | 301/365 | 41 | 12 | 63/80 (8↑ 0↓) | 25/26 (4↑ 0↓) | 3/4 (0↑ 1↓) |
| V3_stack_guidance | 312/365 | 52 | 12 | 74/80 (19↑ 0↓) | 25/26 (4↑ 0↓) | 3/4 (0↑ 1↓) |
| V4_stack_guidance_ownership | 318/365 | 59 | 13 | 80/80 (25↑ 0↓) | 25/26 (4↑ 0↓) | 3/4 (0↑ 1↓) |
| V5_plus_instruction | 318/365 | 59 | 13 | 80/80 (25↑ 0↓) | 25/26 (4↑ 0↓) | 3/4 (0↑ 1↓) |
| V6_plus_option_hygiene | 318/365 | 59 | 13 | 80/80 (25↑ 0↓) | 25/26 (4↑ 0↓) | 3/4 (0↑ 1↓) |

Reading of the table: V0 is the unmodified lab model (it already uses clean
printed text, so it fixes glyph/merge errors that the product OCR labels carry).
V1 adds the caption-stack completion rules, V2 the guidance-list/abbreviation
header rules, V3 both, V4 adds column-header ownership, V5 an instruction guard,
V6 glyph/option hygiene. V5 and V6 change nothing beyond V4 in this model.

| H | Rule | Variant | New fixes (overall) | New regressions | Cluster effect |
| --- | --- | --- | --- | --- | --- |
| H1 | caption-stack completion | V1_header_stack | 11 | 0 | page4: +12 amount-column labels (p04-numb-001..012), 0 page-4 regressions; page6: no incremental change vs V0 (the four clean-text fixes are in the baseline); the all-lowercase/all-alpha guard prevents a regression; page8: none |
| H2 | guidance-list header region + abbreviation heading | V2_guidance_header | 7 | 0 | page4: +8 income-column labels standalone; +12 with H3 ownership; 0 page-4 regressions; page6: none; page8: none |
| H3 | column-header ownership | V4_stack_guidance_ownership (increment over V3) | 6 | 1 | page4: +6 income-column labels; 25/25 page-4 errors fixed with H1+H2; page6: none; page8: none |
| H4 | instruction/paragraph guard | V5_plus_instruction | 0 | 0 | page4: none (already claimed by the header); page6: none (the far-left caption is not an admissible candidate); page8: none |
| H5 | OCR option-line hygiene (product layer) | clean-text lab baseline V0 on page 6 | 4 | 0 | page4: n/a; page6: +4 of 5 wrong labels (p06-chk-005, p06-mult-001, p06-chk-013, p06-chk-015); page8: n/a |
| H6 | option-pair ownership | lab model baseline | 1 | 0 | page4: +1 (p04-chk-037); page6: none; page8: none |

Hypothesis detail:

- **H1 (V1)**: the amount header is fragmented by three general continuation
  cases: `(Brutto-)` ends with a hyphen before a closing bracket, the
  single-word line `betreuungskosten` is a wrapped tail, and `- in Euro -` is a
  unit line separated by a larger gap. Joining the stack makes the full
  10-line header a shared column caption: 12/12 amount cells become correct,
  0 page-4 regressions. The all-lowercase/all-alphabetic guard on the
  single-word rule removed the earlier page-6 regression `p06-chk-011`.
- **H2 (V2)**: the middle heading `Art der Einnahmen, z. B.` ends with an
  abbreviation period and is not "heading-like" under the current rule; the
  13-line bullet guidance list below it was treated as a multi-line column
  header and won the cells. Treating the bullet list as part of the header
  region and allowing the abbreviation heading fixes 8/12 income cells
  standalone, 12/12 with ownership.
- **H3 (V4 increment)**: ownership inside a ruled column header domain fixes
  the remaining 6 income cells and gives 25/25 page-4 labels with 0 page-4
  regressions. Outside page 4 it adds one regression (`p07-text-003`, IBAN);
  restrict the rule to ruled table columns.
- **H4 (V5)**: an instruction/paragraph guard adds 0 fixes on the clusters.
  The page-4 paragraph cells are already claimed by the header; the page-6
  far-left caption is not an admissible candidate in the current cost model.
- **H5 (clean-text baseline)**: the lab model on the PDF text layer fixes 4 of
  the 5 page-6 wrong labels (`p06-chk-005`, `p06-mult-001`, `p06-chk-013`,
  `p06-chk-015`). This measures the potential of product-side OCR line hygiene
  (glyph strip, question-tail split, instruction/caption split), not of the
  association rules.
- **H6 (baseline)**: the `ja`/`nein` option words are used correctly by the lab
  model, fixing `p04-chk-037` (+1).

### Graph module

Not used. The 46 errors are explained by column/row caption ownership, guidance
line roles, units and detection gates. No cross-field inference beyond the
existing capacitated assignment is justified, and nothing was activated.

## 8. Prioritized fix plan

| Priority | Rule | Fields | Measured potential | Guard / condition |
| --- | --- | --- | --- | --- |
| P1 | caption-stack completion (H1: bracket-hyphen, long compound tail, unit line) | p04-numb-001, p04-numb-002, p04-numb-003, p04-numb-004, p04-numb-005, p04-numb-006, p04-numb-007, p04-numb-008, p04-numb-009, p04-numb-010, p04-numb-011, p04-numb-012 | {"fixed": 12, "regressions": 0, "scope": "page 4 amount column", "variant": "V1_header_stack"} | unit join only for a pure unit line; single-word tail must be all lowercase/alphabetic |
| P2 | guidance-list header region + abbreviation heading + header ownership (H2+H3) | p04-text-001, p04-text-003, p04-text-004, p04-text-006, p04-text-007, p04-text-009, p04-text-010, p04-text-012, p04-text-013, p04-text-015, p04-text-016, p04-text-018 | {"fixed": 12, "regressions": 0, "scope": "page 4 income-type column", "note": "8 fixed by H2 alone; 12 with H3 ownership"} | ownership only inside ruled table columns |
| P3 | OCR option-line hygiene (H5) | p06-chk-005, p06-chk-013, p06-chk-015, p06-mult-001 | {"fixed": 4, "regressions": 0, "scope": "page 6 wrong labels", "basis": "clean PDF text baseline vs product OCR labels"} |  |
| P4 | option-pair ownership (H6) | p04-chk-037 | {"fixed": 1, "regressions": 0, "scope": "page 4 checkbox row"} |  |
| P5 | prototype recovery of reachable cells | p06-numb-002, p06-text-003 | {"recovered": 2, "scope": "page 6 missing fields", "condition": "prototype IoU 0.52, gate pass"} |  |
| P6 | narrow value-cell band split | p06-numb-003, p06-numb-004, p06-numb-005, p06-numb-006, p06-numb-007, p06-numb-009, p06-numb-010, p06-numb-011, p06-numb-012, p06-numb-013, p06-numb-014, p06-text-001 | {"recovered": 0, "scope": "page 6 missing fields", "prototypeIoU": "0.28-0.46", "blankBandRatio": "0.36-0.56 vs gate 0.55"} |  |
| P7 | wide-row shared caption | p06-numb-001 | {"fixed": 0, "scope": "page 6 wrong label", "note": "needs a same-row far-left caption relation; the current model has no admissible candidate"} |  |
| P8 | signing-block split and type (page 8) | p08-text-002, p08-text-003, p08-text-001 | {"recovered": 0, "typeFix": 1, "scope": "page 8", "note": "oversized multiline suggestion spans caption + Ort/Datum + writing line; prototype finds no candidate; p08-text-001 is a date/text type mismatch with a correct label"} |  |

Priorities are ordered by measured fixes per unit of risk:

1. **P1** is the largest zero-regression lever: 12 page-4 amount labels.
2. **P2** completes the page-4 table: 12 income labels (8 without ownership,
   12 with it).
3. **P3** fixes 4 of 5 page-6 wrong labels with OCR-line hygiene.
4. **P7/P8** detection work: 2 fields are already recoverable by the existing
   prototype; 12 need a new in-cell band split and 2 page-8 fields need a
   signing-block split.
5. **P6** (`p06-numb-001`) needs a wide-row far-left caption relation that the
   current model does not have; it measures 0 until that relation exists.

## 9. Risks and what not to do

- Do not port the lab solver wholesale. V4 regresses 13 product-correct fields
  against the product, including `p08-text-001` (`Ort, Datum` → no label)
  inside the page-8 cluster and 12 fields on other pages.
- Restrict header ownership to ruled table columns; without that guard it can
  override a legitimate same-column caption.
- Keep H1 rule (a) to all-lowercase/all-alphabetic single words; otherwise
  `p06-chk-011` (`Garage/Stellplatz/Carport`) regresses.
- Detection statements are lab-only; the product detector and filters are
  unchanged.

## 10. Reproduce

```
runtime: run-tscn02hu/tmp/venv311-fex09c/bin/python  (rapidfuzz, numpy, scipy, opencv)
variants: reports/fex-de/2026-12-07-cluster-page68-lab.py \
  <wohngeld-run.json> <field-gt-v3.json> <Wohngeldantrag.pdf> <out.json>
detection: reports/fex-de/2026-12-07-cluster-page68-detect.py \
  <wohngeld-run.json> <field-gt-v3.json> <Wohngeldantrag.pdf> <out.json> <raster_dir>
```

Machine-readable evidence, including every per-field entry and all variant
scores: `reports/fex-de/2026-12-07-cluster-page68.json`.
