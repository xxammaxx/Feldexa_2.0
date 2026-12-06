# T403 OCR-word diagnostics and caption flow (2026-12-06)

Branch `fex-de-textmissing`. Test-only OCR diagnostics plus a generic
caption-flow fix in FieldTyping. No scorer, GT or threshold change.

## 1. OCR-word reconstruction evidence

The integration test now runs the production ML Kit adapter on all 8 pages at
200 dpi and stores the control lines under `ocrDiagnostics` in the run file
(test-only; the analysis and export paths are unchanged).

Page index 3 (the Euro amount column) control OCR contains the complete printed
header, including:

```
Höhe der (Brutto-)            x296 y122
Einnahmen bzw.                x296 y131
der / rpositiven Ein-         x296 y140, one line box inflated to h=14.4
(erhöhte Werbungs-            x296 y158
kosten und Kinder-            x296 y168
betreuungskosten              x296 y179
ggf. bitte auf geson-         x296 y187
dertem Blatt)                 x296 y197
- in Euro -                   x316 y221
```

So ML Kit can read the header at 200 dpi on the raw raster. The production
analysis path nevertheless labels the rows above with a partial header and
leaves the three Euro cells unlabeled. The loss is in the production analysis
path (masked OCR input / line set passed to typing), not in ML Kit's capability.

## 2. Caption-flow fix (generic, tested)

Two general OCR-segmentation artifacts were fixed in `FieldTyping`:

- a line box inflated across a neighbouring row keeps its display rect but uses
  its word-union rect for caption-chain flow;
- a caption ending in a short abbreviation (`bzw.`, `ggf.`, `ca.`) continues on a
  lowercase line;
- a hyphen before closing punctuation (`(Brutto-)`) continues on the next line.

Test: `caption_flow_word_union_test.dart` 3/3 (inflated merged line joins a full
stacked header; a sentence period still terminates; a bracket-dash continuation
keeps its closing bracket). Field-typing, typography and caption suites pass
(76/76 together).

**Product effect on T403: neutral.** The captionfix E2E run
`run-20261206-textmissing-captionfix` has the same 323 suggestions, 311 labeled,
258 correct and 0 label diffs against the previous product run. The three Euro
cells remain unlabeled. The fix is a general safeguard, not a T403 gain.

## 3. Remaining false negatives (after the 36 recovered)

Of the 35 still missing after the lab reconstruction:

| Cause | Count |
|---|---:|
| no prototype candidate | 16 (text 14, multiline 1, number 1) |
| prototype candidate but weak geometry (IoU 0.28-0.46) | 13 (numbers on the page-6 table) |
| candidate filtered for another reason | 4 (page-5 numbers, IoU 0.70) |
| blank-ratio gate rejected | 2 (0.48 / 0.42) |

The page-6 number column needs a row-aware cell band, not the generic blank
ratio. The no-prototype text cells (Vorname, Staatsangehörigkeit, Telefon, page
8) need the OCR-word/cell path.

## 4. Four false additions

Large blank areas/strips on pages 1, 4, 6; all lack a trustworthy field caption.
Text-role gating is required before activation.

## 5. Next

1. Dump the **production analysis** LabelObservations (not the control OCR) for
   page 4 to locate where the header lines are lost.
2. Use OCR words for the page-6 number-cell row bands.
3. Keep the reconstruction lab-only; architecture review before any post-OCR
   product stage.


## Review and hardening

First independent review found two blockers: the bracket-dash join could delete
the closing bracket, and the ownership report's counts/classes were wrong. Both
were fixed:

- `_endsWithDash` is raw-dash only for text joining; `_continuesWithDash`
  (bracket-tolerant) is used only for chain eligibility. A test pins
  `(Brutto-)` + `einnahmen der` -> `(Brutto-) einnahmen der`.
- `_flowRect` activates only for inflated line boxes (word union < 0.85 x line
  height); chain selection uses the same flow geometry.
- The ownership report now records 48 wrong canonical labels: 5 partial, 7
  sibling, 5 page-4 table fragments, 27 unrelated, 4 other/instruction. The
  near-term target is the 7 sibling cases (74/115 = 64.3%).

Post-review tests: 76/76 (field typing, typography, caption flow); `dart
analyze` clean. The T403 product effect remains neutral (0 label diffs).

Report traceability: `wrong_label_pairs.json` has 48 entries and the script
classes them 6 partial + 3 other; the report re-buckets `p07-mult-002`
(instruction fragment) from partial to other, so the table reads 5 partial +
4 other/instruction for the same 48 entries.
