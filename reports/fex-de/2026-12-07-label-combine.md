# T403 combined guarded label/type candidate (task `label-combine`, 2026-12-07)

| Field | Value |
|---|---|
| Task | `label-combine` |
| Branch | `fex-de-labelcombine` |
| Base | `main` `3a8b4a0` |
| Run | `reports/t403/run-20261206-main-e2e-501/wohngeld-run.json` (`7ec73324…c8377`) |
| Reference | `reports/t403/lab-fex-de-textmissing/field-gt-v3.json` (`2411a3b7…f0994`) |
| Fixture | `Wohngeldantrag.pdf` (`57f4f3f9…21463`, 8 pages) |
| Candidate | `reports/fex-de/label-combine/candidate-strict.run.json` |
| Outcome | **official qualification PASS** (334/362 = 92.27 %), field-GT 272 → **306**/365, type 285 → **356**/365, strong 7/156 → **6/161 = 3.73 %** |
| Product code | none changed |

Evidence only. No product code, scorer, ground truth or threshold was modified.
All counts were recomputed from the run and the reference, and the two label
metrics were measured with independent code: the lab reproduces the official
Dart association exactly (baseline 316/359, 43 mismatches, same ids), and the
modified run JSON was scored by `tools/metrics/wohngeld_qualification.dart`.

## 1. Result

Two candidates were built. `candidate-strict` is the shipped candidate; it has
zero label losses under both metrics (no field that was correct in the v3
comparison becomes wrong, and no field the official scorer matched becomes
mismatched).

| Metric | Baseline | candidate-strict | candidate-semantic-ownership |
|---|---:|---:|---:|
| Official qualification: matched / labeled | 316 / 359 | **334 / 362** | 331 / 362 |
| Official qualification accuracy | 88.02 % FAIL | **92.27 % PASS** | 91.44 % PASS |
| Official qualification mismatched / no-source | 43 / 0 | 28 / 0 | 31 / 0 |
| Official label coverage | 96.77 % | 97.57 % | 97.57 % |
| Field-GT label correct / 365 | 272 | **306** | 309 |
| Field-GT label wrong / 365 | 93 | 59 | 56 |
| Field-GT label fixes / losses | — | **34 / 0** | 37 / 0 |
| Type correct / 365 | 285 | **356** (97.53 %) | 356 (97.53 %) |
| Type fixes / harms | — | 72 / 1 | 72 / 1 |
| Strong-type mismatches / strong | 7 / 156 = 4.49 % | **6 / 161 = 3.73 %** | 3 / 158 = 1.90 % |
| Fully correct fields / 388 | 225 (57.99 %) | **298 (76.80 %)** | 301 (77.58 %) |
| Field-GT coverage (labeled / 365) | 353 (96.71 %) | 362 (99.18 %) | 362 (99.18 %) |

Target check: 334 matched ≥ 324 (90.25 % of 359); 334/359 = 93.04 % if the
baseline labelled denominator is held; the official scorers own denominator is
362 because three proven page-4 captions were added (coverage rises, it is not
reduced). Type 356 ≥ 352. Strong 3.73 % < 5 %.

`candidate-semantic-ownership` additionally applies the three `divers` →
`Familienstand` sibling relabels. They are GT-correct but the official
proximity association cannot reward a remote header, so three previously
matched labels become mismatched (331 instead of 334). It is kept as the
ablation that demonstrates the full 12-change inventory rule; it still passes.

## 2. Measures and predicates

### 2.1 Official qualification label metric (Dart, unchanged)

```
~/flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run reports/fex-de/label-combine/candidate-strict.run.json \
  --pdf <Wohngeldantrag.pdf> --checkbox-gt <checkbox-gt.json> \
  --output reports/fex-de/label-combine/candidate-strict-qualification.json \
  --markdown reports/fex-de/label-combine/candidate-strict-qualification.md
```

Result: `verdict=PASS suggestions=371 labels=0.923 checkboxes=1.000 cer=0.014`,
exit 0. Label accuracy 334/362, 28 mismatched, 0 no-source, strong 6/161,
checkbox 202/202, CER unchanged. The lab reproduces the same 334/362 and the
same 28 ids before the Dart run (Dart port of `_nearestLineMatch` and
`_captionBlock` in the lab).

### 2.2 Field-GT one-to-one metric (official pairing)

Greedy one-to-one, same page, IoU ≥ 0.5, highest IoU first, ties by GT index
then prediction index; label comparison uses the official `_normalizeLabel`
semantics (NFKC-equivalent fold, umlaut folding, punctuation/whitespace
collapse). 388 GT fields, 371 suggestions, 365 matched pairs, 23 unmatched GT,
6 unmatched predictions, 0 duplicate associations. Geometry is unchanged, so
the pair set is identical in every variant.

### 2.3 Types and strong gate

v3 type comparison on the 365 pairs. Strong gate is the T403 scorer rule ported
verbatim (`_expectedType`: caption contains `unterschrift` → signature;
`datum`/`geburtstag`/`ab wann`/`wann` → date; number label → number;
checkbox option word → checkbox; `text` and `multiline` are compatible).
Baseline: 156 strong, 7 mismatches (4.49 %).

## 3. Rules

The combined candidate applies four guarded families in the order
**A ownership → C clean text → B table column** (later wins) followed by
**D types**. Every family is a correction of the product run, not a re-solve:
ids, page indexes and rectangles are untouched; only `labelText` and
`proposedType` change.

### (a) A — sibling / foreign-caption ownership override

Source: `source-label-inventory-lab.py` (commit `6f50a6e`, measured
12 changed / 10 fixes / 0 losses / 7 sibling). The rule selects the field's own
caption from the PDF text layer (near header gap ≤ 140 pt and x-projection
≥ 0.45; stack continuation with ≥ 0.6 x-overlap and ≤ 12 pt vertical gap;
column fallback: widest aligned line above; inline; same-row left ≤ 15 pt;
checkbox right ≤ 60 pt / left ≤ 40 pt) and replaces the product label only when
the current label's source line is one of:

1. another checkbox's nearest right caption (`borrowed_option`);
2. an option-group header for ≥ 2 checkboxes, non-checkbox field, source > 6 pt
   away (`group_header`);
3. below the field, non-signature (`from_below`);
4. within 6 pt of another field that is > 15 pt closer than this field
   (`owned_by_other_field`).

The replacement must be caption-quality (≥ 2 chars, no trailing hyphen, not a
bare parenthetical, not punctuation only) and must not contain / be contained
by the current label. The strict variant additionally requires that the current
label is a qualification mismatch.

Measured (strict): 9 changed, 7 fixes, 0 losses; the semantic variant: 12
changed, 10 fixes, 0 losses, 3 proximity regressions (`divers`).

### (b) B — table-column caption stack + guidance header

Source: `source-cluster-page68-lab.py` (commit `a6f77e`, V1/V2/V4 measurements).
The header model is not changed; the rule is a guarded post-processing of the
product labels:

1. Caption-stack completion (H1): a hyphen before closing punctuation completes
   on the next line; a unit line (`- in Euro -`) joins the caption above at a
   gap ≤ 22 pt; a single all-lowercase, all-alphabetic word ≥ 12 chars
   continues on the next lowercase line. Blocks keep ≥ 0.55 x-overlap.
2. Guidance header (H2): a heading over a bullet list (≥ 3 bullet lines,
   band overlap ≥ 0.55, gap within `max_gap`) owns the list region; a short
   abbreviation heading (ends with `.`, last token one letter, e.g. `z. B.`) is
   heading-like.
3. Table-column signature (structural gate, **no page id**): ≥ 3 non-checkbox
   cells in one aligned column (x-band ± 2 pt, width ± 2 pt, row pitch 3–45 pt),
   header directly above, band overlap ≥ 0.55, header width < 0.4 page, header
   is a ≥ 2-line unit stack or a single-letter abbreviation heading. A
   multi-dot option token (`k.A.`) is not a heading.
4. Override only a qualification-mismatched label; add a label only to an
   unlabeled cell in a proven header domain (≥ 3 cells). The header text is the
   completed stack / heading line (hyphen joined).

Measured: the gate finds exactly the two page-4 columns (12 income cells,
header `Art der Einnahmen, z. B.`; 12 amount cells, 10-line header ending
`- in Euro -`). Strict: 13 changed (10 repaired, 3 added), 13 fixes, 0 losses,
0 proximity regressions. Full (all 24 domain cells): 24 fixes, 0 losses, but
11 proximity regressions and the qualification gate fails (305/362 = 84.25 %).

### (c) C — clean-text / OCR option-line hygiene

Source: cluster page-6 clean-text measurement (H5) plus the label-inventory
`ocr_glyph_error` cases. A repair fires **only** when the current label is a
qualification mismatch (no near printed line and no equal caption block), so a
repair cannot weaken the proximity metric. Replacement is the field's own
printed line or caption block:

- **C1 OCR variant** — normalised alphanumerics equal after stripping one
  leading character, or Levenshtein ≤ max(2, 12 % of the longer string):
  `UStudent…` → `Student/in oder Auszubildende/r`, `Jaus…` → `aus…`,
  `kA.`/`kA` → `k.A.`, `Dia` → `ja`, `SGB II` → `SGB III`, doubled `))` → `)`.
- **C2 caption-stack completion** — caption block ≤ 2 lines, the other line ends
  with a comma, the current label is inside the block:
  `Geburtsort` → `Geburtsdatum, Geburtsort`.
- **C3 merged option tail** — `vereinbart?ja` → `ja`.
- **C4 option pair** — a checkbox option word replaced by its own same-row
  option word: `nein` → `ja` (the box's own caption block).
- **C5 heading → option** — a checkbox whose label is a question / ≥ 4 words /
  > 25 chars / ends with `?` adopts its short option line: two page-1 question
  headings and two row headings → `ja`/`nein`.
- **C6 instruction → caption** — a non-checkbox label starting with
  `bitte` / `falls` / `(falls` adopts a short caption block:
  `(Falls Sie in Untermiete wohnen …)` → `Gesamtfläche des Wohnraums`.
- Checkbox fallback: the nearest printed line within 5 pt when it is an OCR
  variant (`O sonstige…` → `sonstige…`).

Option candidates must be short (≤ 8 words, ≤ 90 chars, no `?!;:`, no trailing
hyphen). Measured: 17 changed, 16 fixes, 0 losses, 17 proximity gains. The four
page-6 cases are included (`s_p5_0005`, `s_p5_0009`, `s_p5_0015`, `s_p5_0021`).

### (d) D — gate-safe type rules R8 + shipped fragment anchor

Source: `source-type-errors.py` (commit `5a1f7b0`). Shipped classifier
(`classify_r8m` + SD):

1. checkbox stays checkbox;
2. a signature caption (`Unterschrift`, `Namensangabe`, …) → signature;
3. **an existing date claim is never demoted** (gate-safe R8);
4. a date noun/question at the head (`Datum`, `Geburtsdatum`, `wann`, `ab wann`,
   `seit wann`) → date, unless a name/place/address/status role precedes it
   (`Name`, `Vorname`, `Ort`, `Geburtsort`, `Anschrift`, `Familienstand`, …);
5. measurement / amount (`Grad`, `Pflegegrad`, `…fläche`, `m²`, `qm`, `Euro`,
   `Cent`, `Höhe`, `Betrag`, `Summe`, `Miete`, `Einkommen`, `Entgelt`,
   `Zahlung`, `Anteil`, `Prozent`, …) → number;
6. unit context (empty caption under a `Euro`/`Cent`/`Prozent` column header; a
   `%` glyph at the box's right edge; width ≤ 90 pt) → number;
7. free text (`Anschrift`, `Straße`, `PLZ`, `Grund`, open
   `Wenn/Falls ja, welche(r) …`) → multiline;
8. default text.

The measurement test in step 5 is the only addition to the measured R8
classifier; without it a repaired measurement caption (`Gesamtfläche`) would
lose a baseline-correct number type. SD adds the stacked-header anchor only for
a trailing-comma header fragment (`Geburtsdatum,`), where the anchor says which
band the field is (`Geburtsort`); the displayed label stays the combined header.
The full D rule (anchor for every stacked band) reaches 358/365 on the product
labels but is **rejected**: with the labels kept combined the strong gate fails
(combined labels + full D: 359/365, 11/161 = 6.83 %).

Measured on the candidate labels: 76 type changes across 371 suggestions
(73 on matched pairs: 72 fixes, 1 harm), 356/365 correct, strong 6/161. The one
harm is `s_p2_0013` (`Wenn ja, welche Transferleistung?`, GT text, the free-text
follow-up rule makes it multiline); it is the known ambiguity from the type
report, not a label regression.

## 4. Per-rule ablation

Every row is measured on the same 365 pairs and the same 371 suggestions; label
rows keep the product types, type rows keep the product labels except the two
combined rows.

| Variant | GT correct | GT fixes | GT losses | Qualification matched/labeled | Q regressions | Type | Strong |
|---|---:|---:|---:|---:|---:|---:|---:|
| baseline | 272 | 0 | 0 | 316/359 (88.02 %) | 0 | 285 | 7/156 4.49 % |
| A sibling strict | 279 | 7 | 0 | 320/359 (89.14 %) | 0 | 285 | 7/157 4.46 % |
| A sibling semantic | 282 | 10 | 0 | 317/359 (88.30 %) | 3 | 285 | 4/154 2.60 % |
| B table strict | 285 | 13 | 0 | 316/362 (87.29 %) | 0 | 285 | 7/156 4.49 % |
| B table full | 296 | 24 | 0 | 305/362 (84.25 %) | 11 | 285 | 7/156 4.49 % |
| C clean text | 288 | 16 | 0 | 333/359 (92.76 %) | 0 | 285 | 8/161 4.97 % |
| Types R8m | 272 | 0 | 0 | 316/359 | 0 | 352 | 6/156 3.85 % |
| Types D full | 272 | 0 | 0 | 316/359 | 0 | 358 | 10/156 6.41 % **FAIL** |
| Types SD shipped | 272 | 0 | 0 | 316/359 | 0 | 352 | 6/156 3.85 % |
| Combined labels + R8m | 306 | 34 | 0 | **334/362 (92.27 %)** | 0 | 355 | 5/161 3.11 % |
| Combined labels + full D | 306 | 34 | 0 | 334/362 | 0 | 359 | 11/161 6.83 % **FAIL** |
| **Combined strict (shipped)** | **306** | **34** | **0** | **334/362 (92.27 %)** | **0** | **356** | **6/161 3.73 %** |
| Combined semantic | 309 | 37 | 0 | 331/362 (91.44 %) | 3 | 356 | 3/158 1.90 % |

The B strict label count (13) includes three label additions; they raise the
official denominator by three (359 → 362) and add no proximity match, which is
why B alone shows 87.29 % although its absolute matched count is unchanged.

## 5. Overlap and conflict resolution

Raw change sets:

- A strict 9 fields, A semantic 12, B strict 13, B full 24, C 17.
- Cross-family overlap: **A ∩ C** = `s_p0_0035`, `s_p3_0067` (both produce the
  same label: `aus sonstigen Gründen nicht erwerbstätig`, `ja`); **A ∩ B** =
  `s_p3_0001` (B wins the clean column header over A's long guidance block);
  **A ∩ B ∩ C** = none; **B ∩ C** = none.
- Within-family: B strict ⊂ B full (13 of 24); A strict ⊂ A semantic (9 of 12).
- Precedence A → C → B leaves 36 label changes: A 6, C 17, B 13. Three of the
  36 are neutral in GT: `s_p1_0045` (`erhöhen oder verringern?` → `Weitere
  Haushaltsmitglieder`, still wrong) and `s_p5_0021` (already correct under the
  comparator; the doubled `))` is punctuation-collapsed, so the change is a
  proximity gain only). `s_p3_0001` is a GT fix won by B after A's change.
- Type overlap: the type rules run once after the final labels; a label change
  can change the classifier input. The only harm (`s_p2_0013`) is not
  label-driven; the label-driven date case `s_p1_0051` is resolved by SD.

## 6. The two metrics disagree on page 4 (and how the candidate handles it)

Page 4 baseline: 80 matched pairs, 55 GT-correct labels, 25 GT-wrong, 66
official matches, 11 official mismatches. The 25 GT-wrong fields split:

- 11 official mismatches (10 table fragments + the `nein` checkbox);
- 11 official matches whose label is a nearby wrong fragment (5 amount cells
  with `- in Euro -`, 6 income cells with `Haushaltsmitglied`/`Sachleistungen`);
- 3 unlabeled amount cells.

Repairing all 25 to the true column header fixes GT (80/80) but turns 11
proximity matches into mismatches: the header is 19–395 pt above the cell and
the official association only accepts the nearest line or its own caption
block. That candidate fails the label gate (305/362 = 84.25 %). The strict
candidate therefore repairs the 11 official mismatches with the header, adds the
3 proven captions, and leaves the 11 matched-but-wrong fragments alone. Page-4
GT labels go 55 → 69/80; page-4 official accuracy moves 85.7 % → 83.75 % because
the three additions are labeled but remote, while one repaired checkbox
(`s_p3_0067`) becomes a match. The 10 repaired remote headers stay official
mismatches by construction. This is a scorer blind spot, not a label error; the
field-GT metric is the ownership KPI (inventory §5).

Residual official mismatches in the strict candidate (28):

| Class | Count | Fields |
|---|---:|---|
| Remote table header, GT-correct | 13 | `s_p3_0001/0007/0018/0029/0030/0035/0040/0041/0046/0051` + added `0052/0057/0063` |
| Scorer/GT soft-hyphen artifact, product semantically correct | 2 | `s_p1_0048`, `s_p1_0049` |
| False-positive duplicate (no GT label) | 4 | `s_p0_0036`, `s_p5_0025`, `s_p7_0003`, `s_p7_0006` |
| Remote or GT-wrong caption the proximity metric cannot repair | 9 | `s_p1_0003`, `s_p1_0014`, `s_p1_0040`, `s_p1_0045`, `s_p1_0046`, `s_p1_0050`, `s_p1_0051`, `s_p2_0044`, `s_p6_0018` |

`s_p2_0044` is a hyphen-ended option fragment; C rejects fragments, so it is
left unchanged. The four false positives are duplicate suggestions covering
checkbox pairs or the `Ort, Datum` writing lines; their labels are not changed
because neither rule proves a caption for a duplicate.

## 7. Per-field changes (candidate strict)

All 36 label changes and 76 type changes are listed field-by-field in
`reports/fex-de/2026-12-07-label-combine.json` under `candidate.labelChanges`
and `candidate.typeChanges`, with old/new label/type, the winning rule, GT
before/after and qualification before/after. Key groups:

- A (6): `s_p1_0014` `Geschlecht`→`Familienstand`; `s_p1_0050` `nein`→`Derzeit
  ausgeübte`; `s_p1_0051` `Grund für die Änderung`→`Geburtsdatum,`;
  `s_p6_0003` `Behörde)`→`Seit wann?`; `s_p6_0018` `Für wen? (Name,
  Vorname)`→`folgende/n Person/Leistungsträger (Name, Vorname, Anschrift)`;
  `s_p1_0045` neutral.
- C (17): 9 glyph/abbreviation repairs, 4 option-heading repairs, 1 option-pair,
  1 merged tail, 1 instruction caption, 1 caption-stack completion, 1 doubled
  parenthesis; page 6 contributes 4.
- B (13): 10 page-4 table fragments/units repaired, 3 unlabeled amount cells
  added; all 13 with the column header of a 12-cell domain.
- Types (76): `multiline→text` 49, `text→number` 9, `multiline→number` 9,
  `text→multiline` 6, `text→date` 3. One harm (`s_p2_0013`).

## 8. Dart port specification

Target product files (not changed in this task):
`packages/feldexa_recognition/lib/src/field_assembly.dart` (label ownership and
assembly), `packages/feldexa_recognition/lib/src/field_typing.dart` (type
classification), `packages/feldexa_recognition/lib/src/keyword_lexicon.dart`
(read-only v1 classes). A new `lib/src/label_guard.dart` may host the three
label guards; it must not import form vocabulary or page ids.

Ordering: run the guard after field assembly and before typing; then type.

1. **A ownership (`_guardedOwnership`)**
   1. Build page caption candidates from the text layer; exclude numeric/unit
      value lines, group headings wider than 0.4 page width, parenthetical
      helper lines, and (non-checkbox) a line that is another checkbox's
      nearest right caption.
   2. Non-checkbox near header: gap ≤ 140 pt, x-projection ≥ 0.45 of the
      narrower box; stack contiguous lines with ≥ 0.6 x-overlap and ≤ 12 pt
      gap; join a trailing hyphen. Else the widest aligned column header above,
      then inline, then a same-row left caption within 15 pt.
   3. Checkbox: nearest same-row right line within 60 pt (exclude numbers/units/
      group headings/prose), one hyphen continuation; else a same-row left line
      within 40 pt.
   4. Replace only when the current source line is (a) another checkbox's
      nearest right caption, (b) an option-group header for ≥ 2 checkboxes
      (non-checkbox, source > 6 pt away), (c) below the field (non-signature),
      or (d) within 6 pt of another field and > 15 pt closer to it.
   5. Never override when caption and current label contain one another, the
      caption is a punctuation fragment, shorter than 2 chars or ends with a
      hyphen.
   6. Strict mode (shipped): require the current label to fail
      `_nearestLineMatch`/`_captionBlock` (the official association).

2. **C clean text (`_repairOptionLine`)**
   1. Precondition: strict association mismatch.
   2. Normalise to alphanumerics (fold umlauts, drop everything else). If
      `a[1:]==b` or `b[1:]==a`, or Levenshtein ≤ max(2, round(0.12·maxLen)),
      replace with the printed line.
   3. Checkbox: adopt the caption block when it is a short option and one of:
      OCR variant; current label is a question/≥ 4 words/> 25 chars/ends `?`;
      both labels are option words and differ; the current label contains `?`
      and its tail is an OCR variant of the option.
   4. Non-checkbox: among the six nearest lines within 25 pt, adopt the first
      non-identical, non-hyphen-ending OCR variant. If the label starts with
      `bitte`/`falls`/`(falls` and the caption block is a short caption, adopt
      the block. If the caption block is ≤ 2 lines, the other line ends with a
      comma and the current label is inside the block, adopt the block.
   5. Option candidates: ≤ 8 words, ≤ 90 chars, no `?!;:`, no trailing hyphen.

3. **B table column (`_columnHeaderOverride`)**
   1. Build caption blocks with the continuation rules: hyphen before closing
      punctuation; unit line at gap ≤ 22 pt; single all-lowercase alphabetic
      word ≥ 12 chars followed by a lowercase line; ≥ 0.55 x-overlap.
   2. Header candidates: heading-like, ≥ 2 lines, or a short abbreviation
      heading (ends `.`, last token one letter). Exclude bullet items and unit
      lines. A guidance list of ≥ 3 bullet lines directly below extends the
      header region bottom.
   3. Domain: ≥ 3 non-checkbox fields below the region, domain band overlap
      ≥ 0.55, header width < 0.4 page; sorted by y; stop at a block boundary or
      a row-pitch break.
   4. Signature: one aligned column, x-band ± 2 pt, width ± 2 pt, row pitch
      3–45 pt; header is a unit stack (≥ 2 lines) or a single-letter
      abbreviation heading.
   5. Override only a strict-association mismatch; add a label only to an
      unlabeled field of a proven domain (≥ 3 cells). Do not touch checkboxes.

4. **D types (`_classifyCaption`, R8m + SD)**
   1. Precedence: checkbox → signature → existing date (never demote) → date
      head with role block → measurement/amount → unit context → free text →
      text. Constants are the lists in §3(d); none is a form field name.
   2. Measure labels: `…fläche`, `quadratmeter`, `qm`, `m²`, `m³` → number.
   3. SD: a trailing-comma header fragment uses the stacked-header anchor for
      the type decision only (k lines over k vertically stacked bands, gap
      ≤ 3 pt); the label stays the combined header.
   4. Do not ship full D while labels stay combined (strong gate 6.83 %).

Flags: `FEX_DE_LABEL_GUARD` (default `0` until reviewed; only the exact trimmed
`0` disables), `FEX_DE_TYPE_RULES` (default `0`), `FEX_DE_TYPE_DATE_DEMOTION`
(default `0`, must stay `0` for this candidate). Guards are fail-closed: if the
text layer or the caption block is missing, no change.

Acceptance for the port on the pinned run: field-GT ≥ 306/365 with 0 losses,
official label accuracy ≥ 90.25 % with 0 regressions, type ≥ 356/365, strong
≤ 5 %, checkbox 202/202, ids and rectangles unchanged, coverage not reduced.

## 9. RED/GREEN fixture cases

Machine-readable: `reports/fex-de/label-combine/dart-port-fixtures.json`.
Executable check: `reports/fex-de/label-combine/check-fixtures.py` (81/81
passed). One GREEN and at least one RED per rule:

| Rule | GREEN | RED |
|---|---|---|
| C1 OCR variant | `UStudent…`→`Student/in oder Auszubildende/r`; `kA.`→`k.A.`; `Dia`→`ja`; `SGB II`→`SGB III`; doubled `))`→`)` | `Geschlecht` vs `k.A.` is not a variant; instruction vs `m 2` is not a variant |
| C5 option adoption | `ja` is a short option | a question (“2 Haben Sie …?”) and a hyphen fragment are not options |
| C status guard | mismatched `Dia` → `ja` | a matched `ja` is not repaired |
| C2 caption stack | `Geburtsort` + `Geburtsdatum,` → `Geburtsdatum, Geburtsort` | a 3-line block is not a stack completion |
| B unit stack | 3 aligned cells under a unit stack → `unit_stack` | 2 cells → none |
| B column geometry | 3 aligned cells under `Art der Einnahmen, z. B.` → `abbr_guidance` | misaligned x, pitch > 45 pt, `k.A.` heading, section-wide header → none |
| B add guard | only unlabeled cells of a 12-cell domain get a header | a 2-cell domain gets no label |
| D measurement | `Gesamtfläche des Wohnraums` → number | `Garage/Stellplatz/Carport` → text |
| D date head | `Ab wann?` → date | `Name, Vorname, Geburtsdatum` and `Ort, Datum` → text |
| D date guard | product date is never demoted | full D on combined labels fails the strong gate |
| D free text | `Wenn ja, welche Transferleistung?` → multiline | — |

The checker also asserts the pinned-run invariants: baseline 272/316/359; A/B/C
fixes and 0 losses; combined 306, 334/362, 0 regressions, type 356, strong
6/161; every added label has a domain ≥ 3; no GT-correct label changes; the
candidate keeps ids, pages and rectangles and changes only `labelText` and
`proposedType`.

## 10. Risks and limits

- The official proximity metric does not reward a correct remote header; 13
  GT-correct page-4 labels remain official mismatches. Do not use the official
  label gate as the ownership KPI (inventory §5); use field-GT.
- Three `divers` sibling relabels are GT-correct but cost three proximity
  matches; they are shipped only in the semantic variant. The strict candidate
  keeps the zero-regression property.
- The type classifier still cannot separate GT `text` from `multiline` by
  geometry (52/101 text fields pass the multiline test, 6/18 multiline fields
  fail it); the shipped rules use caption semantics, and the one remaining type
  harm (`s_p2_0013`) is a deliberate free-text follow-up decision.
- The table rule is gated by a structural column signature, not by page id, but
  it was calibrated on this print edition's ruled table; the RED fixtures cover
  the degradation cases (2-cell domain, misalignment, section header).
- GT v3 keeps soft hyphens in two labels and has inconsistent repeated-header
  labels; those two official mismatches cannot be fixed by a product label
  without changing the scorer/GT (forbidden).
- The three page-4 caption additions are labels for previously unlabeled
  fields; the rule proves a 12-cell column header, but a reviewer who treats any
  label addition as coverage inflation should hold the 359 denominator: the
  candidate is then 334/359 = 93.04 %.

## 11. Assumptions and constants

- Run, reference and fixture are the pinned T403 artefacts; SHA-256 values are
  in the summary JSON.
- `359` is the official scorer's labelled denominator; `365` is the v3
  one-to-one matched-pair count. They are different denominators and are never
  mixed.
- The field-GT comparator is `_normalizeLabel`; the diagnostic `canon_label`
  (soft-hyphen removal) is used only inside the ownership rule, never for the
  reported count.
- Lab constants introduced (not product constants): OCR Levenshtein
  `max(2, 12 %)`; nearest line 25 pt / checkbox 5 pt; option ≤ 8 words and
  ≤ 90 chars; caption stack ≤ 2 lines; table domain ≥ 3 cells, x-band ± 2 pt,
  pitch 3–45 pt, header < 0.4 page, overlap ≥ 0.55; stacked anchor gap ≤ 3 pt.
- No product file, scorer, GT or threshold was modified.

## 12. Evidence and reproduction

Lab (regenerates every number and both candidate JSONs):

```
<venv>/bin/python reports/fex-de/2026-12-07-label-combine-lab.py \
  --run  reports/t403/run-20261206-main-e2e-501/wohngeld-run.json \
  --gt   reports/t403/lab-fex-de-textmissing/field-gt-v3.json \
  --pdf  reports/t403/run-20261206-main-e2e-501/Wohngeldantrag.pdf \
  --out  reports/fex-de/2026-12-07-label-combine.json \
  --candidate-dir reports/fex-de/label-combine
```

`<venv>` is `run-tscn02hu/tmp/venv311-fex09c/bin/python` (numpy/scipy/rapidfuzz;
the only external dependency is `pdftotext`). Official score and fixtures:

```
~/flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run reports/fex-de/label-combine/candidate-strict.run.json \
  --pdf <Wohngeldantrag.pdf> --checkbox-gt <checkbox-gt.json> \
  --output reports/fex-de/label-combine/candidate-strict-qualification.json
<venv>/bin/python reports/fex-de/label-combine/check-fixtures.py \
  --lab reports/fex-de/2026-12-07-label-combine-lab.py \
  --fixtures reports/fex-de/label-combine/dart-port-fixtures.json \
  --summary reports/fex-de/2026-12-07-label-combine.json \
  --run <wohngeld-run.json> --candidate reports/fex-de/label-combine/candidate-strict.run.json
```

Files:

- `reports/fex-de/2026-12-07-label-combine.md` — this report.
- `reports/fex-de/2026-12-07-label-combine.json` — inputs/hashes, ablation,
  overlap, candidate metrics, every label/type change, B additions.
- `reports/fex-de/2026-12-07-label-combine-lab.py` — the combined lab.
- `reports/fex-de/label-combine/candidate-strict.run.json` — shipped candidate.
- `reports/fex-de/label-combine/candidate-semantic-ownership.run.json` —
  full sibling-ownership variant.
- `reports/fex-de/label-combine/candidate-*-qualification.{json,md}` — official
  scorer output (PASS).
- `reports/fex-de/label-combine/baseline-qualification.{json,md}` — baseline
  scorer output (FAIL 0.880).
- `reports/fex-de/label-combine/dart-port-fixtures.json` — RED/GREEN cases.
- `reports/fex-de/label-combine/check-fixtures.py` — fixture/pinned checker.
- `reports/fex-de/label-combine/source-*.py` — the three source labs this
  branch reuses (label inventory, type errors, cluster page 6/8).
