# FEX-DE-SCAN-NARROW — narrower scan-quality fix for the Wohngeld regression

| Field | Value |
|---|---|
| Task | `FEX-DE-SCAN-NARROW` |
| Status | **DONE** (parent runs the fresh Wohngeld E2E and decides merge) |
| Branch | `fex-de-scan-narrow` |
| Base | `3da352e` (origin/main, contains label-words PR #466) |
| Code commit | `8b00f9d` |
| Report commit | follows on the branch |
| Worktree | `run-tscn02hu/worktrees/fex-de-scan-narrow` |
| Provider | `deepseek/deepseek-v4-flash` |
| Product code | detector sliver guard; mask underline centre probe (no bridge change) |

## Result

The real-form regression is removed without losing the safe part of the scan work.
The constrained border-sliver rule is kept and now applies only to a candidate
that is large enough to be a real field interior; a small printed fragment keeps
its full interior-ink measurement. `lineGapBridgePx` stays **2** on this branch
(the 4 px widening is not ported). On the eight Wohngeld pages the fixed detector
reproduces the baseline candidate set **exactly** (same count and same rectangles
on every page), while a 1 degree rotated framed field and a 1-2 px centre dropout
still recover their fields.

## 1. Attribution on the real Wohngeld fixture

The combined run `ea56f53 + d0f3eea` produced 373 suggestions vs the 337 baseline;
the 36 extras are 30 text and 6 checkbox candidates, short side 7.1-12.5 pt,
area 56-252 pt^2, 18 of them on page 6. They are the white gaps inside the small
printed stacked-document pictogram in the left column (x ~ 40-48 pt), not fillable
areas.

The PDF was rendered at the production 200 dpi (1654 x 2339 px per page) and the
production mask/detector ran offline on all eight pages. The offline baseline is
339 candidates, two more than the emulator's 337 (Poppler vs PDFium raster); the
relative comparison is the evidence.

| Configuration | Candidates (8 pages) | Delta | Emulator extras reproduced (IoU >= 0.5) |
|---|---:|---:|---:|
| baseline (bridge 2, no sliver rule) | 339 | 0 | 0 / 36 |
| bridge 4 only | 342 | +3 | 0 / 36 |
| sliver rule only (bridge 2) | 358 | +19 | 18 / 36 |
| sliver rule + bridge 4 (`d0f3eea`) | 369 | +30 | 20 / 36 |
| **narrow fix (guard + bridge 2)** | **339** | **0** | **0 / 36** |
| guard + bridge 4 (control) | 350 | +11 | — |

Per page the narrow fix and the baseline are identical: 38, 70, 53, 76, 53, 29,
14, 6 candidates. The exact candidate rectangle set is equal on every page
(0 added, 0 lost).

Conclusions:

1. **The border-connected ink exclusion is the cause.** It adds 19 candidates on
   its own and 30 together with the bridge; it reproduces 18-20 of the 36 emulator
   extras exactly (IoU 0.9-1.0 on most of them).
2. **The 2 -> 4 px bridge is not needed for the fix.** Alone it reproduces none of
   the 36 extras, but it still perturbs real-form candidates (+3 alone, +11 with
   the guard). It is therefore reverted by not porting it.
3. The remaining 16 emulator extras are not reproduced offline because Poppler and
   PDFium rasterise differently and the emulator run also includes OCR/typing; the
   size, page distribution, and candidate class are nevertheless unambiguous.

## 2. Fix

`packages/feldexa_recognition/lib/src/form_field_detector.dart`:

- Port `frameSliverMaxThicknessPt` (3 pt) and `frameSliverMaxDepthPt` (6 pt) with
  asserts and documentation; `_borderConnectedInk` discounts only ink that is
  line-shaped (shorter raster run <= thickness) and within the depth band of the
  nearest box side.
- Add the general size guard. The band is removed from both sides, so a candidate
  must keep at least `minFieldSidePt` in both dimensions:

  ```
  frameSliverMinSidePt = 2 * frameSliverMaxDepthPt + minFieldSidePt = 18 pt
  ```

  Both bbox sides (plus one-pixel slack) must reach this value; otherwise the
  component keeps the unmodified ink measurement. A 7.5-12.5 pt glyph hole is far
  below 18 pt, so its surrounding printed strokes still count against the 12 %
  gate. A 300 x 18 pt framed field still qualifies.
- Native PDF rectangles are excluded as before.

`packages/feldexa_recognition/lib/src/form_field_mask.dart`:

- Port the underline centre probe: when the exact centre of a bridged rule is
  blank, the nearest inked pixel of the rule is used instead of dropping the
  underline. This closes the 1-2 px centre-dropout case at the retained 2 px
  bridge and is neutral on the real pages (the fixed detector matches the baseline
  rectangle set exactly).

`lineGapBridgePx` remains **2**. No form coordinates, form IDs, or form-specific
rules were added.

## 3. Tests

New file `packages/feldexa_recognition/test/scan_sliver_narrow_test.dart`
(6 tests; existing tests untouched):

| Test | RED evidence | GREEN |
|---|---|---|
| `+1 degree rotation keeps every field separable` | narrow base: 4 of 5 fields (framed field lost) | 5/5, every field IoU >= 0.5 against its rotated envelope |
| `+3 degree rotation keeps every field separable` | — (retained envelope) | 5/5 |
| `printed bars touching a frame are not a new field` | unconstrained rule (`b300e56` review): 1 field | 0 fields at 150/200/300 dpi |
| `tiny printed fragments inside a small field are not candidates` | `d0f3eea`: 1 candidate from an 8 x 12 pt field with 4 thin strokes | 0 at 150/200/300 dpi |
| `1-2 px centre dropout keeps the underline field` | narrow base: 0 fields | 1 field per gap |
| `3-4 px centre dropout stays two fragments at the narrow 2 px bridge` | — (documents the reverted bridge) | 2 fragments per gap |

## 4. Runs

| Check | Result |
|---|---|
| Recognition suite (`packages/feldexa_recognition`) | **582 passed** |
| Application suite (`packages/feldexa_application`) | **224 passed** |
| Repo guards (`python3 -m unittest discover -s tools/repo`) | **19 tests, OK** |
| `flutter analyze` | **No issues found!** (710.8 s; host I/O contention from another session's recursive `find`) |
| `dart format --output=none --set-exit-if-changed .` | **424 files, 0 changed** |

No emulator run was performed here; the parent runs the fresh Wohngeld E2E and
decides merge.

## 5. Why the real-form regression is removed

The scan-quality rule discounted border-connected thin ink in every non-native
component. In an 8-12 pt glyph hole the 6 pt depth band covers almost the whole
bounding box, so the surrounding printed strokes were subtracted and the interior
ink fell below 12 %. The candidate then passed every size, fill, and aspect gate.
The guard makes the discount conditional on the candidate retaining a real field
interior after the band is removed: observed extras are at most 12.5 pt on the
short side, so they keep the baseline measurement; real fields are at least 18 pt
and keep the rotation gain.

## 6. Limits

1. Candidates with a short side of 13-17 pt keep the baseline measurement (no
   sliver discount). This is baseline behavior, not a regression; the tested
   rotation envelope starts at 18 pt.
2. The offline attribution uses a Poppler 200 dpi raster, not PDFium. It identifies
   the causal change and predicts the baseline candidate set; the emulator E2E
   remains the acceptance gate.
3. A 3-4 px centre dropout remains two fragments at the retained 2 px bridge. This
   is intentional and pinned by a test; widening the bridge is what perturbed the
   real form (see section 1).
