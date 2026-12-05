# T403 missing simple-text labels (FEX-DE-TEXTMISSING)

Date: 2026-12-05 · Branch: `fex-de-textmissing` · Base: `c68b613`

Run: `run-tscn02hu/reports/t403/run-20261205-mask-textnorm` (EMULATOR).
Scorer: `tools/metrics/wohngeld_qualification.dart`, scorer-v2 association.

## Baseline

- 361 suggestions, 310 labelled, 256 correct: accuracy **82.58 %**, coverage **85.87 %**.
- Text type: 79 suggestions, 37 labelled (26 correct, 11 wrong), **42 unlabelled**.

## Cause breakdown of the 42 unlabelled text candidates

| Cause | Count | Evidence | Action |
|---|---:|---|---|
| Invalid candidate: private-use clipboard glyph | 36 | narrow 8.25 x 23.0 pt boxes at x ~ 42.1, each overlapping the printed `U+F034` margin icon; all pages 1-7 | not labelled |
| Invalid candidate: rotated margin stamp | 1 | 25.9 x 80.4 pt box around the rotated `Stand: Januar 2023` stamp, page 1 | not labelled |
| Shared column header, v2-unassociable | 3 | page-4 income table, empty Euro-amount cells; the 10-line column header is 280-338 pt above; v2 caption-block reach is 140 pt | not labelled |
| Fragmented writing stack | 2 | page-5 `An wen? (Name, Vorname der kindergeldberechtigten Person)` above a 3-row writing block; rows 2-3 contiguous and identical | **implemented sharing** |

A wrong label is worse than an honest unlabelled field. The Python reference solver
illustrates the risk: on the same boxes it forces `Antragsteller(in)` onto a
private-use glyph box, `- in Euro -` (a unit annotation) onto one Euro cell, and the
next row's question onto another. Those labels would raise the count and are false.

## Cross-validation with the independent v3 reference

Read-only check against `fex-de-t403-gt-full` commit `9863269`
(`2026-12-05-t403-gt-full-v3`, built from fixture text/vector evidence, not from
product predictions):

- All 37 invalid candidates are in `nonfields.json` as margin/page furniture.
- The three page-4 Euro cells are true reference fields `p04-numb-010/011/012`,
  type **number**, whose primary label is exactly the full column header. The v2
  scorer cannot reach that header, so a correct label is scored mismatched.
- The two page-5 rows are true reference fields `p05-text-007` and
  `p05-text-009` with the same primary label. This independently confirms the
  shared-caption rule.

So five labels are genuinely missing; only two are visible to the v2 association.

## Implemented rule

`FieldTyping._shareStackedWritingCaptions` in
`packages/feldexa_recognition/lib/src/field_typing.dart`.

A non-checkbox row that already owns a **single-line** caption in the `above`
position shares it with contiguous rows of the same writing stack when:

- the caption bottom is at most 40 pt above the first row;
- each next row has an x and width within 2 pt, a row gap of at most 1.5 pt and a
  height ratio of at most 1.5;
- no other caption line is printed in the row band between the caption and the row.

The rule never creates a label from nothing; it only extends an already-owned,
nearby caption across a physical writing stack. Multi-line column headers stay with
the existing table-column rule. No form vocabulary, field ids or ground truth is used.

Tests: `packages/feldexa_recognition/test/stacked_writing_caption_test.dart`
(shared stack, far caption not shared, different-sized row not shared).
RED with the call removed (rows 2-3 unlabelled); GREEN with it (3/3 pass).

## Related observations (not part of the 42)

- The two rows above the Euro cells (`s_p3_0042`, `s_p3_0047`) carry a partial
  header fragment because production OCR missed the top and bottom lines of the
  10-line column header. That is a missing-OCR cause for an already-wrong label.
- All 11 wrong text-type labels are plausible semantic captions; the v2 nearest-
  line/caption association selects a sibling stacked header or a value instead.

## Measured effect (T403, simulation on the run predictions)

| | Labelled | Correct | Accuracy | Coverage |
|---|---:|---:|---:|---:|
| Before | 310 | 256 | 82.58 % | 85.87 % |
| After | 312 | 258 | **82.69 %** | **86.43 %** |
| Delta | +2 | +2 | +0.11 pp | +0.55 pp |

Simulating the three Euro cells with the complete column header gives 313 labelled,
256 correct, **81.79 %** (-0.79 pp): the v2 association cannot confirm the far
header, so those labels are a scorer/GT limitation, not a product gain. They are not
emitted.

## Target assessment

The requested +10 correct labels cannot be reached honestly from this bucket: 37 of
the 42 are invalid candidates (symbol boxes/stamp) and 3 are correct-but-v2-
unassociable column cells. The safe, evidence-gated gain is **+2 correct labels** at
+0.11 pp accuracy, with no false labels.

## Product-port plan

1. Independent review of the rule and tests on this branch.
2. Emulator E2E on `emulator-5554` with the T403 driver; expected 361/312/258.
3. Benchmark-B is a Python-lab graph-assignment export, not the production
   FieldTyping path; this change cannot alter B, so no B rerun is needed for it.
4. Separate out-of-scope proposal: detector-level rejection of private-use-glyph
   boxes (36 T403 suggestions). FieldTyping must not remove inventory ids.
