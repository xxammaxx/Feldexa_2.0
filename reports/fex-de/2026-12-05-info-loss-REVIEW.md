# Independent review - FEX-DE-10A information loss / PDF primitives

| Field | Value |
|---|---|
| Task | FEX-DE-10A controlled information loss + PDF primitive inventory |
| Requested head | `fex-de-info-loss@80d438c` |
| Effective head reviewed | `fex-de-info-loss@d8d7d24` (corrected report; supersedes `80d438c`) |
| Base | `1baae77` |
| Working tree | `1f00b8d` (contains an earlier independent review; not used as evidence) |
| Reviewer | independent read-only verifier; DeepSeek Flash only, no ZAI |
| Verdict | **PASS** - all core claims and numbers reproduced; minor wording/documentation fixes listed below |

## Scope and method

I reviewed the corrected experiment commit `d8d7d24` (22 added files: the
`tools/research/info_loss` lab, one lab-only Dart bridge, tests, and the report).
`80d438c` is the earlier experiment commit; its report lacks the verifier
corrections and is not the current report.

The review was read-only with respect to product code, ground truth and scorers.
All independent runs wrote only to `/tmp`. The untracked lab artifacts under
`tools/research/info_loss/artifacts/wohngeld/` were read as primary data, and the
whole experiment was rerun from the PDF, GT and artifacts.

## Verdict summary

The experiment is reproducible and the product conclusion is sound. The production
text mask really does erase printed form text, including GT labels that the field
detector has swallowed. Aggregate word recall and CER hide the loss because the
erased text is a small share of each page. The line-clean control preserves ink
but is not an OCR improvement.

The only factual defect is a wording overstatement in the verdict: at 200 DPI
`nein` starts at OCR char recall 0.750, not 1.0, so the phrase "lose OCR char
recall 1.0 -> 0.0" is exact for 5 of 7 spans, while 6 of 7 fall to 0.0. The
counts 6/7 and 5/6 and the ja exception are correct. This does not change the
finding or the product implication.

## Checks

### 1. Commit scope - PASS

`git diff --name-status 1baae77..d8d7d24` lists only additions under
`tools/research/info_loss/**` and the report. No product Dart/Kotlin/Swift/Java
file, no GT, and no scorer is changed. The only Dart file is the lab-only
`bridge/mask_bridge.dart`; product code is imported, not modified.

### 2. OCR integrity and settings - PASS

48/48 TSV files exist and are non-empty (8 pages x 2 DPIs x orig/mask/clean).
Row counts reproduce the report exactly:

| DPI | Condition | TSV files | TSV rows | Word rows |
|---:|---|---:|---:|---:|
| 200 | orig | 8 | 5291 | 3214 |
| 200 | mask | 8 | 5286 | 3225 |
| 200 | clean | 8 | 4131 | 3189 |
| 300 | orig | 8 | 5375 | 3214 |
| 300 | mask | 8 | 5353 | 3214 |
| 300 | clean | 8 | 4038 | 3226 |

Tesseract is 5.5.4; installed language data is `eng` and `osd` only (`deu` absent).
A fresh `OMP_THREAD_LIMIT=1 tesseract ... -l eng --oem 1 --psm 3 --dpi 200 tsv`
on page 1 orig reproduced `ocr-p1-orig.tsv` byte-for-byte (sha256
`9b5292d4...`). The same rerun at 300 DPI on page 1 mask reproduced
`ocr-p1-mask.tsv` byte-for-byte (sha256 `c3aca7d8...`). The lab code sets OEM 1,
PSM 3, `-l eng`, `--dpi`, and `OMP_THREAD_LIMIT=1`.

Minor documentation discrepancy: the report says Tesseract concurrency is
"three at a time", but `prepare.ocr` defaults to `workers=4` and the exact command
shown does not pass `--workers`. This does not affect the 48 outputs or any metric.

### 3. Metric reproduction - PASS

I recomputed exact word recall, fuzzy recall, CER and label coverage directly from
the TSVs, the MuPDF stext reference and the GT JSON, using an independent parser
and RapidFuzz Levenshtein. The weighted aggregates are exact:

| DPI | Condition | Exact recall | Fuzzy recall | CER | Label coverage | Label recovery | Destroyed tokens |
|---:|---|---:|---:|---:|---:|---:|---:|
| 200 | orig | 0.8622 | 0.9446 | 0.1606 | 0.8949 | 0.8113 | 0 |
| 200 | mask | 0.8609 | 0.9403 | 0.1639 | 0.9218 | 0.8356 | 19 |
| 200 | clean | 0.8606 | 0.9433 | 0.1931 | 0.9084 | 0.8410 | 0 |
| 300 | orig | 0.8566 | 0.9446 | 0.1464 | 0.9111 | 0.8167 | 0 |
| 300 | mask | 0.8542 | 0.9420 | 0.1510 | 0.9191 | 0.8248 | 17 |
| 300 | clean | 0.8572 | 0.9460 | 0.1698 | 0.9434 | 0.8329 | 0 |

All 48 per-page exact/fuzzy/CER rows and all per-page label counts match the
committed `report.json`. The report's differences also check out arithmetically:
mask minus orig exact recall -0.0013 / -0.0024; CER +0.0033 / +0.0046; clean CER
+0.0325 / +0.0234.

### 4. Inside-field labels and verifier corrections - PASS (one wording defect)

7 spans at 200 DPI and 6 at 300 DPI are at least 50% inside a detected field.
All lose 100% of their original ink under the mask (orig/mask/clean ink
1.000/0.000/1.000), while line-clean keeps 1.000. OCR char recall
(orig/mask/clean):

- 200 DPI: `Name` 1.0/0.0/1.0; `ja` 0.0/0.0/0.0 (already unread); `nein`
  0.75/0.0/0.75; `Euro` 1.0/0.0/1.0; `Anschrift` 1.0/0.0/1.0; two
  `Ort, Datum` 1.0/0.0/1.0.
- 300 DPI: `Name` 1.0/0.0/1.0; `ja` 0.0/0.0/0.0; `nein` 1.0/0.0/1.0;
  `Anschrift` 1.0/0.0/1.0; two `Ort, Datum` 1.0/0.0/1.0.

Correction assessment:

1. **ja exception and counts.** Correct in substance. 6 of 7 spans at 200 and
   5 of 6 at 300 fall to char recall 0.0 under the mask; `ja` was already 0.0
   in the original. The phrase "1.0 -> 0.0" is not exact for 200 DPI `nein`
   (0.75 -> 0.0), so only 5 of 7 fall from 1.0. The counts 6/7 and 5/6 are
   correct for "falls to 0.0"; the table already discloses the 0.750 value.
2. **No contradiction with aggregate coverage.** Correct. Mask per-label
   recovery is 200 DPI +17/-8 and 300 DPI +10/-7, so aggregate coverage and
   recovery are slightly higher (0.9218 vs 0.8949; 0.9191 vs 0.9111), while
   5 of 7 and 5 of 6 inside-field spans are among the losses. The report's
   "consistent with changed OCR segmentation" is appropriately cautious; the
   cause is not measured.
3. **Line-clean CER wording.** Correct. The report now says "consistent with a
   reading-order/layout change", not that layout change is the measured cause.
   The proposal item 3 explicitly gates a detector change on both word recall
   and CER. `prepare.lineclean` is deterministic and uses only raster ink
   geometry; it does not read GT.

Destroyed reference tokens are 19 at 200 and 17 at 300, 0 for line-clean. Token
ink mean/min is 200 mask 0.9908/0.0000, 300 mask 0.9919/0.0000; line-clean
0.9976/0.5789 and 0.9977/0.6933. The 300 DPI `Wichtige` token survives at 0.081
ink, which is why it is still counted as destroyed at the 10% threshold.

### 5. PDF primitives - PASS

Independent qpdf 12.4.2 JSON and `mutool show` decoding reproduce every inventory
number:

| Primitive | Value |
|---|---|
| Widgets / with rect / with tooltip | 387 / 387 / 387 |
| Widgets with parent link | 156 |
| Stroke / fill operators | 207 / 2476 |
| `re` rectangles | 6657 |
| Dash operators | 0 |
| Line widths (pt) | 0.285, 0.315, 0.343, 0.75 |
| Structure elements | 909 |
| MCID markers | 368 |
| Structure tags | `/Figure` 1, `/Form` 252, `/P` 40, `/Sect` 3, `/TD` 315, `/TH` 109, `/TR` 158, `/Table` 31 |
| Font dictionaries | 67 (29 with widths, 14 embedded) |
| Objects | 3174 |
| Tagged / AcroForm / XFA | yes / yes / no |
| Language | `de` |

The PDF is permission-encrypted (AESv2, empty user password), tagged and has an
AcroForm. PDFBox appears in the product import preflight adapter and export paths
(`PdfPreflight.kt`, `ImportService.kt`, `PdfExportService.kt`), not in the lab and
not as label GT. The lab uses MuPDF, Poppler and qpdf. AcroForm tooltips are
counted as metadata; `evaluate.py` never reads widgets or tooltips, and the
report says they are not visible labels.

### 6. Reference isolation and no fabricated metrics - PASS

- The render, mask and line-clean rasters are produced from the PDF/raster only.
  `prepare.py` and `mask_bridge.dart` never read the GT. The GT is read only in
  `experiment.run` for evaluation. No GT rectangle or label is drawn into a raster
  or passed to OCR.
- PDF sha256 `35a760c0...` and GT sha256 `24967b46...` match the report.
- A complete fresh experiment run to `/tmp` produced a payload with zero
  differences from the committed `report.json` for `fixture`, `raster`, `ocr`,
  `primitives`, `pdfEvidence`, and every `200`/`300` run field (`summary`,
  `pageResults`, `destroyedTextTokens`, `labelsInsideDetectedFields`,
  `missingLabels`, `ocrIntegrity`, `pageMeta`).
- Re-rendering with `python -m info_loss.report` reproduced `report.md`
  byte-for-byte except the `Generated:` timestamp; `findings` also matched.
- Lab tests pass 22/22.

Visual spot checks (crop stacks) confirm the mask erases `ja`/`nein` and `Name`
while line-clean preserves them.

## Minor issues (non-blocking)

1. **Verdict wording, 200 DPI `nein`.** "All but the already-unread `ja` also
   lose OCR char recall 1.0 -> 0.0" is not exact for `nein` (0.750 -> 0.0).
   Suggested wording: "6 of 7 spans at 200 and 5 of 6 at 300 fall to 0.0; only
   `ja` was already unread. At 200, `nein` falls from 0.75."
2. **Tesseract worker count.** Report text says "three at a time"; code default is
   `workers=4`, and the exact command does not pass `--workers`. Align the text
   or record the actual worker count.
3. **"Raw OCR text is preserved in the JSON".** The JSON preserves per-label OCR
   text (`ocrText`), not the full page OCR text; the full TSVs are untracked
   artifacts. Reword to "per-label OCR text is preserved; raw TSVs are produced
   by `prepare`".
4. **Reference description.** Recall/CER use MuPDF stext lines, while Poppler word
   boxes supply the token geometry for ink retention. The report's "(Poppler word
   boxes, MuPDF char boxes)" is loose; state which reference is used for which
   metric.
5. **Hardcoded verdict fragments.** `report.py` hardcodes "(200 DPI: 6 of 7;
   300 DPI: 5 of 6)", "0.1606 to 0.1931" and "99.8%" in the rendered verdict.
   The current values are correct, but they would go stale if the payload changed.
   Derive them from `findings` where practical.

## Product implication - hybrid OCR input vs mask

The product OCR stage consumes the text mask, not the original render:
`analyze_document.dart` passes `textMask.toOcrInput()` as the OCR image
(`_ocrImage`, around lines 502-506 and 611-623), and `TextMaskResult.toOcrInput()`
returns `grayBytes` unchanged. The lab bridge writes exactly `text.grayBytes`.
Therefore the lab's `mask` condition is the production OCR input, not a proxy:
any printed label erased by the mask is gone before OCR, and no OCR model can
recover it.

Implication:

- Do not ship the current whole-field text mask unchanged for label recognition.
  The aggregate recall/CER barely move, but every swallowed label is lost.
- Fix at the mask layer first: mask field values, not whole detected rectangles;
  protect a normal-height printed-text band; split a swallowed label from its
  value band. This is the report's proposal and is directly supported by the
  ink/recall evidence.
- A hybrid OCR input (original render for labels/anchors, mask for values) is a
  plausible alternative, but this lab does not measure it. The report's mask-side
  fix is the lower-risk path and should be validated with the proposed regression
  gate: zero destroyed reference tokens, 100% label-span ink, label coverage and
  per-label recall not below the original, and CER not worse.
- Line-clean alone is not an OCR improvement: it preserved ink but raised CER
  (+0.0325 at 200, +0.0234 at 300). Gate any mask/detector change on both recall
  and CER.
- On digital PDFs, use the text layer, widget rectangles and vector rules before
  OCR. AcroForm tooltips are metadata, not visible labels.

## Residual limitations

- Tesseract has only the `eng` model; absolute CER is diagnostic, not a German OCR
  benchmark. The comparison is still valid because all conditions share settings.
- The detector geometry differs by DPI (`Euro` is inside a field at 200 but not
  300); the inside-field counts 7/6 reflect that, not a metric error.
- The lab artifacts are untracked; a clean checkout must rerun `prepare` with the
  documented commands. The rerun path was verified here.
- The line-clean control is not an OCR candidate; it is an ink-loss control.
