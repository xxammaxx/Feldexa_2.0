# Recall reconstruction parity fixtures (T403)

Frozen inputs of the post-OCR recall-reconstruction parity test. They mirror
the Python lab evidence (`fex-de-recall-ocr`, run 2026-12-06) so the Dart stage
can be compared against the measured fusion without re-running OpenCV.

| File | Content | Source |
|---|---|---|
| `ink/page-1.png` … `page-8.png` | 1-bit binarized 200 dpi ink maps (black = printed ink) | `raster.binarize(gray)` of the Poppler 200 dpi renders of `Wohngeldantrag.pdf` |
| `t403_ocr_lines.json` | 633 production ML Kit control OCR lines (`text`, `rect` in points, `confidence`) | `wohngeld-run.json#ocrDiagnostics.pages` |
| `t403_inventory.json` | 323 production suggestions as frozen rectangles (`id`, `pageIndex`, `rect`, `kind`) | `wohngeld-run.json#content.suggestions` |
| `t403_gt_rects.json` | 388 v3 field rectangles (`id`, `pageIndex`, `type`, `rect` only) | `field-gt-v3.json` (labels removed; only the metric rectangles are kept) |
| `t403_lab_additions.json` | 40 lab reconstruction additions with role/gate/blank-ratio evidence | `2026-12-06-t403-recall-ocr-words.json#textRoleGate.additions` |
| `t403_expected.json` | conservative fusion counts and rates | same lab evidence |

Provenance hashes:

| Input | sha256 |
|---|---|
| `Wohngeldantrag.pdf` | `57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463` |
| `wohngeld-run.json` | `796f53c98e5b45e76fde4c2e392ca0a8219b2b993f93e6a250de582f076e1d4c` |
| `field-gt-v3.json` | `2411a3b775320a17eb5ef289fccef95cc6f37ad9a05ceb6edd7f93fa8fce0994` |
| `2026-12-06-t403-recall-ocr-words.json` | lab evidence JSON on branch `fex-de-recall-ocr` |

The parity test reads only these files. It does not run OCR, OpenCV, a scorer
or the ground-truth builder. `t403_gt_rects.json` is a rectangle-only copy; no
GT value, threshold or source file was changed.
