# FEX-DE-10H — rendered-page OCR input (port + review corrections)

| Field | Value |
|---|---|
| Task | `FEX-DE-10H` (port of `fex-de-info-loss@1f00b8d`, review corrections) |
| Date | 2026-12-05 |
| Worktree | `worktrees/fex-de-mask-ocr-port` |
| Branch | `fex-de-mask-ocr-port` |
| Base | `1baae77` (= `origin/main`) |
| Product commit | `b6bb79a` (unchanged; commit message numbers are superseded below) |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Scope | OCR hand-off, F1 attestation, F2 contracts, F4 comments/JSON; no product, GT or threshold change |

## 1. Verdict

The FEX-DE-10H code is correct. The OCR hand-off now carries the rendered page, field
detection keeps `FormFieldMask`/`FormFieldDetector`, and the A/B flag restores the legacy
mask hand-off. The review corrections F1, F2 and F4 are applied in this commit. The default
stays `OcrInputSource.originalPage`. The protected mask remains an optional follow-up, not
full label recovery. No product behavior, GT, threshold, vocabulary or detector change was
made by this correction.

## 2. F1 — corrected evidence numbers

Measurement: Rec. 601 luminance `(299 R + 587 G + 114 B + 500) ~/ 1000`, dark threshold
`< 64`, Wohngeld page 1 fixture (`wohngeld-p1.png`, 1654 x 2339, 200 DPI). The two tables
below use **different rectangles** and must not be mixed.

### 2.1 Detector-field geometry (what the tests assert)

Dark pixels inside the detector's field rectangle, not inside a GT label span:

| Field | Detector rect (pt: x, y, w x h) | Legacy `textMask` | `originalPage` | Raw RGBA, same render |
|---|---|---:|---:|---:|
| `f_p0_0009` (`Name`) | 56.875, 338.0, 262.0 x 41.75 | 0 | **1087** | 1087 |
| `f_p0_0032` (`ja`/`nein`) | 468.25, 550.75, 79.25 x 17.25 | 0 | **935** | 935 |

### 2.2 GT label-span ink (separate geometry, not comparable)

| GT label span | Dark pixels |
|---|---:|
| `Name` label span (`x=62.04, y=341.59, w=24.1, h=6.05` pt) | 359 |
| `ja` span + `nein` span | 79 + 142 = 221 |

### 2.3 Superseded numbers

The `b6bb79a` commit message says `Name` 0 -> 359 and `ja`/`nein` 0 -> 617. Those are not
detector-field counts:

- `359` is the GT `Name` **label-span** count, not `f_p0_0009`.
- `617` does not reproduce from the committed fixture under either geometry.
- The detector-field attestation is therefore: `f_p0_0009` **1087** dark pixels,
  `f_p0_0032` **935**, legacy `textMask` **0 / 0**.

This report is the corrected attestation for FEX-DE-10H and supersedes the ink numbers in
the `b6bb79a` commit message. The code and tests are unchanged by F1.

## 3. F2 — contract correction

The OCR contract now names the rendered-page Rec. 601 luminance, not the text mask:

- `specs/001-scanned-form-workflow/contracts/recognition-output.md` §6.1: OCR input is the
  rendered-page luminance; the text mask is detection-only; added a superseding note for
  FEX-DE-10H (before `b6bb79a` the section named the mask).
- `specs/001-scanned-form-workflow/contracts/recognition-output.md` §3.2 item 2a: removed
  the stale "field interiors are painted white before OCR" rationale; the selected label
  is the observable evidence.
- `specs/001-scanned-form-workflow/contracts/ports.md` §2.3 `OcrPort`: input is the
  rendered-page Rec. 601 luminance; the field text mask is detection-only and not sent to
  OCR by default; `OcrInputSource.textMask` is only an A/B/rollback flag.

## 4. F4 — comments and JSON source

- `AnalyzeDocument._runOcr`: the stale comment "The image is the derived text mask" now
  describes the rendered-page Rec. 601 luminance (or the legacy mask under the A/B flag).
- `TextMaskResult.toJson`: `ocrInput.byteLength` now reads `_ocrBytes.length`, the buffer
  that `toOcrInput()` actually returns. Dimensions and stride are unchanged.

## 5. Default and limits

`TextMaskConfig.ocrInputSource` defaults to `OcrInputSource.originalPage`; production
`TextMaskConfig.production` uses that default. `grayBytes` remains the field-whitened
detection mask and is byte-identical for both flag values. FEX-DE-10G supports the default:
original page recovers 5/7 inside-field labels at 200 DPI and 5/6 at 300 DPI, destroys no
PDF token and has the best aggregate CER; the production mask recovers 0. The protected mask
recovers 7/7 and 6/6 but loses the `m` superscript and costs a small CER increase, so it
stays an optional follow-up.

FEX-DE-10H is not full label recovery: `ja` still fails and `nein` is read as `Onein` at
200 DPI. No ML Kit/German parity run is part of this port; E2E remains the release gate.

## 6. Gates

| Gate | Result |
|---|---|
| Recognition package (`flutter test --no-pub`, `feldexa_recognition`) | **611 / 611 passed** |
| Application package (`flutter test --no-pub`, `feldexa_application`) | **225 / 225 passed** |
| Repository guards (`python3 -m unittest discover -s tools/repo`) | **19 / 19 OK** |
| Static analysis (`dart analyze packages/feldexa_recognition packages/feldexa_application`) | **No issues found! (exit 0)** |
| Formatting (`dart format --set-exit-if-changed --output=none`, changed Dart files) | **0 changed (2 files)** |

## 7. Files changed by this correction

- `specs/001-scanned-form-workflow/contracts/recognition-output.md`
- `specs/001-scanned-form-workflow/contracts/ports.md`
- `packages/feldexa_application/lib/src/recognition/analyze_document.dart`
- `packages/feldexa_recognition/lib/src/text_mask.dart`
- `reports/recognition-optimizer/FEX-DE-10H-PORT.md` / `.json`

No product behavior, test, fixture, GT, threshold or vocabulary was changed by this
correction; the product change remains `b6bb79a`.

## 8. Evidence

- Prior independent review: `reports/recognition-optimizer/FEX-DE-10H-REVIEW.md` / `.json`
  (untracked reviewer artifact; its F1/F2/F4 findings are addressed here).
- Fixture: `packages/feldexa_recognition/test/fixtures/t10h/wohngeld-p1.png` +
  `PROVENANCE.md`.
- Tests: `packages/feldexa_recognition/test/text_mask_ocr_input_test.dart`,
  `packages/feldexa_application/test/t10h_ocr_input_test.dart`.
