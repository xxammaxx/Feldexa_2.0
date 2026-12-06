# Port spec: post-OCR recall reconstruction (T403)

Status: specification only. Nothing in this document is activated. This branch
changes only the Python lab and its evidence. The stage below is the proposed
product port; it requires independent review and a separate implementation PR.

## 1. Placement in the pipeline

Current production order per page:

```
DocumentImport -> mask -> FormFieldDetector (freeze inventory)
              -> OCR (LabelObservation list)
              -> FieldTyping.assign(candidates, observations)
              -> FieldAssembly.assemble(...)
```

`FieldTyping` guarantees output ids exactly equal to its input inventory in input
order. It must not create candidates. `RasterPageStageTask.assemble` currently
carries `candidates`, `labels`, page size and no raster (`rgba` is empty,
`width/height` are 0). The reconstruction needs raster ink, so the port adds one
explicit phase between OCR and typing:

```
detect -> OCR -> reconstruct -> assemble
```

New `RasterPageStagePhase.reconstruct` and
`RasterPageStageTask.reconstruct({pageIndex, pageWidthPt, pageHeightPt, rgba,
width, height, candidates, labels, ocrUsed, pageContrastLow})`. The driver runs
it after OCR and passes the returned amended inventory to `assemble`.

Rejected alternative: recomputing bands inside `assemble` is impossible without
changing the assemble payload to carry the RGBA raster. Keeping the raster in a
separate phase preserves the existing detect/assemble byte contracts.

## 2. Input contract

`FieldRecallReconstruction.reconstruct` receives exactly:

| Input | Type | Contract |
|---|---|---|
| raster | `Uint8List rgba`, `width`, `height` | upright page render at the detector raster; `rgba.length == 4*width*height` |
| page | `pageIndex`, `pageWidthPt`, `pageHeightPt` | finite, positive; display points after rotation |
| inventory | `List<FormFieldCandidate>` | frozen detector output, unmodified and in order |
| OCR lines | `List<LabelObservation>` | production OCR lines; rect in display points, text, confidence |
| flags | `ocrUsed`, `pageContrastLow` | passed through unchanged |

No product prediction, scorer, GT or threshold is an input. The stage never
runs OCR and never reads a fixture id.

## 3. Geometry contract

- All coordinates are page display-space points, top-left origin, no pixel
  conversion except the documented one.
- Raster edges map as `edge * pageWidthPt / widthPx` (y: `heightPt / heightPx`),
  then `FormFieldDetector.roundToEighth`, then clamp inward to the page. This is
  the existing detector convention.
- Ink map: the complement of the production `FormFieldMask` writable pixels
  after the same threshold/preprocessing, not a second binarizer. The Python
  lab currently uses `raster.binarize(gray)`; the port must pass a parity test
  (section 9) before activation. If parity fails, stop and fix the ink map; do
  not tune candidate rects against T403.
- Band geometry is computed from the ink map only. OCR rectangles are never
  used to place a band; OCR supplies caption text and role only.
- Surfaces: only `table_cell` and `multiline`.
  - Enclosed background hole sized within the existing cell limits
    (`min_cell_width_pt` 18, `min_cell_height_pt` 7, `max_cell_height_pt` 170).
  - Caption split: largest maximal blank row run below the printed caption;
    a row is blank when its ink density is <= 0.08; minimum band height 6 pt.
  - Band ink fraction <= 0.045.
  - `multiline` when cell height >= 34 pt and width >= 120 pt; otherwise
    `table_cell`.
- Gates: `table_cell` blank-band height / cell height >= 0.55; `multiline`
  >= 0.50. These are the measured lab constants; changing them is a new
  experiment, not part of this port.
- Drop a band above the bottom print margin or outside the page.

## 4. Text-role gate (post-OCR)

Input: the OCR `LabelObservation` lines for the page.

1. Build deterministic caption blocks with the same grouping rules as
   `FieldTyping` (vertical rhythm, horizontal continuity, line-height
   similarity, continuation cues). The private `_buildCaptionBlocks` is
   extracted into an internal shared `CaptionBlocks` utility with no behavior
   change; a RED test pins the current grouping on a frozen fixture.
2. For a band, select the closest block above the band or at its top edge:
   vertical distance in `[-0.6 * block.height, +0.9 * block.height]`, top-edge
   variant in `[-0.5 * block.height, +0.9 * block.height]`, horizontal overlap
   >= 0.25 * min(band width, block width). Ties resolve by smaller absolute
   distance, then deterministic block order.
3. Classify the block text:
   - `unit`: only `euro`, `eur`, `€`, `cent` plus the documented stop words
     (`in`, `ca`, `circa`, `angabe`, `bitte`, `der`, `die`, `das`, `und`,
     `pro`, `je`, `zu`, `von`).
   - `instruction`: >= 8 words, or >= 90 chars with >= 5 words.
   - `header`: heading-like and <= 4 words.
   - `caption`: everything else.
4. Gate:
   - No block: suppress the candidate. The lab keeps no-caption candidates,
     but the product must not add an unlabelled band. All 40 T403 additions had
     a block, so this does not change the measured T403 result.
   - `unit`: keep ("unit-evidence").
   - `instruction` / `caption`: keep.
   - `header`: compute `bandHeight / medianBlockLineHeight`. If the block is one
     word and the ratio is >= 8.0, suppress as
     `single-word-header-over-tall-band`; otherwise keep.
5. Strict-unit (reject every unit-only candidate) is **not** part of the gate.
   It removes the two remaining T403 false additions but loses the true
   reconstructions `p06-numb-002` and `p06-text-003` (recall -0.52 pp). It stays
   a report-only variant.

## 5. Candidate schema

New library-internal factory (the constructor is private):
`FormFieldCandidate.reconstructed({required id, pageIndex, rect, kind,
surface, evidence, confidence, uncertain})`.

| Field | Value |
|---|---|
| `id` | `r_p{pageIndex}_{ordinal:04d}` (zero-based page, 1-based ordinal) |
| `pageIndex` | the reconstructed page |
| `rect` | `DisplayRect` in points, 1/8 pt, inside the page |
| `normalizedRect` | `rect` divided by page width/height, each component 0..1 |
| `kind` | `FormFieldKind.text` |
| `surface` | new evidence-only enum `reconstructedTableCell` / `reconstructedMultiline` |
| `evidence.source` | `post-ocr-reconstruction` |
| `evidence.surface` | `table_cell` / `multiline` |
| `evidence.cellRect`, `cellHeightPt`, `bandHeightPt`, `blankRatio` | measured geometry |
| `evidence.captionBlockId`, `captionText`, `captionRole`, `bandLineRatio` | role evidence |
| `evidence.gate` | `accepted` + reason |
| `confidence` | provisional 0.5, `uncertain = true` until a separate calibration |
| `fillRatio`, `inkFraction`, `componentAreaPx`, `collapsedDuplicateCount` | measured or 0; never invented |

`confidence` is deliberately neutral in the first port. A confidence model is a
separate scorer-adjacent decision and must not be tuned inside this stage.

## 6. ID, order and coordinate contracts

- Original inventory ids, rects, kinds, order and normalized rects are never
  changed, merged, replaced or renumbered.
- Output order: original inventory order first, then reconstructed candidates
  grouped per page and ordered by rounded `y`, rounded `x`, raw `y`, raw `x`,
  size, then id.
- Deterministic: same bytes in -> byte-identical output; no clock, random
  source, locale or map iteration order.
- Only page display-space points cross the boundary; no pixel rect is emitted.
- `FieldTyping` runs on the amended list and returns one assignment per id in
  the same order. `FieldAssembly` sees only the amended list.

## 7. Conflict checks

1. Against the frozen inventory: suppress if IoU >= 0.5 or containment >= 0.8
   (the detector duplicate contract).
2. Reconstructed vs reconstructed: suppress at IoU >= 0.5, keeping the higher
   surface priority (`table_cell` before `multiline`) and then the larger area.
3. Checkbox containment: suppress a band that contains the centre of any
   inventory checkbox, or that contains a checkbox at containment >= 0.8.
4. Never suppress or renumber an inventory candidate; the stage is append-only.
5. Record every suppression with a reason in `RecallReconstructionEvidence`
   (`inventory-overlap`, `reconstruction-duplicate`, `checkbox-contained`,
   `role-gate`, `no-caption`, `geometry-gate`).
6. If OCR is absent (`ocrUsed == false`) or `labels` is empty, emit an empty
   result and no candidates. Fail closed; do not throw.

## 8. Tests

RED first (each test must fail before implementation), then GREEN.

| Test | Kind | Expected |
|---|---|---|
| synthetic framed cell with printed caption and blank band | unit RED/GREEN | one candidate with the exact expected rect/id |
| inventory ids and order preserved | unit RED/GREEN | output prefix equals input list, no renumbering |
| single-word header over a band >= 8 line heights | unit negative | suppressed, reason `single-word-header-over-tall-band` |
| multi-word header over the same band | unit | kept |
| pure unit annotation over a Euro cell | unit | kept as `unit-evidence` |
| instruction/prose caption | unit | kept |
| no caption block | unit negative | suppressed, fail closed |
| inventory overlap at IoU 0.5 | unit negative | suppressed |
| checkbox inside a band | unit negative | suppressed |
| two reconstructed bands IoU >= 0.5 | unit | one kept by priority/area |
| same input replayed twice | determinism | byte-identical JSON |
| missing OCR lines | negative | empty result, no throw |
| existing `FieldTyping` grouping fixture | regression RED | grouping unchanged after extraction |
| existing field typing, assembly, caption flow suites | regression | unchanged pass counts |

Required commands before review:

```
flutter test packages/feldexa_recognition
flutter test packages/feldexa_recognition/test/caption_flow_word_union_test.dart
dart analyze packages/feldexa_recognition
python -m unittest discover -s tools/research/recognition_optimizer/tests
```

The Python lab tests are already green (9/9 for this driver, 276 total with 2
skipped). The Dart RED tests are added by the port PR, not by this lab branch.

## 9. Ink-map parity gate (blocking)

Before the Dart stage may be enabled:

1. Render T403 page 4 at 200 dpi exactly as the detector does.
2. Run `tools/research/info_loss/bridge/mask_bridge.dart` to obtain the
   production field mask and text mask.
3. Build the port's ink map from the mask complement.
4. Compare every one of the 40 T403 lab bands: rect edges must match the Python
   raster within 1/8 pt, and the blank ratio within 0.01.
5. Any mismatch is a blocker. Do not adjust thresholds to fit T403.

The Python lab cannot be the product's ink source; it is the reference for the
geometry contract only.

## 10. E2E comparison plan (exact)

Build flag: `--dart-define=FEX_DE_RECALL_RECONSTRUCTION=0|1`, default 0.

Device binding: emulator only, explicit serial `emulator-5554`, standard AVD
`T025_Pixel7_API35_KVM_20261115`. Never the physical S23.

Runs, same fixture and driver:

```
T403_RUN_DIR=<run-off>  tools/android/t403_drive_wohngeld_qualification.sh   # flag 0
T403_RUN_DIR=<run-on>   tools/android/t403_drive_wohngeld_qualification.sh   # flag 1
```

Record for both runs: `TEST_EXIT`, `MARKERS_COMPLETE`, `SCORING_EXIT`,
`LABEL_GATE`, artifact page count and AcroForm absence, `PLACEMENT:PROVEN`,
`EXPORT_VALUES:PASS`, `STATIC_GATES:analyze/format`, privacy checks, and
`RESULT`. The unchanged label gate is expected to stay FAIL at 82.96 % until the
separate label work lands; it is not a reconstruction regression signal.

Field comparison against the v3 GT
(`fex-de-t403-gt-full:.../2026-12-05-t403-gt-full-v3/field-gt-v3.json`,
sha256 `2411a3b7...0994`) at IoU >= 0.5:

| | Predictions | TP | FP | FN | R | P | F1 |
|---|---:|---:|---:|---:|---:|---:|---:|
| expected, flag 0 | 323 | 317 | 6 | 71 | 81.70 % | 98.14 % | 89.17 % |
| expected, flag 1, conservative gate | 361 | 353 | 8 | 35 | 90.98 % | 97.78 % | 94.26 % |
| expected delta | +38 | +36 | +2 | -36 | +9.28 pp | -0.36 pp | +5.09 pp |

Exact acceptance checks:

1. No existing correct suggestion is lost: every flag-0 TP id is still a TP.
2. Existing suggestion ids, rects and labels are unchanged; new ids are only
   `r_p*`.
3. Field precision with the flag on is >= 97.0 % on T403.
4. The four lab additions appear as the same four candidates; the conservative
   gate removes the page-1 and page-4 false additions and keeps the two page-6
   Euro bands (expected 2 FP at IoU 0.456/0.457).
5. Export, placement, value and static gates are identical; no new privacy
   finding.
6. Cross-form development families (Bafoeg, Buergergeld) show no precision drop
   above 0.5 pp and no lost TP. Cross-form failure blocks activation.
7. Independent review PASS and owner approval. Neither is claimed here.

## 11. Activation gate

Do not enable the stage from this spec. Activation requires: ink-map parity,
Dart RED/GREEN, T403 flag-on E2E with the checks above, cross-form runs,
independent review, and an explicit owner decision. The graph solver stays off.
