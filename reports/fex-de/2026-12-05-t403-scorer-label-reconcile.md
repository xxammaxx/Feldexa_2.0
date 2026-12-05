# T403 scorer label association — reconcile the 30 nearest-line artifacts (v2)

| Field | Value |
|---|---|
| Task | reconcile the 30 alleged scorer nearest-line artifacts (FEX-DE-09A/09D follow-up) |
| Worktree | `worktrees/fex-de-scorer-reconcile`, branch `fex-de-scorer-reconcile`, base `1baae77` |
| Run | `reports/t403/run-20261204-combined-typefix2` (361 candidates; 201 matched / 105 mismatched / 55 unlabeled) |
| Scorer | `tools/metrics/wohngeld_qualification.dart` (scorer v2 label association) |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Change scope | scorer only; no GT, threshold, product prediction or Android change |
| Review | `reports/fex-de/2026-12-05-scorer-reconcile-REVIEW.md`; conditions applied in this revision |

## 1. Verdict

The inventory's 30-record `scorer_nearest_line` claim is **confirmed for 29 records and
refuted for 1** (`s_p5_0010`). The general bug is real: the scorer compared the
product label with the single Euclidean-nearest PDF text line. On this form that
line is often a value, a unit, a same-row option of another field, a diagonal
token, or a private-use glyph.

Scorer v2 keeps every legacy match and adds a row/column caption-block fallback.
It does not recover any of the 56 residual product records, the 8 reference-GT
records or the 2 detector false positives.

The review conditions are applied:

- the checkbox same-row-right branch now applies the wide-heading filter and a
  non-option numeric/unit value-token filter (keeps `ja`/`nein`/`k.A.` as valid
  option words);
- `_buildInlineStack` and `_buildLeftStack` re-check the same filters on stacked
  additions;
- the residual 66 split is corrected to **56 product / 8 reference_gt / 2 detector /
  0 scorer**;
- this report states the official and strict owner-facing numbers separately.

## 2. Old / new / strict metrics

Both runs use the same run JSON, PDF, checkbox GT and thresholds. The legacy run is
byte-identical to the committed official `wohngeld-qualification.json`.

| Metric | Legacy | Scorer v2 official | Scorer v2 strict |
|---|---:|---:|---:|
| suggestions | 361 | 361 | 361 |
| labeled | 306 | 306 | 306 |
| label coverage | 0.847645 | 0.847645 | 0.847645 |
| matched | 201 | **240** | **238** |
| mismatched | 105 | **66** | **68** |
| noSource | 0 | 0 | 0 |
| label accuracy | 0.656863 | **0.784314** | **0.777778** |
| verdict | FAIL | FAIL | FAIL |

- **Official 240/306 = 0.784314** is the scorer v2 caption-block metric.
- **Strict 238/306 = 0.777778** removes the 2 matched detector false positives
  (`s_p4_0016`, `s_p7_0004`) from the numerator only, following the review's
  owner-facing convention. If both are removed from the denominator too,
  238/304 = 0.782895. The conservative 90% gap is 12.22 pp.
- **Legacy 201/306 = 0.656863**, reproducible with `--legacy-label-match`.
- Correction size: +39 matched, +0.127451 (12.7451 pp), all from the 29 scorer
  records and 10 inventory-GT records. No product or OCR label changed.

The verdict stays FAIL because both official and strict accuracy are below 0.90.
Thresholds, coverage and acceptance semantics are unchanged.

Per page (matched / mismatched):

| Page | Legacy | v2 official |
|---|---:|---:|
| 1 | 24 / 13 | 29 / 8 |
| 2 | 25 / 42 | 40 / 27 |
| 3 | 34 / 12 | 40 / 6 |
| 4 | 53 / 15 | 53 / 15 |
| 5 | 31 / 13 | 44 / 0 |
| 6 | 16 / 6 | 16 / 6 |
| 7 | 14 / 2 | 14 / 2 |
| 8 | 4 / 2 | 4 / 2 |

By type (matched):

| Type | Legacy | v2 official |
|---|---:|---:|
| text | 10 | 20 |
| number | 3 | 4 |
| date | 1 | 9 |
| checkbox | 161 | 171 |
| multiline | 23 | 33 |
| signature | 3 | 3 |

Old report: `reports/fex-de/2026-12-05-t403-scorer-label-reconcile-old.json`
(SHA-256 `29f252e84d75b68eff7b548b50b40dcaf711a69f4041b22e4d56e11e8a10f18d`).
New report: `reports/fex-de/2026-12-05-t403-scorer-label-reconcile-new.json`
(SHA-256 `428d1f65eebd95ef1d5cf044af32319445ea1280624476097665348ec4f95434`).

## 3. The 30 records

All 30 have a product label that matches a printed text line elsewhere; the old
rule chose another line. The new caption block matches 29. `reference` is the
independent 388-field reference (secondary cross-check only).

| Field | Page | Type | Product label | Reference label | Old nearest line | New caption block |
|---|---|---:|---|---|---|---|
| `s_p0_0016` | p1 | checkbox | 'geschieden' | 'geschieden' | 'nichteheliche Lebensgemeinschaft' | 'geschieden' |
| `s_p0_0017` | p1 | checkbox | 'verwitwet' | 'verwitwet' | 'nichteheliche Lebensgemeinschaft' | 'verwitwet' |
| `s_p0_0018` | p1 | checkbox | 'eingetragene Lebenspartnerschaft' | 'eingetragene Lebenspartnerschaft' | 'ledig' | 'eingetragene lebenspartnerschaft' |
| `s_p0_0019` | p1 | checkbox | 'nichteheliche Lebensgemeinschaft' | 'nichteheliche Lebensgemeinschaft' | 'getrennt lebend' | 'nichteheliche lebensgemeinschaft' |
| `s_p1_0004` | p2 | text | 'Staatsangehörigkeit' | 'Staatsange / hörigkeit' | 'den Person' | 'staatsangehoerigkeit' |
| `s_p1_0007` | p2 | date | 'Geburtsdatum, Geburtsort' | 'Geburtsdatum, / Geburtsort' | 'divers' | 'geburtsdatum, geburtsort' |
| `s_p1_0013` | p2 | date | 'Geburtsdatum, Geburtsort' | 'Geburtsdatum, / Geburtsort' | 'divers' | 'geburtsdatum, geburtsort' |
| `s_p1_0018` | p2 | date | 'Geburtsdatum, Geburtsort' | 'Geburtsdatum, / Geburtsort' | 'divers' | 'geburtsdatum, geburtsort' |
| `s_p1_0023` | p2 | multiline | 'Name, Vorname, ggf. Geburtsname' | 'Name, Vorname, / ggf. Geburtsname' | 'divers' | 'name, vorname, ggf. geburtsname' |
| `s_p1_0024` | p2 | date | 'Geburtsdatum, Geburtsort' | 'Geburtsdatum, / Geburtsort' | 'divers' | 'geburtsdatum, geburtsort' |
| `s_p1_0026` | p2 | text | 'Staatsangehörigkeit' | 'Staatsange / hörigkeit' | 'k.A.' | 'staatsangehoerigkeit' |
| `s_p1_0029` | p2 | date | 'Geburtsdatum, Geburtsort' | 'Geburtsdatum, / Geburtsort' | 'weiblich' | 'geburtsdatum, geburtsort' |
| `s_p1_0035` | p2 | date | 'Geburtsdatum, Geburtsort' | 'Geburtsdatum, / Geburtsort' | 'divers' | 'geburtsdatum, geburtsort' |
| `s_p1_0037` | p2 | text | 'Staatsangehörigkeit' | 'Staatsange / hörigkeit' | 'k.A.' | 'staatsangehoerigkeit' |
| `s_p1_0068` | p2 | checkbox | 'ja' | 'ja' | 'ja \uf034' | 'ja' |
| `s_p2_0034` | p3 | checkbox | 'ja' | 'ja' | 'ja \uf034' | 'ja' |
| `s_p4_0018` | p5 | multiline | 'Name, Vorname' | 'Name, Vorname' | '\uf034' | 'name, vorname' |
| `s_p4_0020` | p5 | text | 'Pflegegrad' | 'Pflege / grad' | 'entschädigungsgesetzes' | 'pflegegrad' |
| `s_p4_0026` | p5 | multiline | 'Name, Vorname' | 'Name, Vorname' | '\uf034' | 'name, vorname' |
| `s_p4_0027` | p5 | text | 'Schwerbehinderung (Grad der Behinderung)' | 'Schwer / behinderung' | 'in Kurzzeitpflege' | 'schwerbehinderung (grad der behinderung)' |
| `s_p4_0028` | p5 | text | 'Pflegegrad' | 'Pflege / grad' | 'in Kurzzeitpflege' | 'pflegegrad' |
| `s_p4_0037` | p5 | multiline | 'Wenn ja, für welches Kind? (Name, Vorname)' | 'Wenn ja, für welches Kind? (Name, Vorname)' | '21' | 'wenn ja, fuer welches kind? (name, vorname)' |
| `s_p4_0039` | p5 | multiline | 'Wenn ja, für welches Kind? (Name, Vorname)' | 'Wenn ja, für welches Kind? (Name, Vorname)' | '21' | 'wenn ja, fuer welches kind? (name, vorname)' |
| `s_p4_0044` | p5 | multiline | 'Wenn ja, wer? (Name, Vorname)' | 'Wenn ja, wer? / (Name, Vorname)' | '\uf034' | 'wenn ja, wer? (name, vorname)' |
| `s_p4_0045` | p5 | date | 'An wen? (Name, Vorname, Geburtsdatum, Anschrift)' | 'An wen? (Name, Vorname, Geburtsdatum, Anschrift)' | 'schaftsverhältnis' | 'an wen? (name, vorname, geburtsdatum, anschrift)' |
| `s_p4_0049` | p5 | multiline | 'Wenn ja, wer? (Name, Vorname)' | 'Wenn ja, wer? / (Name, Vorname)' | '\uf034' | 'wenn ja, wer? (name, vorname)' |
| `s_p4_0050` | p5 | date | 'An wen? (Name, Vorname, Geburtsdatum, Anschrift)' | 'An wen? (Name, Vorname, Geburtsdatum, Anschrift)' | '\uf034 Liegt eine notariell beurkundete Unterhaltsvereinbarung, ein Unterhaltstitel (z. B.' | 'an wen? (name, vorname, geburtsdatum, anschrift)' |
| `s_p4_0051` | p5 | text | 'Verwandtschaftsverhältnis' | 'Verwandt / schaftsverhältnis' | '\uf034 Liegt eine notariell beurkundete Unterhaltsvereinbarung, ein Unterhaltstitel (z. B.' | 'verwandtschaftsverhaeltnis' |
| `s_p4_0052` | p5 | number | 'Monatlicher Betrag (in Euro)' | 'Monatlicher Be / trag (in Euro)' | 'ja' | 'monatlicher betrag (in euro)' |
| `s_p5_0010` | p6 | number | '(Falls Sie in Untermiete wohnen, geben Sie bitte nur die Quadratmeter der Räume an, die Sie gemietet haben.)' | 'Gesamtfläche des Wohnraums' | 'm 2' | 'gesamtflaeche des wohnraums' |

**Refuted: `s_p5_0010`.** Product label is only the parenthetical instruction
`(Falls Sie in Untermiete wohnen, geben Sie bitte nur die Quadratmeter der Räume
an, die Sie gemietet haben.)`. The field's printed primary label is
`Gesamtfläche des Wohnraums` (reference `p06-numb-001`, IoU 0.609). The inventory
owner is **product**, cause `multiline_caption_join`; the product emitted only the
secondary instruction line. The inventory's `label_gt_corrected` copied the product
label, which the task forbids. Scorer v2 selects `gesamtflaeche des wohnraums` and
keeps the field **mismatched**. This is a product partial-label defect, not a
scorer artifact.

## 4. Additional recoveries attributed to inventory GT defects

These 10 records are classified `reference_gt`/`gt_label_defect` by the inventory,
but their product labels exactly match the printed caption block. The official
scorer never reads the task GT, so the old nearest-line rule was the only reason
they were mismatched. Recovering them is not a GT change.

| Field | Page | Type | Product label | Reference label | Old nearest line | New caption block |
|---|---|---:|---|---|---|---|
| `s_p0_0009` | p1 | checkbox | 'männlich' | 'männlich' | 'weiblich' | 'maennlich' |
| `s_p1_0012` | p2 | multiline | 'Name, Vorname, ggf. Geburtsname' | 'Name, Vorname,' | 'divers' | 'name, vorname, ggf. geburtsname' |
| `s_p1_0015` | p2 | text | 'Staatsangehörigkeit' | 'Staatsange / hörigkeit' | 'k.A.' | 'staatsangehoerigkeit' |
| `s_p1_0031` | p2 | checkbox | 'männlich' | 'männlich' | 'weiblich' | 'maennlich' |
| `s_p1_0053` | p2 | checkbox | 'männlich' | 'k.A.' | 'weiblich' | 'maennlich' |
| `s_p2_0018` | p3 | checkbox | 'Asylbewerberleistung' | 'Asylbewerberleistung' | 'SGB VIII' | 'asylbewerberleistung' |
| `s_p2_0026` | p3 | text | 'Wenn ja, wer? (Name, Vorname)' | 'Wenn ja wer Name Vorname' | '\uf034 Wurden Sie von der Transferleistungsbehörde (z. B. Jobcenter, Sozialamt) aufge-' | 'wenn ja, wer? (name, vorname)' |
| `s_p2_0027` | p3 | multiline | 'Genaue Bezeichnung der Leistungsart' | 'Genaue Bezeichnung der Leistungsart' | '\uf034 Wurden Sie von der Transferleistungsbehörde (z. B. Jobcenter, Sozialamt) aufge-' | 'genaue bezeichnung der leistungsart' |
| `s_p2_0051` | p3 | text | 'Wenn ja, wer? (Name, Vorname)' | 'Wenn ja wer Name Vorname Row' | '\uf034' | 'wenn ja, wer? (name, vorname)' |
| `s_p2_0052` | p3 | multiline | 'Genaue Bezeichnung der Leistungsart' | 'Genaue Bezeichnung der Leistungsart Row' | 'Seite 3 von 8 (MZ)' | 'genaue bezeichnung der leistungsart' |

Wording qualified against reference v2: several reference labels equal the product
after normalization (`s_p0_0009`, `s_p1_0015`, `s_p1_0031`, `s_p2_0018`,
`s_p2_0027`), and `s_p1_0053` was fixed by reference v2. The recovered count is
still 10 inventory-GT records; the label is the printed caption, not a copied
product prediction.

## 5. Corrected residual split

After scorer v2, 66 mismatches remain:

| Actual owner | Count | IDs / breakdown |
|---|---:|---|
| product | **56** | 21 OCR, 12 multiline join, 8 cross-field, 6 checkbox ownership, 6 table header, 3 group heading |
| reference_gt | **8** | `s_p1_0020`, `s_p1_0040`, `s_p1_0042`, `s_p1_0046`, `s_p1_0048`, `s_p1_0051`, `s_p1_0073`, `s_p6_0019` |
| detector | **2** | `s_p2_0033`, `s_p5_0027` |
| scorer | **0** | — |
| total | **66** | |

`s_p5_0010` is in the product bucket (partial caption). `s_p2_0033` is a detector
false positive. `s_p5_0027` is also a detector false positive: its box covers the
`ja`/`nein` checkbox cell to the right of a row question, not a text field.

No product error and no detector false positive was recovered by the caption
fallback.

The 8 reference_gt records stay mismatched for concrete reasons:

- `s_p1_0040`, `s_p1_0046`: the product label matches the full header, but the
  header is more than 140 pt above the field; the caption block is not found.
- `s_p1_0051`: no printed caption block for this field; the product label is a
  section line.
- `s_p1_0020`, `s_p1_0042`: product labels contain fused leading glyphs
  (`|| männlich`, `|I männlich`), so they do not equal the plain option word.
- `s_p1_0048`: the caption selection picks a neighbouring option; the product
  label equals the printed `Staatsangehörigkeit` header, so this is a residual
  association miss.
- `s_p1_0073`, `s_p6_0019`: the inventory itself marks these unresolved; the
  caption block is a wider question/declaration, not the product's phrase.

## 6. Checkbox-right filters and RED/GREEN tests

The pre-fix branch accepted any same-row line to the right of a checkbox. Two
synthetic cases demonstrated the false-accept path: an 82-character row heading and
a bare numeric token `21`, each after a legacy mismatch.

| Test | Pre-filter scorer (`5ad8c4a`) | Fixed scorer |
|---|---|---|
| `test_checkbox_right_wide_heading_is_not_a_caption` | **FAIL** (`matched` 1, `mismatched` 0) | **OK** (`matched` 0, `mismatched` 1) |
| `test_checkbox_right_numeric_token_is_not_a_caption` | **FAIL** (`matched` 1, `mismatched` 0) | **OK** (`matched` 0, `mismatched` 1) |

The fixed branch applies `_isGroupHeading` and `_isNonOptionValueLine`.
`_isNonOptionValueLine` excludes numeric-only lines and `m 2`/`m2`/`euro`/`cent`,
but keeps `ja`, `nein` and `k.A.` as valid checkbox option words. The same filters
are re-checked when `_buildInlineStack` and `_buildLeftStack` add stacked lines;
`_buildStackUp` already did this.

The 39/240 set is unchanged by the filters: the official run still reports
240 matched / 66 mismatched. The legacy run is byte-identical to the official
qualification JSON.

Cross-form evidence: the new synthetic tests use a different page size
(612x792) from the pinned Wohngeld fixture (595x842, 8 pages). The independent
review's external checks (same-family Wohngeld Bayern 190/91, different-family
Justiz 31/54) remain the only external cross-form evidence. The scorer still
hardcodes `_expectedPageCount = 8`, so it is not yet a general cross-form gate.

## 7. Tests and analysis evidence

```sh
DART="$HOME/flutter/bin/dart" python3 -m unittest \
  tools.metrics.test_wohngeld_label_association -v          # 7 tests OK
DART="$HOME/flutter/bin/dart" python3 -m unittest \
  tools.metrics.test_wohngeld_extended_metrics \
  tools.metrics.test_wohngeld_expected_type                 # 7 tests OK
~/flutter/bin/dart analyze tools/metrics/wohngeld_qualification.dart  # no issues
```

RED evidence for the two new tests used
`WOHNGELD_SCORER=/tmp/wohngeld_pre_filter.dart` (the `5ad8c4a` scorer); both failed
with `(1, 0, 0)` as shown above. GREEN uses the fixed scorer.

Reproduce the three series:

```sh
RUN=/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/t403/run-20261204-combined-typefix2
~/flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run $RUN/wohngeld-run.json --pdf $RUN/Wohngeldantrag.pdf \
  --checkbox-gt $RUN/checkbox-gt.json --output new.json
~/flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run $RUN/wohngeld-run.json --pdf $RUN/Wohngeldantrag.pdf \
  --checkbox-gt $RUN/checkbox-gt.json --output old.json --legacy-label-match
# strict owner-facing number: 240 - 2 detector FPs (s_p4_0016, s_p7_0004) = 238/306
```

## 8. Residual uncertainty

- Caption geometry constants are form-derived: `0.4 * pageWidth` for a group
  heading; 140 pt above-caption search; 12 pt above-stack gap; 8 pt left-stack gap;
  6 pt inline-stack gap; 4/2 pt alignment tolerances. Exact full-block equality is
  the main guard.
- The 8 reference_gt records above remain mismatched; some need GT fixes, some are
  unresolved or have fused glyphs.
- The official 240 includes 2 matched detector false positives (`s_p4_0016`,
  `s_p7_0004`); the strict 238 removes them from the numerator only.
- No production OCR word boxes are available; the PDF text layer is the independent
  word oracle. No OCR rerun was performed.
- The reference JSON is a secondary cross-check, not an official GT replacement.
