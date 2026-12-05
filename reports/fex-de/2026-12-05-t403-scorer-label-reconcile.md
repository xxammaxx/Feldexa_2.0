# T403 scorer label association — reconcile the 30 nearest-line artifacts

| Field | Value |
|---|---|
| Task | reconcile the 30 alleged scorer nearest-line artifacts (FEX-DE-09A follow-up) |
| Worktree | `worktrees/fex-de-scorer-reconcile`, branch `fex-de-scorer-reconcile`, base `1baae77` |
| Run | `reports/t403/run-20261204-combined-typefix2` (361 candidates; 201 matched / 105 mismatched / 55 unlabeled) |
| Scorer | `tools/metrics/wohngeld_qualification.dart` |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Change scope | scorer only; no GT, threshold, product prediction or Android change |

## 1. Verdict

The inventory's 30-record `scorer_nearest_line` claim is **confirmed for 29 records and
refuted for 1** (`s_p5_0010`). The general bug is real: the scorer compares the
product label with the single Euclidean-nearest PDF text line. On this form that
line is often a value, a unit, a same-row option of another field, a diagonal
token, or a private-use glyph. The fix keeps every legacy match and adds a
row/column caption-block fallback. It does not recover any of the 56 product
label/OCR errors or the 2 detector false positives.

The fix also recovers 10 of the 18 records the inventory attributes to GT defects,
because the official scorer is GT-independent and those product labels exactly
match the printed caption block. This is not a GT change. Eight GT-defect records
remain mismatched (section 5).

## 2. Old / new metrics

Both runs use the same run JSON, PDF, checkbox GT and thresholds. The old metric is
byte-identical to the committed official `wohngeld-qualification.json`.

| Metric | Old (nearest line only) | New (caption-block fallback, scorer v2) |
|---|---:|---:|
| suggestions | 361 | 361 |
| labeled | 306 | 306 |
| label coverage | 0.847645 | 0.847645 |
| matched | 201 | **240** |
| mismatched | 105 | **66** |
| noSource | 0 | 0 |
| label accuracy | 0.656863 | **0.784314** |
| verdict | FAIL | FAIL |

The verdict stays FAIL because 0.784 < 0.90. Thresholds, coverage and acceptance
semantics are unchanged.

Per page (matched / mismatched):

| Page | Old | New |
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

| Type | Old | New |
|---|---:|---:|
| text | 10 | 20 |
| number | 3 | 4 |
| date | 1 | 9 |
| checkbox | 161 | 171 |
| multiline | 23 | 33 |
| signature | 3 | 3 |

Old report: `reports/fex-de/2026-12-05-t403-scorer-label-reconcile-old.json`.
New report: `reports/fex-de/2026-12-05-t403-scorer-label-reconcile-new.json`.

The official v2 numerator includes 2 known detector false positives
(`s_p4_0016`, `s_p7_0004`) that the scorer counts as matched. Removing them from
the numerator only gives the strict v2 metric: **238 / 306 = 0.777778**
(77.7778%); coverage stays 306 / 361 = 0.847645. The legacy series
**201 / 306 = 0.656863** remains historical and is reproducible only with
`--legacy-label-match`. Do not mix the two series without naming the version.

## 3. The 30 records

All 30 have a product label that matches a printed text line elsewhere; the old
rule chose another line. The new caption block matches the product label for 29.
`reference` is the independent 388-field reference (secondary cross-check only).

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

**Refuted: `s_p5_0010`.** The product label is only the parenthetical instruction
`(Falls Sie in Untermiete wohnen, geben Sie bitte nur die Quadratmeter der Räume
an, die Sie gemietet haben.)`. The field's printed primary label is
`Gesamtfläche des Wohnraums` (reference `p06-numb-001`, IoU 0.609). The inventory's
`label_gt_corrected` copied the product label, which the task forbids; the printed
form has two stacked caption lines and the product emitted only the second one.
The new scorer selects `gesamtflaeche des wohnraums` and therefore keeps the field
**mismatched**. The inventory records it as product, cause
`multiline_caption_join`. This is a product label defect, not a scorer artifact.

## 4. Additional recoveries attributed to GT defects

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

Reference labels for `s_p1_0012`, `s_p2_0026`, `s_p2_0051` and `s_p2_0052` are
truncated or carry a row suffix; the PDF text layer has the full printed caption,
which the product matches. `s_p1_0053` is a tiny checkbox; its own square is the
`männlich` option, and the reference IoU mapping points at the neighbouring `k.A.`
square.

## 5. Remaining mismatches and residual uncertainty

After the fix, 66 mismatches remain:

| Inventory owner / cause | Remaining |
|---|---:|
| product / OCR corruption | 21 |
| product / multiline caption join | 12 |
| product / cross-field label | 8 |
| product / checkbox option ownership | 6 |
| product / table column header | 6 |
| product / group heading | 3 |
| reference GT / GT defect | 8 |
| detector / spurious candidate | 2 |
| scorer / nearest line | 0 |
| total | 66 |

`s_p5_0010` is one of the 56 product records (cause `multiline_caption_join`);
the 2 detector records are `s_p2_0033` and `s_p5_0027`; no residual mismatch is
attributable to the scorer.

No product error and no detector false positive were recovered.

Eight GT-defect records stay mismatched for a concrete reason:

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

Other uncertainty:

- The caption fallback is heuristic. Constants introduced (and documented in the
  scorer): page width from `pdftotext -bbox-layout`; a line wider than
  `0.4 * pageWidth` is a group heading; a small value-token set
  (`ja`, `nein`, `m 2`, `euro`, `cent`, `k.A.`, numeric-only lines) is not a
  caption; stacked caption lines are joined when the gap is at most 12 pt above
  (8 pt for a left row caption); comparison is exact after folding, removing soft
  hyphens/private-use glyphs and collapsing whitespace.
- Because the fallback is additive, every old match stays matched. This is why
  the new count cannot regress. `--legacy-label-match` reproduces the old
  nearest-line-only metric exactly.
- The official run exports no production OCR word boxes; the PDF text layer is the
  independent word oracle. No OCR rerun was performed.
- The reference JSON is a secondary cross-check, not an official GT replacement.
  29 of the 30 labels agree with it; `s_p5_0010` differs as described.

Cross-form rerun with this code (label metrics only, empty checkbox GT; the
reviewer-side smoke suggestions, not a gate):

| Form | Pages | Labeled | Legacy matched / mismatched | Scorer v2 matched / mismatched | Accuracy old -> new |
|---|---:|---:|---|---|---|
| Wohngeld Bayern Mietzuschuss | 8 | 281 | 173 / 108 | 190 / 91 | 0.615658 -> 0.676157 |
| Justiz Beratungshilfe | 10 | 89 | 20 / 65 (+4 noSource) | 31 / 54 (+4 noSource) | 0.224719 -> 0.348315 |

The Justiz form has 10 pages while the scorer hardcodes 8, so the run also
fails the page-count checks; its label metrics still compute. Neither
cross-form is an acceptance gate.

## 6. Scorer change and tests

`_matchLabel` now calls `_nearestLineMatch` first. If it returned `matched`, the
result is unchanged. Otherwise, unless `--legacy-label-match` is set, it selects
the field's caption block:

1. checkbox/radio: same-row option line, right before left;
2. inline caption inside the field, if any;
3. nearest horizontally aligned caption above, then its stacked header block;
4. nearest vertically aligned row caption to the left.

The checkbox same-row-right branch applies the same wide-heading
(`> 0.4 * pageWidth`) and non-option numeric/unit value filters as the text
branches, so an 82-char heading or `21` cannot become a checkbox caption. In
the text branches `_buildInlineStack` and `_buildLeftStack` re-check both
filters for every stacked line, matching `_buildStackUp`.

The block is compared exactly with the product label after normalization. The
legacy flag skips steps 1-4 and returns the old result.

The 7 label-association tests cover: text caption above vs. value on the right;
checkbox same-row option vs. closer neighbour; wrong label; text wide heading;
checkbox-right 82-char wide heading; checkbox-right `21`; and the legacy flag.

Tests (all pass):

```sh
DART="$HOME/flutter/bin/dart" python3 -m unittest \
  tools.metrics.test_wohngeld_label_association -v          # 7 tests
DART="$HOME/flutter/bin/dart" python3 -m unittest \
  tools.metrics.test_wohngeld_extended_metrics \
  tools.metrics.test_wohngeld_expected_type                 # 7 tests
~/flutter/bin/dart analyze tools/metrics/wohngeld_qualification.dart
~/flutter/bin/dart format --output=none --set-exit-if-changed \
  tools/metrics/wohngeld_qualification.dart
```

Reproduce the two reports:

```sh
~ flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run <run>/wohngeld-run.json --pdf <run>/Wohngeldantrag.pdf \
  --checkbox-gt <run>/checkbox-gt.json --output new.json
~ flutter/bin/dart run tools/metrics/wohngeld_qualification.dart \
  --run <run>/wohngeld-run.json --pdf <run>/Wohngeldantrag.pdf \
  --checkbox-gt <run>/checkbox-gt.json --output old.json --legacy-label-match
```

The rerun legacy and v2 outputs are each byte-identical to the committed
old/new JSON, and the legacy output is byte-identical to the committed official
qualification JSON.
