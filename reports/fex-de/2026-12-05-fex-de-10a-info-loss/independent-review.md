# Independent review - FEX-DE-10A information loss

| Field | Value |
|---|---|
| Task | FEX-DE-10A controlled information loss + PDF primitives |
| Branch / head reviewed | `fex-de-info-loss@d8d7d24d9da6db63f825f72fc98d961a7966d67f` |
| Earlier head | `80d438c` (superseded by the corrected report at `d8d7d24`) |
| Reviewer | independent read-only verifier; `deepseek/deepseek-v4-flash` only, no ZAI |
| Verdict | **PASS** |

## What was checked

1. **Commit scope.** `git show --stat d8d7d24` lists 22 files: Python lab
   (`tools/research/info_loss/**`), one lab-only Dart bridge, tests, and the
   report. No product Dart or Kotlin file is changed.
2. **OCR integrity.** 48/48 TSV files (8 pages x 3 conditions x 2 DPIs) are
   non-empty. Data rows and word rows reproduce the report exactly:
   200 orig 5291/3214, mask 5286/3225, clean 4131/3189;
   300 orig 5375/3214, mask 5353/3214, clean 4038/3226.
3. **Metric reproduction.** A fresh
   `python -m info_loss.experiment --dpi 200` run wrote to `/tmp` and reproduced
   the committed 200-DPI summary exactly:
   orig `0.8622 / 0.9446 / 0.1606`, mask `0.8609 / 0.9403 / 0.1639`,
   clean `0.8606 / 0.9433 / 0.1931` (exact recall / fuzzy recall / CER).
   Label coverage/recovery: orig `0.8949/0.8113`, mask `0.9218/0.8356`,
   clean `0.9084/0.8410`. Destroyed tokens: `0 / 19 / 0`.
4. **Destroyed text.** An independent pixel-retention pass found 19 PDF
   text-layer tokens with <=10% ink surviving the 200-DPI mask and 0 for the
   line-clean control. The list includes `Alle Einträge zurücksetzen`,
   `Stand: Januar 2023`, `Name`, `ja`, `nein`, `Euro`, `Anschrift`,
   `Ort, Datum`, and `Wichtige Hinweise`.
5. **Labels inside detected fields.** 7 spans at 200 DPI and 6 at 300 DPI are
   at least 50% inside a detected field. Their ink retention is 1.0 under the
   original and clean raster and 0.0 under the mask. OCR char recall falls
   1.0 -> 0.0 for 6 of 7 spans at 200 and 5 of 6 at 300; `ja` was already
   unread (0.0) in the original, and the corrected report now states this.
6. **PDF primitives.** From qpdf JSON, PDF catalog and content streams:
   387 widgets / rects / tooltips, 156 parent links, `/Btn` 204 and `/Tx` 183;
   207 stroke operators, 2476 fill operators, 6657 rectangles, 0 dash
   operators; 909 structure elements and 368 MCIDs; 67 font dictionaries;
   3174 objects; tagged structure present, no XFA, language `de`. These match
   the report.
7. **Tests.** `python -m unittest discover -s tests` passes 22/22 in the lab
   venv.

## Corrections applied after the first review

- The verdict now says `ja` was already unread; only ink, not OCR recall,
  falls for that span.
- The label section now states the aggregate mask gain (200: +17/-8 per-label
  recoveries; 300: +10/-7) and explains that the aggregate gain hides the
  erased inside-field labels.
- The line-clean CER increase is now described as "consistent with a
  reading-order/layout change", not asserted as a proven cause.

## Remaining discrepancies

None material. Residual limits are correctly stated in the report:

- Tesseract has only the English model; absolute CER is diagnostic, not a
  German OCR benchmark.
- CER is sequence-sensitive; line-clean keeps word recall and 99.8% of token
  ink but changes layout, so its CER is worse.
- The detector misses `Euro` at 300 DPI as an inside-field label (6 instead
  of 7); this is detector geometry, not a metric error.

## Product implication

The current production text mask is not information-preserving on this
fixture. It paints entire detected field rectangles white, so any printed
label or option word that the detector folded into a field is erased before
OCR. The aggregate page metrics barely move because the erased text is a small
share of the page, but every affected label is lost completely. The mask must
not ship unchanged for label recognition.

Recommended fix, in order:

1. Mask field values, not whole detected rectangles. Protect a text band that
   contains normal-height printed text.
2. Remove long thin ruling lines instead of whitening field areas; the
   line-clean control kept 99.8% of text ink and all word recall.
3. Split a swallowed label from its value band when the detector merges them.
4. Use the PDF text layer, widget rectangles and vector rules for digital PDFs
   before OCR; AcroForm tooltips are metadata and are not visible labels.

Regression gate for this fixture: mask-destroyed reference tokens must be 0,
label-span ink retention must be 1.0, and inside-field label recovery must not
fall below the original condition.
