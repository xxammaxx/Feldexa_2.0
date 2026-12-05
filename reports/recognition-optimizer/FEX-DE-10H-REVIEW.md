# FEX-DE-10H independent review — mask→OCR input

| Field | Value |
|---|---|
| Task | FEX-DE-10H independent review (read-only) |
| Date | 2026-12-05 |
| Worktree | `worktrees/fex-de-mask-ocr-port` |
| Branch | `fex-de-mask-ocr-port` |
| Head | `b6bb79a56b66d4438f88072c2da67cc19b860ec4` |
| Base | `1baae77ac6a1a8221efcc5dbf2708b0dcef70dba` (= `origin/main`) |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |

## 1. Verdict

**PARTIAL.** The product change is correct and all requested gates pass. The OCR hand-off now
carries the rendered page, field detection is unchanged, and the A/B flag restores the legacy
hand-off. However:

1. the commit's RED/GREEN ink counts do **not** reproduce on the committed fixture/test
   (`Name` 359 / `ja`/`nein` 617 claimed; actual field counts 1087 / 935);
2. the normative contract still says the text mask is the OCR input
   (`contracts/recognition-output.md` §6.1, `contracts/ports.md` OCR section);
3. the new default is not backed by an ML Kit/E2E parity run, and the raw page gives up the
   mask's contrast stretch and dark-band inversion on dark/coloured forms.

None of these is a code defect. Items 1 and 2 must be corrected before merge (erratum or
contract note is enough); item 3 is the release/E2E gate. FEX-DE-10G (received during the
review) supports `originalPage` as the default: it recovers 5/7 and 5/6 inside-field labels
versus 0 for the mask, destroys no token, and has the best aggregate CER; the protected mask is
7/7 and 6/6 but costs the `m` superscript and a small CER increase, and it is not part of this
port. The default is justified, but FEX-DE-10H is not full label recovery.

## 2. Call path and invariants

Verified by reading the patched sources and the full diff (`git diff 1baae77..b6bb79a`):

- `AnalyzeDocument._analyzePage` runs `_renderPage` once (RGBA), strips padding once, then
  `_runStage(RasterPageStageTask.detect(...))`; `_detect` builds
  `FormFieldMaskBuilder.build` → `FormFieldDetector.detect` → `TextMaskBuilder.build`, exactly
  as before. The patch does not touch the mask builder, detector, thresholds, GT or vocabulary.
- `AnalyzeDocument._ocrImage` consumes `textMask.toOcrInput().copyBytes()` and still builds
  `RasterImage(format: gray8, bytesPerRow: widthPx, evidence: rendered.evidence)`.
- `_runOcr` issues exactly one `OcrRequest` per page with the same `pageIndex`,
  `languageHint`, `pageWidthPt`, `pageHeightPt`; OCR stays auxiliary and failure-tolerant.
- `TextMaskConfig.ocrInputSource` defaults to `OcrInputSource.originalPage`; `textMask` is the
  A/B/legacy value. `production = TextMaskConfig()` therefore selects `originalPage`.
- `grayBytes` is still the field-whitened detection mask in both modes. The new `ocrBytes`
  branch is evaluated after all mask/contrast/inversion work and does not feed back into it.
- `TextMaskResult` gained `_ocrBytes` and `ocrInputSource`; `toOcrInput()` copies `_ocrBytes`.
  The extra buffer is a per-page memory/CPU cost (one more full-page luminance pass), not a
  semantic change.

The only production call site of `TextMaskBuilder.build` is `_detect`; every other call site is
a test. The flag is therefore a compile-time A/B switch, not a runtime feature flag.

## 3. RED/GREEN evidence (reproduced, with a correction)

I ran the committed tests and an independent counter over the committed fixture
(`text_mask_ocr_input_test.dart` geometry, Rec. 601, threshold `< 64`, dark = ink):

| Region | Legacy `textMask` | `originalPage` | Raw RGBA (same render) |
|---|---|---|---|
| detector field `f_p0_0009` (`Name`) | 0 | **1087** | 1087 |
| detector field `f_p0_0032` (`ja`/`nein` group) | 0 | **935** | 935 |

- **RED is real:** the legacy flag yields exactly 0 dark pixels in both fields; the committed
  A/B test passes on that assertion.
- **GREEN is real:** `originalPage` carries the same ink as the rendered page (the application
  test asserts `_darkPixelsGray == _darkPixelsRgba`).
- **The claimed counts are not the committed test's counts.** The commit message says
  `Name` 0→359 and `ja`/`nein` 0→617. 359 is exactly the dark-pixel count of the GT `Name`
  label span (`x=62.04, y=341.59, w=24.1, h=6.05 pt`), not of detector field `f_p0_0009`.
  For `ja`/`nein`, the GT label spans give 79 + 142 = 221 dark pixels; the detector field gives
  935. I could not reproduce 617 from the committed page with either the detector rectangle or
  the GT label spans. The committed tests assert `> 0` and equality, so they pass; only the
  attestation numbers are wrong. They must not be carried into a report or release note.

## 3.1 FEX-DE-10G cross-check (new lab result, `rec-opt-mask-ocr@57f0447`)

After the first pass I received the FEX-DE-10G protected-mask lab result. It changes the
default question but not the code verdict:

| 200 DPI variant | inside-field label ink | labels OCR-recovered | destroyed PDF tokens | exact word recall | CER |
|---|---:|---:|---:|---:|---:|
| original page | 7/7 full ink | **5/7** | 0 | 0.8622 | 0.1606 |
| production mask | 0/7 | 0/7 | 19 | 0.8609 | 0.1639 |
| protected mask | 7/7 | **7/7** | **1** (`m` superscript) | 0.8642 | 0.1645 |

At 300 DPI the same ordering holds: original 5/6 labels, protected 6/6, mask 0/6; protected
destroys one token (`m`) and its CER is 0.1510 vs original 0.1464.

The 10G report's own product recommendation is explicit: **use the original rendered page for
OCR; keep the protected-text mask as an optional follow-up, not the default.** It also marks
full label assignment NOT_RUN because Tesseract `eng` is not a German/ML Kit oracle.
Consequences for this review:

- `originalPage` is the evidence-supported default. It is the only label-recovering option with
  zero destroyed tokens and the best aggregate CER; the mask is strictly worse for labels.
- `protected` is the only variant that recovers all 7/6 inside-field labels, but it is a new,
  unported algorithm with one token loss and a small CER cost. It should be implemented and
  evaluated under ML Kit as a follow-up, not smuggled into this port or used as a merge gate.
- FEX-DE-10H therefore fixes total label **erasure** but is not the full label-recovery fix:
  on the 10G spans, original recovers 5/7 (200 DPI) and 5/6 (300 DPI); `ja` still fails and
  `nein` is read as `Onein` at 200 DPI. That limitation must be stated, not claimed as 7/7.

## 4. Gates (independently run)

| Gate | Result |
|---|---|
| Recognition package (`flutter test --no-pub`, `feldexa_recognition`) | **611 / 611 passed** in 3:05 |
| Application package (`flutter test --no-pub`, `feldexa_application`) | **225 / 225 passed** in 1:34 |
| Repository guards (`python3 -m unittest discover -s tools/repo`) | **19 / 19 OK** in 37.7 s |
| Static analysis (`HOME=$(mktemp -d) dart analyze packages/feldexa_recognition packages/feldexa_application`) | **No issues found**, exit 0, 24.6 s |
| Formatting (`dart format --set-exit-if-changed --output=none` on all six changed Dart files) | **0 changed** |

Notes: the branch base lacks the textnorm 14-test suite, so 611 (not 622) is the expected
recognition count here; 611 = base 608 + the 3 new `text_mask_ocr_input_test` cases. The
application count includes the new `t10h_ocr_input_test` case. The analysis scope was the two
touched packages (lib + test), not the whole app tree.

## 5. Fixture provenance

Confirmed independently:

| Item | Value / check |
|---|---|
| PDF | `run-tscn02hu/corpus/fex-de/wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf` |
| PDF SHA-256 | `35a760c0c3b4a6ab5b97e6e1a93310b01e0400c21c23af45f243e24c6970cfb2` — matches PROVENANCE.md |
| Render | `pdftoppm -r 200 -png -f 1 -l 1 <pdf>` with Poppler 26.10.0 |
| Re-rendered image | 1654 x 2339 RGB, SHA-256 `135fb72ecf5d07e50583c0832b152a779146b72c9d81535c6a3621b39eefea83` |
| Committed fixture | byte-identical to the fresh render (same size and SHA-256) |
| Display size | 595.32 x 841.92 pt; 200 DPI raster; matches the production 2x raster size |

The page is a public administrative form. No GT/vocabulary/threshold was added by the patch.
The PROVENANCE reference to `reports/fex-de/2026-12-05-fex-de-10a-info-loss` is not present on
this branch (the lab lives on `fex-de-info-loss`); that is a dangling cross-reference, not a
fixture-integrity problem.

## 6. Findings and risks

### F1 (required correction) — evidence numbers are wrong
The commit message (and any copied report text) must be corrected: field counts are
1087 (`Name`) and 935 (`ja`/`nein`), legacy 0. If the intent was GT label-span ink, say so and
cite the GT spans; do not mix GT-span and detector-field geometry. The code/tests do not need
to change.

### F2 (required correction) — contract drift
`contracts/recognition-output.md` §6.1 still states: "the text mask built from that same render
and inventory is the OCR input." `contracts/ports.md` still describes the analysis raster as
"the text mask" in the OCR section. Either update them to "rendered-page Rec. 601 luminance,
mask used for detection only" or add an explicit superseding note for FEX-DE-10H. Without it,
the product contradicts its own contract.

### F3 (release risk) — default without ML Kit/E2E parity
The evidence is host-side ink counting plus two Tesseract labs (`fex-de-info-loss`, `10G`).
10A/10G agree that `original` retains all label ink and the mask loses it; 10G adds that
`original` recovers 5/7 and 5/6 inside-field labels, `mask` 0, and `protected` 7/7 and 6/6
with one destroyed token (`m`) and CER 0.1645 vs 0.1606 at 200 DPI (0.1510 vs 0.1464 at 300).
10G's explicit product recommendation is `originalPage` default, protected as an optional
follow-up. The port follows that recommendation. The remaining risk is that this is an
`eng` Tesseract diagnostic; no ML Kit/German run exists, and `protected` (the only 7/7 option)
is not implemented here. Do not claim full label recovery.

Open risks:
- raw luminance loses the contrast stretch and local dark-band inversion; on dark or coloured
  forms, light knockout print may become unreadable to ML Kit;
- no ML Kit / emulator OCR comparison was run, so the label-recovery claim is ink-level only;
- the flag is compile-time only; rollback means editing the default, not a runtime switch;
- one extra full-page buffer and luminance pass per page (also when `ocrPort == null`).

### F4 (minor) — stale comments/JSON field
`_runOcr` still comments "The image is the derived text mask", and `TextMaskResult.toJson`
reports `ocrInput.byteLength` from `_grayBytes.length` (equal length today, but the name now
points at the OCR buffer). Fix while touching the file.

## 7. Decision on `originalPage` as default

**Keep `originalPage` as the default; do not block this merge on the protected mask.**
FEX-DE-10G measured the alternatives on the same Wohngeld corpus and recommends exactly this:
original page for OCR, protected mask as an optional follow-up, production mask never. On that
evidence `originalPage` is the right default for this port:

- it recovers 5/7 (200 DPI) and 5/6 (300 DPI) inside-field labels versus 0 for the current mask;
- it destroys no PDF text token and has the best aggregate CER;
- `protected` recovers 7/7 and 6/6 but destroys the `m` superscript and has a worse CER
  (0.1645 vs 0.1606 at 200 DPI; 0.1510 vs 0.1464 at 300 DPI), and it is an unported research
  algorithm, not part of this change.

Do not claim FEX-DE-10H as full label recovery: it removes the guaranteed erasure, but the
raw page still misses `ja` and partially misreads `nein` at 200 DPI. The protected mask should
be a follow-up candidate, evaluated under ML Kit before it could replace the default. E2E
remains the release gate; the merge itself is not blocked. If the owner requires all 7/6 labels
before merge, that is a new feature (protected mask) and needs its own implementation/review,
not a change to this verdict.

## 8. Merge plan

1. Merge `b6bb79a` (no rebase needed; base is `origin/main`). No threshold/GT/vocab/detector
   change, so no metric rebaseline is triggered by the merge itself.
2. Before or with the merge, publish an erratum with the correct counts (F1) and update the two
   contract passages (F2). An erratum file is acceptable because the commit is immutable after
   merge.
3. Keep the compile-time flag documented as the A/B/rollback path; do not add a runtime toggle.
4. Run the E2E gate (section 9) before the release/acceptance claim. Merge is not blocked on
   E2E; the release is.
5. Open a separate follow-up for the protected-text mask (FEX-DE-10G): implement it behind its
   own flag, measure it with ML Kit, and only then decide whether it should replace
   `originalPage`. Do not fold it into this port.

## 9. E2E plan

Environment: `adb -s emulator-5554`, standard AVD
`T025_Pixel7_API35_KVM_20261115`; never a physical device for development/E2E. The Samsung
S23 is reserved for final release acceptance only.

1. **Wohngeld p1 on ML Kit**: run `AnalyzeDocument` on the committed Wohngeld render with
   `originalPage` and with `textMask`. Assert the OCR text contains `Name` in `f_p0_0009` and
   `ja`/`nein` in `f_p0_0032` for `originalPage`, and that the legacy run still loses them.
   Compare field labels/typing and suggestion count. Expect the 5/7 (200 DPI) ceiling, not 7/7.
2. **Protected follow-up on ML Kit**: run the same pages with the FEX-DE-10G protected mask
   (when ported) and test whether it reaches 7/7/6/6 label recovery without losing the `m`
   superscript or regressing CER. This is the decision gate for replacing `originalPage`.
3. **Real-form OCR metric**: run the app path over the Wohngeld corpus and compare label
   coverage, per-label recall and CER (or the project's B metric) between original, mask and
   protected. Accept only if label coverage/recall do not regress and aggregate CER stays
   within the agreed tolerance.
4. **Dark/coloured form**: at least one page with a dark band or coloured form face. Compare
   original vs mask (and protected when available); require no regression in word recall/CER
   and no new unreadable label.
5. **Release**: repeat on SM-S911B only at final acceptance, with explicit serial and
   schreibgeschützte observation.

## 10. Evidence files

- Diff: `git diff 1baae77..b6bb79a`
- Tests: `packages/feldexa_recognition/test/text_mask_ocr_input_test.dart`,
  `packages/feldexa_application/test/t10h_ocr_input_test.dart`,
  `packages/feldexa_application/test/t402_cutover_test.dart`
- Fixture: `packages/feldexa_recognition/test/fixtures/t10h/wohngeld-p1.png` +
  `PROVENANCE.md`
- This review: `reports/recognition-optimizer/FEX-DE-10H-REVIEW.md` / `.json`

No product file, test, fixture, GT, threshold or vocabulary was changed by this review.
