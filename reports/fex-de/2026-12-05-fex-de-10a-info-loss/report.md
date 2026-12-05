# FEX-DE-10A - controlled information loss on the Wohngeld form

Generated: 2026-12-05T07:04:13Z

## Verdict

- The production text mask erases printed form text. Reference tokens reduced to <=10% ink (mask, 200 DPI: 19, 300 DPI: 17); line-clean (200 DPI: 0, 300 DPI: 0) erases none.
- GT label spans inside detected field rectangles (200 DPI: 7, 300 DPI: 6); all of those spans lose their ink under the mask (200 DPI: 7, 300 DPI: 6). All but the already-unread `ja` also lose OCR char recall 1.0 -> 0.0 (200 DPI: 6 of 7; 300 DPI: 5 of 6).
- Aggregate word recall is almost unchanged (mask minus original exact recall, 200 DPI: -0.0013, 300 DPI: -0.0024); CER changes by 200 DPI: +0.0033, 300 DPI: +0.0046. The erased text is a small share of each page, so page-level metrics hide the concentrated label loss.
- Line-clean destroys no reference token and keeps 99.8% of token ink, but its CER is higher than original (200 DPI: +0.0325, 300 DPI: +0.0234), consistent with a reading-order/layout change after ruling-line removal. It is an ink-loss control, not an OCR improvement.

## Setup

- Fixture: `wohngeld-bayern-mietzuschuss` (8 pages), PDF `/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/corpus/fex-de/wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf`
- PDF sha256: `35a760c0c3b4a6ab5b97e6e1a93310b01e0400c21c23af45f243e24c6970cfb2`
- GT: `/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/worktrees/rec-opt-combined2/specs/001-scanned-form-workflow/reports/artifacts/2026-12-04-fex-de-gt/wohngeld/wohngeld-bayern-mietzuschuss.json` sha256 `24967b4617de3b03e8d54b61b8942ea95c98f7334b6946d17199a36d332718ee` (371 labelled fields of 385)
- OCR: tesseract 5.5.4 languages `eng`, OEM 1, PSM 3
- Raster: 200.0, 300.0 DPI; conditions `orig, mask, clean`
- Host tools: pdftoppm/pdftotext 26.10.0, MuPDF 1.28.5, qpdf 12.4.2, Dart 3.13.5, Python 3.11, Tesseract 5.5.4 with `eng` only
- Reference: independent PDF text layer (Poppler word boxes, MuPDF char boxes). No GT rectangle or label is drawn into a raster or given to OCR.

### Exact commands

```bash
pdftoppm -r 200 -png '/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/corpus/fex-de/wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf' artifacts/wohngeld/200/render/page
pdftoppm -r 300 -png '/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/corpus/fex-de/wohngeld/wohngeld-bayern-mietzuschuss-antrag.pdf' artifacts/wohngeld/300/render/page
# RGBA dump, production mask and detector inventory through the existing dart bridge
dart run tools/research/info_loss/bridge/mask_bridge.dart <page.rgba> <w> <h> 595.32 841.92 <pageIndex> mask-pN.pgm fieldmask-pN.pgm fields-pN.json
python -m info_loss.prepare --pdf <pdf> --artifacts artifacts/wohngeld --dpi 200 --dpi 300
python -m info_loss.experiment --pdf <pdf> --gt <gt.json> --artifacts artifacts/wohngeld --dpi 200 --dpi 300 --out-json report.json --out-md report.md
```

`python -m info_loss.prepare` runs `pdftoppm`, the Dart mask bridge, the line-clean control and Tesseract with fixed settings. Tesseract commands:

```bash
OMP_THREAD_LIMIT=1 tesseract <variant.png|pgm> <out> -l eng --oem 1 --psm 3 --dpi <200|300> tsv
```

`OMP_THREAD_LIMIT=1` is required: Tesseract links OpenMP and its default thread team spins at barriers under host load, turning a 5 s page into minutes. Concurrency comes from separate Tesseract processes (three at a time), not from OpenMP threads.

## OCR integrity gate

| DPI | Condition | TSV files | TSV rows | Word rows |
|---:|---|---:|---:|---:|
| 200 | orig | 8 | 5291 | 3214 |
| 200 | mask | 8 | 5286 | 3225 |
| 200 | clean | 8 | 4131 | 3189 |
| 300 | orig | 8 | 5375 | 3214 |
| 300 | mask | 8 | 5353 | 3214 |
| 300 | clean | 8 | 4038 | 3226 |

The experiment aborts when any TSV has no word rows. Every metric below is computed from non-empty OCR output.

## Metrics at 200 DPI

| Page | Ref words | Exact recall orig/mask/clean | Fuzzy recall orig/mask/clean | CER orig/mask/clean | Labels recovered orig/mask/clean |
|---:|---:|---|---|---|---|
| 1 | 342 | 0.868/0.848/0.868 | 0.959/0.930/0.959 | 0.2335/0.2271/0.2331 | 42/43/43 (of 50) |
| 2 | 249 | 0.803/0.827/0.799 | 0.896/0.904/0.900 | 0.3173/0.3693/0.3721 | 69/73/74 (of 85) |
| 3 | 376 | 0.896/0.894/0.899 | 0.947/0.942/0.950 | 0.2281/0.2314/0.2318 | 44/45/44 (of 51) |
| 4 | 302 | 0.831/0.828/0.828 | 0.914/0.911/0.911 | 0.3163/0.3687/0.5622 | 52/52/52 (of 73) |
| 5 | 264 | 0.875/0.883/0.867 | 0.958/0.966/0.955 | 0.1337/0.0674/0.1470 | 46/51/47 (of 55) |
| 6 | 341 | 0.880/0.883/0.871 | 0.947/0.944/0.933 | 0.1778/0.1730/0.2006 | 28/29/30 (of 33) |
| 7 | 548 | 0.860/0.860/0.861 | 0.938/0.940/0.940 | 0.0561/0.0551/0.0568 | 17/16/19 (of 21) |
| 8 | 576 | 0.865/0.858/0.865 | 0.971/0.964/0.971 | 0.0326/0.0372/0.0320 | 3/1/3 (of 3) |

| Condition | Exact recall | Fuzzy recall | CER | Label coverage | Label recovery | Erased tokens | Token ink mean / min |
|---|---:|---:|---:|---:|---:|---:|---|
| orig | 0.8622 | 0.9446 | 0.1606 | 0.8949 | 0.8113 | 0 | 1.0000 / 1.0000 |
| mask | 0.8609 | 0.9403 | 0.1639 | 0.9218 | 0.8356 | 19 | 0.9908 / 0.0000 |
| clean | 0.8606 | 0.9433 | 0.1931 | 0.9084 | 0.8410 | 0 | 0.9976 / 0.5789 |

## Metrics at 300 DPI

| Page | Ref words | Exact recall orig/mask/clean | Fuzzy recall orig/mask/clean | CER orig/mask/clean | Labels recovered orig/mask/clean |
|---:|---:|---|---|---|---|
| 1 | 342 | 0.842/0.819/0.848 | 0.933/0.906/0.939 | 0.2290/0.2456/0.2301 | 42/41/42 (of 50) |
| 2 | 249 | 0.835/0.847/0.831 | 0.908/0.920/0.908 | 0.3173/0.3518/0.3759 | 71/79/75 (of 85) |
| 3 | 376 | 0.878/0.880/0.883 | 0.939/0.942/0.947 | 0.1652/0.1641/0.2314 | 39/39/41 (of 51) |
| 4 | 302 | 0.828/0.844/0.828 | 0.911/0.927/0.911 | 0.3275/0.3335/0.3395 | 52/53/52 (of 73) |
| 5 | 264 | 0.867/0.864/0.867 | 0.958/0.955/0.955 | 0.0510/0.0510/0.1383 | 51/51/48 (of 55) |
| 6 | 341 | 0.886/0.880/0.877 | 0.953/0.947/0.944 | 0.1762/0.1762/0.1955 | 29/29/30 (of 33) |
| 7 | 548 | 0.850/0.849/0.854 | 0.951/0.949/0.956 | 0.0568/0.0483/0.0534 | 16/13/18 (of 21) |
| 8 | 576 | 0.859/0.852/0.859 | 0.972/0.965/0.972 | 0.0336/0.0381/0.0336 | 3/1/3 (of 3) |

| Condition | Exact recall | Fuzzy recall | CER | Label coverage | Label recovery | Erased tokens | Token ink mean / min |
|---|---:|---:|---:|---:|---:|---:|---|
| orig | 0.8566 | 0.9446 | 0.1464 | 0.9111 | 0.8167 | 0 | 1.0000 / 1.0000 |
| mask | 0.8542 | 0.9420 | 0.1510 | 0.9191 | 0.8248 | 17 | 0.9919 / 0.0000 |
| clean | 0.8572 | 0.9460 | 0.1698 | 0.9434 | 0.8329 | 0 | 0.9977 / 0.6933 |

## Printed text destroyed by the mask

A reference token counts as destroyed when <=10% of its dark pixels survive in the variant raster. Tokens are Poppler word boxes from the PDF text layer; the detected field id is informational only and is never an OCR input.

### 200 DPI

| Page | Token | Detected field | Mask ink |
|---:|---|---|---:|
| 1 | `Alle` | f_p0_0001 | 0.000 |
| 1 | `Einträge` | f_p0_0001 | 0.000 |
| 1 | `zurücksetzen` | f_p0_0001 | 0.000 |
| 1 | `Stand:` | f_p0_0002 | 0.000 |
| 1 | `Januar` | f_p0_0002 | 0.000 |
| 1 | `2023` | f_p0_0002 | 0.000 |
| 1 | `Name` | f_p0_0009 | 0.000 |
| 1 | `ja` | f_p0_0032 | 0.000 |
| 1 | `nein` | f_p0_0032 | 0.000 |
| 6 | `m` | f_p5_0010 | 0.000 |
| 6 | `2` | f_p5_0010 | 0.000 |
| 6 | `Euro` | f_p5_0017 | 0.000 |
| 7 | `Anschrift` | f_p6_0009 | 0.000 |
| 7 | `Wichtige` | - | 0.000 |
| 7 | `Hinweise` | - | 0.000 |
| 8 | `Ort,` | f_p7_0002 | 0.000 |
| 8 | `Datum` | f_p7_0002 | 0.000 |
| 8 | `Ort,` | f_p7_0005 | 0.000 |
| 8 | `Datum` | f_p7_0005 | 0.000 |

Line-clean destroyed tokens: 0; original destroyed tokens: 0.
Page 1 mask tokens (9): `Alle`, `Einträge`, `zurücksetzen`, `Stand:`, `Januar`, `2023`, `Name`, `ja`, `nein`. This reproduces the independent page-1 observation; the Poppler word split has one `Name` token, while a different word split counts a second `Name` occurrence.

### 300 DPI

| Page | Token | Detected field | Mask ink |
|---:|---|---|---:|
| 1 | `Alle` | f_p0_0001 | 0.000 |
| 1 | `Einträge` | f_p0_0001 | 0.000 |
| 1 | `zurücksetzen` | f_p0_0001 | 0.000 |
| 1 | `Stand:` | f_p0_0002 | 0.000 |
| 1 | `Januar` | f_p0_0002 | 0.000 |
| 1 | `2023` | f_p0_0002 | 0.000 |
| 1 | `Name` | f_p0_0009 | 0.000 |
| 1 | `ja` | f_p0_0032 | 0.000 |
| 1 | `nein` | f_p0_0032 | 0.000 |
| 6 | `m` | f_p5_0010 | 0.000 |
| 6 | `2` | f_p5_0010 | 0.000 |
| 7 | `Anschrift` | f_p6_0007 | 0.000 |
| 7 | `Wichtige` | - | 0.081 |
| 8 | `Ort,` | f_p7_0002 | 0.000 |
| 8 | `Datum` | f_p7_0002 | 0.000 |
| 8 | `Ort,` | f_p7_0005 | 0.000 |
| 8 | `Datum` | f_p7_0005 | 0.000 |

Line-clean destroyed tokens: 0; original destroyed tokens: 0.
Page 1 mask tokens (9): `Alle`, `Einträge`, `zurücksetzen`, `Stand:`, `Januar`, `2023`, `Name`, `ja`, `nein`. This reproduces the independent page-1 observation; the Poppler word split has one `Name` token, while a different word split counts a second `Name` occurrence.

## Label spans inside detected field rectangles

Only GT labels whose span has >=50% of its area inside a detected field rectangle are listed. Ink retention is measured on the original raster inside the span.

### 200 DPI

| Page | Field | Span | Detected field | Ink orig/mask/clean | OCR char recall orig/mask/clean |
|---:|---|---|---|---|---|
| 1 | p01-text-003 | `Name` | f_p0_0009 | 1.000/0.000/1.000 | 1.000/0.000/1.000 |
| 1 | p01-check-011 | `ja` | f_p0_0032 | 1.000/0.000/1.000 | 0.000/0.000/0.000 |
| 1 | p01-check-012 | `nein` | f_p0_0032 | 1.000/0.000/1.000 | 0.750/0.000/0.750 |
| 6 | p06-text-008 | `Euro` | f_p5_0017 | 1.000/0.000/1.000 | 1.000/0.000/1.000 |
| 7 | p07-text-005 | `Anschrift` | f_p6_0009 | 1.000/0.000/1.000 | 1.000/0.000/1.000 |
| 8 | p08-text-002 | `Ort, Datum` | f_p7_0002 | 1.000/0.000/1.000 | 1.000/0.000/1.000 |
| 8 | p08-text-003 | `Ort, Datum` | f_p7_0005 | 1.000/0.000/1.000 | 1.000/0.000/1.000 |

### 300 DPI

| Page | Field | Span | Detected field | Ink orig/mask/clean | OCR char recall orig/mask/clean |
|---:|---|---|---|---|---|
| 1 | p01-text-003 | `Name` | f_p0_0009 | 1.000/0.000/1.000 | 1.000/0.000/1.000 |
| 1 | p01-check-011 | `ja` | f_p0_0032 | 1.000/0.000/1.000 | 0.000/0.000/0.000 |
| 1 | p01-check-012 | `nein` | f_p0_0032 | 1.000/0.000/1.000 | 1.000/0.000/1.000 |
| 7 | p07-text-005 | `Anschrift` | f_p6_0007 | 1.000/0.000/1.000 | 1.000/0.000/1.000 |
| 8 | p08-text-002 | `Ort, Datum` | f_p7_0002 | 1.000/0.000/1.000 | 1.000/0.000/1.000 |
| 8 | p08-text-003 | `Ort, Datum` | f_p7_0005 | 1.000/0.000/1.000 | 1.000/0.000/1.000 |

## PDF primitive inventory

The common document-primitives model (`info_loss.model`) separates producer evidence from interpretation. The Wohngeld source is a tagged, permission-encrypted AcroForm PDF.

| Primitive | Availability | Evidence |
|---|---|---|
| Text lines, word boxes | available | MuPDF stext lines and Poppler word boxes |
| Character boxes and baselines | available | MuPDF `char` quads with `x`,`y` origin |
| Font names and sizes | available | MuPDF stext `font` elements |
| Font dictionaries, widths, embedding | partial | 67 font objects, 29 with widths, 14 embedded; per-glyph advances are not resolved |
| Vector strokes and fills | available | 207 stroke and 2476 fill operators, 6657 rectangles |
| Line widths | available | [0.285, 0.315, 0.343, 0.75] pt |
| Dash arrays | missing | 0 `d` operators in this document; MuPDF trace omits them |
| AcroForm widgets | available | 387 widgets, 387 with rects, 387 with tooltips, 156 with parent links |
| Widget hierarchy and tooltips | available | qpdf object graph `/T`, `/TU`, `/Parent`; tooltips are metadata, not visible labels |
| Tagged structure | available | 909 structure elements, 368 MCIDs; tags {'/Figure': 1, '/Form': 252, '/P': 40, '/Sect': 3, '/TD': 315, '/TH': 109, '/TR': 158, '/Table': 31} |
| XFA | absent | catalog has no `/XFA` |
| Object order | available | 3174 objects; page `/Contents` arrays preserve stream order |
| Raster pages | available | OCR words with confidence and boxes; no PDF-only evidence (enforced by the model) |

Missing or partially resolved primitives:

- MuPDF trace exposes stroke width and colour but no dash array; dashes are read separately from the content stream.
- Font glyph advance widths are present in the font dictionaries but are not resolved to per-character advances.
- Text render mode 3 (invisible) occurs in the content stream; the text layer may contain non-painted characters.
- Pixel alpha, blend modes and tile patterns are not part of the primitive model.

## Label findings

- 200 DPI: label coverage orig/mask/clean 0.8949/0.9218/0.9084; recovery 0.8113/0.8356/0.8410; missing labels 70/61/59.
- 300 DPI: label coverage orig/mask/clean 0.9111/0.9191/0.9434; recovery 0.8167/0.8248/0.8329; missing labels 68/65/62.

Aggregate label coverage and recovery are slightly higher for the mask than for the original, consistent with changed OCR segmentation. That aggregate gain hides the concrete loss: every label span that a detected field covers is erased completely. Per-label recovery changes are 200 DPI +17/-8; 300 DPI +10/-7; the erased inside-field spans are among the losses. Line-clean recovers labels at least as well as the original and keeps all label ink.

## General fix proposal

1. **Mask values, not fields.** Compute the field interior minus a protected text band. The band is the printed label line (text-like components with normal character height), not the whole detected rectangle.
2. **Protect text-like ink inside a field.** Before whitening, classify connected ink components. A component no taller than about twice the median character height and aligned with a text line is printed text and must survive; only background fill and ruling lines are erased.
3. **Prefer line removal over area whitening, but measure it.** The line-cleaned control destroyed no reference tokens, yet word recall moved slightly and CER rose from 0.1606 to 0.1931 at 200 DPI. Ink preservation alone is not enough; a detector change must be gated on both recall and CER.
4. **Split label from value.** When a detector swallows a label, emit two rectangles: the label band (not masked, used for OCR/anchoring) and the value band (masked). This also fixes `Name`, `ja`/`nein`, `Ort`/`Datum` and `Anschrift` cases.
5. **Use PDF primitives before OCR on digital PDFs.** The text layer, widget rects and vector rules give exact label geometry; AcroForm tooltips are metadata and must not be treated as visible labels.
6. **Regression gate.** On this fixture the mask must destroy zero reference tokens and keep 100% of label-span ink; label coverage must not fall below the original condition.

## Limitations

- Tesseract has only the `eng` model installed; German umlauts and compound words are recognised by an English model. Absolute CER is diagnostic, not a German OCR benchmark. The result is the relative comparison of original, mask and line-clean under identical settings.
- Word recall and CER use a folded text normaliser (umlauts folded, punctuation removed) shared by all conditions. Raw OCR text is preserved in the JSON.
- The reference text layer and the GT labels are independent of the raster pipeline; they are never drawn into a raster or passed to OCR.
- Widget tooltips are metadata. They are inventoried but not used as label ground truth.

## Per-page and per-label evidence

`report.json` contains every page result, every GT label result, every destroyed token and every label-inside-field row for both DPIs. This Markdown report is generated from it.
