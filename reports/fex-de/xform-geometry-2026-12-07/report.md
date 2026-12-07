# Cross-form geometry diagnosis — FEX-DE (2026-12-07)

| Field | Value |
|---|---|
| Task | `xform-geometry` |
| Role | worker |
| Base | `main` `3f87ecd` |
| Branch | `fex-de-xform-geom` |
| GT | `crossform-gt-2026-12-07` — 38 forms, 5,349 fields |
| Development run | `run-20261206-crossform-fix-on` (`f0685e8`, recall reconstruction on) |
| Development off run | `run-20261206-crossform-fix-off` |
| Validation run | `run-20261207-crossform-gt-validation` (`3a8b4a0`) |
| Metric | official `tools/metrics/field_metrics.dart` (IoU >= 0.5, greedy, official normalizer) |
| Evidence | `reports/fex-de/xform-geometry-2026-12-07/` |

No product code, scorer, GT, threshold or model was changed. GT is read only after
the prediction set is fixed. No GT label and no PDF text layer is used as
recognition input.

## 1. Result

The gap is detection, not labels. On the frozen 38-form baseline the product
matches 3,153 of 5,349 GT fields (recall 0.5895, precision 0.7726, F1 0.6687).
2,196 fields are missing and 928 predictions are false.

Two general findings dominate:

1. **The native AcroForm path is dead in production.** The detector can append
   native PDF field rectangles, but the editor builds every analysis page with
   `DocumentAnalysisPage.fromGeometry`, which supplies no native fields. All 38
   scored corpus forms are digital PDFs with AcroForm widgets. Reading those
   widgets as document-bound evidence adds 2,190 fields that the mask run never
   sees. A merged native-wins prediction set reaches recall 1.0000 and
   type-agnostic F1 0.9310 (0.9202 without the mask prototypes). This is a
   structural ceiling, not an independent accuracy estimate: the GT is itself
   built from the same AcroForm widgets.
2. **The mask-only path fails on weak or absent geometry.** Strong vector borders
   (IoU >= 0.8) miss 116/1,796 fields (6.5 %); weak borders (IoU < 0.8) miss
   496/701 (70.8 %); writing lines miss 841/1,199 (70.1 %); fields with no vector
   evidence miss 743/1,653 (45.0 %). Fields with an embedded caption inside a
   fill rectangle miss 390/435 (89.7 %). These are general layout properties, not
   form identities.

Mask-only, prediction-only prototypes give a smaller but clean gain:
+99 true positives, -135 false positives, precision 0.7726 -> 0.8040, recall
0.5895 -> 0.6080, F1 0.6687 -> 0.6924, fully correct 1,567 -> 1,644. The current
post-OCR reconstruction adds 19 candidates: 17 true new, 2 false, 0 lost. It
raises BAföG F1 from 0.3874 to 0.4091 and leaves Bürgergeld unchanged.

## 2. Inputs and method

The official matcher was re-implemented in Python and checked against the
committed `metrics/<form>.metrics.json` for all 38 forms: matched pairs,
prediction count and GT count agree on every form (0 mismatches), with 3,153
matched, 4,081 predictions and 5,349 GT fields in total. `diagnosis.json` and
`native.json` carry the aggregates; `analyze.py` and `native_scan.py` reproduce
them.

Retained runs are used because the fresh 39-form run on `3f87ecd`
(`run-20261207-crossform-main-3f87ecd`) failed at Flutter VM-service connect
before the first form; no form record was produced. The sibling cross-form
optimizer harness (branch `fex-de-xform-opt`, commit `172a402`) was used only
for label and fully-correct metrics; its frozen baseline reproduces the same
official counters.

## 3. Baseline per family

| Family | Forms | GT | Pred | TP | FP | FN | P | R | F1 | same P | same R | same F1 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| wohngeld | 4 | 1429 | 1349 | 1020 | 329 | 409 | 0.7561 | 0.7138 | 0.7343 | 0.6686 | 0.6312 | 0.6494 |
| buergergeld | 16 | 1230 | 1022 | 820 | 202 | 410 | 0.8023 | 0.6667 | 0.7282 | 0.6986 | 0.5805 | 0.6341 |
| bafoeg | 10 | 822 | 405 | 251 | 154 | 571 | 0.6198 | 0.3054 | 0.4091 | 0.6148 | 0.3029 | 0.4059 |
| rente | 3 | 1031 | 582 | 536 | 46 | 495 | 0.9210 | 0.5199 | 0.6646 | 0.8454 | 0.4772 | 0.6100 |
| justiz | 5 | 837 | 723 | 526 | 197 | 311 | 0.7275 | 0.6284 | 0.6744 | 0.6113 | 0.5281 | 0.5667 |
| **all** | 38 | 5349 | 4081 | 3153 | 928 | 2196 | **0.7726** | **0.5895** | **0.6687** | **0.6859** | **0.5233** | **0.5936** |

Same-type detection is lower than type-agnostic detection in every family. The
largest gaps are Rente (width/height are good when matched, but 495 fields are
missing) and BAföG (571 missing, 154 false). Justiz has 155 of 526 matched pairs
with IoU below 0.6.

## 4. Missing fields (2,196)

| Family | no cand | inner box | superset | shifted | partial | merged | fragment | total |
|---|---|---|---|---|---|---|---|---|
| wohngeld | 155 | 56 | 106 | 34 | 58 | 0 | 0 | 409 |
| buergergeld | 406 | 0 | 4 | 0 | 0 | 0 | 0 | 410 |
| bafoeg | 487 | 1 | 3 | 34 | 38 | 7 | 1 | 571 |
| rente | 477 | 0 | 0 | 16 | 2 | 0 | 0 | 495 |
| justiz | 263 | 34 | 3 | 2 | 2 | 7 | 0 | 311 |
| **all** | 1788 | 91 | 116 | 86 | 100 | 14 | 1 | 2196 |

- `no_candidate_near` dominates (1,788 of 2,196). The detector emits nothing
  overlapping the GT field at all; it is not a threshold or boundary miss.
- 293 missing fields do have a 0.3-0.5 IoU candidate. 91 are an inner box that
  is too small, 116 are a prediction that is a superset of the GT (mostly the
  label plus the writing area), and 86 are shifted.
- Fragmentation is not a mask failure mode here: 1 GT field is covered by two
  predictions, and no prediction is internally split. The product proposes one
  rectangle per field, either at the right place or not at all.
- 14 GT fields are swallowed by a prediction that is matched to a neighbour:
  7 BAföG wide `Datum`/`Unterschrift` bands added by the post-OCR
  reconstruction, and 7 Justiz widgets (5 stacked duplicate widgets in
  `justiz-mahnbescheid-nur` plus 2 wide or neighbour merges).

### 4.1 Structural cause rates

| Family | strong border (IoU>=0.8) | weak border (IoU<0.8) | writing line | no vector |
|---|---|---|---|---|
| wohngeld | 51/505 (10.1%) | 62/89 (69.7%) | 0/0 (0.0%) | 296/835 (35.4%) |
| buergergeld | 0/538 (0.0%) | 0/0 (0.0%) | 102/164 (62.2%) | 308/528 (58.3%) |
| bafoeg | 33/238 (13.9%) | 398/440 (90.5%) | 80/80 (100.0%) | 60/64 (93.8%) |
| rente | 21/389 (5.4%) | 1/1 (100.0%) | 445/545 (81.7%) | 28/96 (29.2%) |
| justiz | 11/126 (8.7%) | 35/171 (20.5%) | 214/410 (52.2%) | 51/130 (39.2%) |

Strong borders are almost solved; weak borders, writing lines and no-vector
layouts are not. The same pattern appears in every family.

### 4.2 Embedded captions

A GT field has an embedded caption when a printed label rectangle lies inside
its vector fill rectangle. Those fields miss 390/435 (89.7 %); fields without
one miss 1,806/4,914 (36.8 %). BAföG is the extreme: 384/425 fill-rect fields
with an embedded caption are missing (90.4 %), while BAföG fill-rect fields
without one miss 47/253 (18.6 %). The existing post-OCR reconstruction targets
exactly this pattern but only appends 19 candidates in 10 BAföG forms.

### 4.3 Symbols

All 308 Bürgergeld radio widgets are missing. They are 12 x 12 pt, have no
vector evidence, and sit at the left margin (`x = 57 pt`); no prediction comes
within 27 pt. The 135 other radios in BAföG and Wohngeld have a fill rectangle
and are matched 135/135. The failure is the unfilled circular symbol, not the
radio role.

### 4.4 Tables and writing lines

Writing lines are the largest single cause: 841/1,199 GT writing-line fields
are missing (Rente 445/545, Justiz 214/410, Bürgergeld 102/164, BAföG 80/80).
734 of the 841 have no prediction centre within 60 pt and 107 share a row with a
matched field, so row completion cannot repair most of them; a writing-line
detector is required.

Dense row context alone is not the cause: BAföG rows with 4+ neighbours miss
86/86, while Justiz rows with 4+ neighbours miss only 20/141. The BAföG rows are
fill-rect cells split by an in-cell caption.

## 5. False predictions (928)

| Family | isolated | near miss | printed label | partial overlap | inside GT | total |
|---|---|---|---|---|---|---|
| wohngeld | 115 | 195 | 1 | 18 | 0 | 329 |
| buergergeld | 132 | 2 | 68 | 0 | 0 | 202 |
| bafoeg | 84 | 34 | 3 | 33 | 0 | 154 |
| rente | 21 | 16 | 6 | 2 | 1 | 46 |
| justiz | 122 | 39 | 16 | 2 | 18 | 197 |
| **all** | 474 | 286 | 94 | 55 | 19 | 928 |

- 474 are isolated candidates. Most are line-height printed text blocks
  (height about 12 pt) that the printed-graphic filter did not remove. 94 more
  cover a printed label rectangle.
- 286 are near-misses of a GT field; they are the same objects as the 293
  near-miss missing fields, so one boundary fix repairs both sides.
- 55 partially overlap a GT field; 19 sit inside a GT field but below the match
  threshold.
- There are no duplicate predictions at IoU >= 0.5. One prediction is covered
  >= 30 % by another; 10 GT fields have two predictions covering >= 30 % of the
  field; 4 Justiz predictions match two or more GT fields, all on the same
  stacked-widget page.
- Signature handling is pure false positive in the mask path: 2 GT signature
  fields, 0 matched, 27 signature predictions, all false (`signature_area` cue
  0/27 precision). Both GT signatures are in `justiz-pkh-erklaerung`.

Cue precision is a useful filter signal but not sufficient: `small_square`
0.878, `box` 0.698, `ocr_alignment_below` 0.790, `ocr_alignment_right` 0.526,
`numeric_context` 0.368, `signature_area` 0.000.

## 6. Wrong boundaries on matched pairs

| Family | matched | IoU median | IoU<0.6 | cov<0.8 | spill>0.2 |
|---|---|---|---|---|---|
| wohngeld | 1020 | 0.683 | 61 | 460 | 395 |
| buergergeld | 820 | 0.879 | 0 | 220 | 61 |
| bafoeg | 251 | 0.656 | 3 | 206 | 40 |
| rente | 536 | 0.937 | 42 | 13 | 84 |
| justiz | 526 | 0.782 | 155 | 173 | 102 |

- 1,545 matched checkboxes: 1,025 have coverage < 0.8. The median predicted side
  is 0.833 of the GT side. The detector reports the inner ink square, not the
  drawn control.
- 1,585 matched text fields: 667 spill more than 20 % outside the GT rectangle
  (the candidate includes the printed label or a neighbouring cell). 40 text
  fields are cut short.
- 261 matched pairs have IoU < 0.6; Justiz contributes 155 of them.

## 7. Post-OCR reconstruction effect

| Family | GT | off pred | on pred | off P | on P | off R | on R | off F1 | on F1 |
|---|---|---|---|---|---|---|---|---|---|
| bafoeg | 822 | 386 | 405 | 0.6062 | 0.6198 | 0.2847 | 0.3054 | 0.3874 | 0.4091 |
| buergergeld | 1230 | 1022 | 1022 | 0.8023 | 0.8023 | 0.6667 | 0.6667 | 0.7282 | 0.7282 |
| **dev 26** | 2052 | 1408 | 1427 | 0.7486 | 0.7505 | 0.5136 | 0.5219 | 0.6092 | 0.6157 |

The reconstruction is append-only; no baseline match is lost. It adds 19
candidates in all 10 BAföG forms: 17 match an unmatched GT field, 2 are false
additions (IoU 0.44 and 0.47, both just below threshold), 0 duplicate an
already-matched GT, 0 lost. BAföG precision 0.6062 -> 0.6198, recall
0.2847 -> 0.3054, F1 0.3874 -> 0.4091. Bürgergeld adds nothing and does not
change.

7 of the 11 date/signature additions cover a second GT field: GT has two
adjacent widgets (`Datum` and `Unterschrift`) while the reconstructed band spans
both. One band can match only one GT, so the second remains missing. A general
split at the caption's own field break (not a fixed midpoint) recovers +9 TP and
+1 FP in the lab. Splitting every wide band at the midpoint is rejected: it
loses 368 TP and adds 842 FP.

No paired reconstruction-off run exists for Wohngeld, Rente or Justiz, so the
stage's effect in those families is not separately measurable from the retained
artifacts.

## 8. Native AcroForm path

### 8.1 Architecture

The detector already accepts `nativePdfFields` per page and appends a native
rectangle unless a detected candidate overlaps it at IoU >= 0.5
(`form_field_detector.dart`, `_nativeMeasurement`, `_nativeOverlaps`). The
application layer forwards `page.nativePdfFields` to the detector. But
`DocumentAnalysisPage.fromGeometry` never supplies any, and the editor builds
every page with that factory. The only non-empty injections in the repository
are tests. The code comment states it directly: "Production currently supplies
none; the door is open for an importer that has the metadata."

Two limitations follow:

- the API carries only a rectangle, not the AcroForm field type or flags;
- on overlap the current rule lets the mask candidate win, not the native
  rectangle.

### 8.2 Extraction and measurement

Native widgets were extracted directly from each corpus PDF's AcroForm with
qpdf, using the project's extractor primitives. Labels, text-layer runs and
vector traces were discarded. The extraction reproduces 5,349 paper fields over
38 forms and excludes 21 widgets: 8 hidden plus 5 calculation helpers in
`justiz-durchsuchungsanordnung` (13), 2 pushbuttons in
`wohngeld-bayern-mietzuschuss`, and 5 calculation helpers plus 1 pushbutton in
`wohngeld-bayern-verdienstbescheinigung`. Per-form counts are in `native.json`.

| Set | TP | FP | P | R | F1 | same TP | same F1 |
|---|---|---|---|---|---|---|---|
| mask only (current) | 3153 | 928 | 0.7726 | 0.5895 | 0.6687 | 2799 | 0.5936 |
| mask only + prototypes | 3252 | 793 | 0.8040 | 0.6080 | 0.6924 | 2898 | 0.6170 |
| native only (AcroForm type) | 5349 | 0 | 1.0000 | 1.0000 | 1.0000 | 5349 | 1.0000 |
| native only (rect-inferred type) | 5349 | 0 | 1.0000 | 1.0000 | 1.0000 | 4833 | 0.9035 |
| merged, mask wins (current rule) | 5343 | 928 | 0.8520 | 0.9989 | 0.9196 | 4989 | 0.8587 |
| merged, native wins | 5349 | 928 | 0.8522 | 1.0000 | 0.9202 | 5349 | 0.9202 |
| merged, native wins + improved mask | 5349 | 793 | 0.8709 | 1.0000 | 0.9310 | 5349 | 0.9310 |
| merged, native wins + improved mask, rect-inferred type | 5349 | 793 | 0.8709 | 1.0000 | 0.9310 | 4833 | 0.8412 |

- Native additions: 2,190 widgets have no overlapping mask prediction
  (Wohngeld 409, Bürgergeld 410, BAföG 571, Rente 495, Justiz 305). 3,159 native
  widgets duplicate a mask true positive. No native widget overlaps a mask false
  positive.
- Mask-wins merge (current detector rule) loses 6 Justiz GT fields because a
  mask candidate overlaps several native widgets (stacked or merged). Native-wins merge
  keeps all 5,349 and also corrects 354 wrong mask types.
- The merged detection gain is general across all five families:

| Family | mask F1 | merged F1 | merged same F1 (rect type) | native additions |
|---|---|---|---|---|
| wohngeld | 0.7343 | 0.9169 | 0.8726 | 409 |
| buergergeld | 0.7282 | 0.9308 | 0.9308 | 410 |
| bafoeg | 0.4091 | 0.9174 | 0.7578 | 571 |
| rente | 0.6646 | 0.9800 | 0.6996 | 495 |
| justiz | 0.6744 | 0.9123 | 0.9025 | 305 |

### 8.3 Type and label caveat

The native API carries a rectangle only. The detector infers `checkbox` versus
`text` from the rectangle (`_nativeMeasurement`). With that inference the merged
same-type F1 is 0.8412; if the AcroForm type is carried through, it is 0.9310.
The missing 516 same-type true positives are almost entirely multiline fields
(Rente 295, BAföG 143, Wohngeld 69).

Label metrics for native and merged sets are not measurable in this geometry
lab. The native candidates carry no label; in production they enter the same
OCR/FieldTyping/assembly stage as mask candidates and receive labels there. A
native-enabled corpus run is required to report label accuracy, end-to-end label
recall and fully-correct fields. Do not read the zero labels of a geometry-only
native simulation as a production result.

Mask-only label and fully-correct metrics, measured with the official
implementation:

| Set | matched | pred | label acc | label cov | E2E | label F1 | fully | fully rate |
|---|---|---|---|---|---|---|---|---|
| mask only (current) | 3153 | 4081 | 0.5834 | 0.9296 | 0.3360 | 0.3988 | 1567 | 0.2930 |
| mask only + prototypes | 3252 | 4045 | 0.5899 | 0.9284 | 0.3503 | 0.4176 | 1644 | 0.3073 |

| Family | label acc current | label acc improved | fully current | fully improved | fully count improved |
|---|---|---|---|---|---|
| wohngeld | 0.6728 | 0.6857 | 0.4080 | 0.4437 | 634 |
| buergergeld | 0.7429 | 0.7429 | 0.4211 | 0.4211 | 518 |
| bafoeg | 0.6374 | 0.6462 | 0.1946 | 0.2044 | 168 |
| rente | 0.2463 | 0.2463 | 0.0980 | 0.0980 | 101 |
| justiz | 0.4872 | 0.4917 | 0.2449 | 0.2664 | 223 |

## 9. Prototypes (prediction-only, no form rules)

| Variant | TP | FP | P | R | F1 | same F1 |
|---|---|---|---|---|---|---|
| base | 3153 | 928 | 0.7726 | 0.5895 | 0.6687 | 0.5936 |
| checkbox min side 6 pt | 3243 | 838 | 0.7947 | 0.6063 | 0.6878 | 0.6127 |
| checkbox scale 1.20 | 3243 | 838 | 0.7947 | 0.6063 | 0.6878 | 0.6127 |
| gated Datum/Unterschrift split | 3162 | 929 | 0.7729 | 0.5911 | 0.6699 | 0.5949 |
| mask improved (combined) | 3252 | 793 | 0.8040 | 0.6080 | 0.6924 | 0.6170 |
| rejected: tall text trim | 3100 | 981 | 0.7596 | 0.5795 | 0.6575 | 0.5832 |

- **Checkbox footprint calibration** is the one large safe mask-only win. Set a
  minimum drawn side of 6 pt (or scale by 1.20 about the centre). It converts 90
  near-miss checkboxes (Wohngeld +56, Justiz +34) with zero losses in any
  family, and it repairs boundary geometry for already matched boxes: median
  checkbox IoU 0.694 -> 0.899, coverage < 0.8 falls from 1,025 to 218.
- **Gated `Datum`/`Unterschrift` band split** adds +9 TP and +1 FP, all in
  BAföG. The split point must come from the caption's field break; a geometric
  midpoint is rejected.
- **Generic mask signature suppression** removes 27 false positives with zero
  true positives. Generic geometry cannot find a printed signature area.
- **Line-height printed-text filter** (height <= 13.5 pt, assigned label >= 30
  characters, label to the left) removes 19 false positives with zero true
  positives. It is small; the remaining 455 isolated false candidates need
  stronger printed-graphic features than the retained records carry.
- **Combined mask improvement**: +99 TP, -135 FP, P 0.8040, R 0.6080,
  F1 0.6924, same-type F1 0.6170, fully correct 1,644/5,349 (0.3073).
- Rejected: trimming every tall text candidate to a standard writing height
  loses 53 TP and adds 53 FP; splitting every wide band loses 368 TP and adds
  842 FP.
- Not prototyped: trimming the 116 label+field supersets. The rule needs the
  OCR label span, which the retained records do not carry. Using GT label
  rectangles to place the cut would be a GT oracle and is excluded.

## 10. Prioritized geometry plan

### P0 — use native AcroForm structure when the source is a digital PDF

1. Add a PDF importer that extracts AcroForm widget rectangles and field types
   (`/FT`, `/Ff`, annotation flags) and passes them per page as
   `nativePdfFields`. Filter hidden, no-view, pushbutton and calculation-helper
   widgets as the extractor does.
2. Extend the native DTO beyond `DisplayRect` to carry the native kind and type.
   Without it, merged same-type F1 is 0.8412; with it, 0.9310.
3. Prefer the native rectangle when a mask candidate overlaps it. The current
   mask-wins rule loses 6 GT fields on stacked Justiz widgets and 354 correct
   types. With native-wins and the mask prototypes, type-agnostic
   P/R/F1 = 0.8709/1.0000/0.9310 on all 38 forms, and same-type F1 is 0.9310 if
   the type is carried.
4. Keep the mask path for scans, print-only editions and static PDFs. All 38
   scored forms happen to have AcroForm; the static Justiz form and print
   editions still need the mask path.

Expected: 2,190 new native widgets; together with 6 GT fields already covered
by a mask candidate on stacked widgets, recall 0.5895 -> 1.0000, F1
0.6687 -> 0.9310. False positives stay 793 after the mask prototypes.

### P1 — close the mask-only structural gaps (scans and print editions)

1. **Writing-line row detector**: 841/1,199 missing, 734 with no prediction
   within 60 pt. Rente 445, Justiz 214, Bürgergeld 102, BAföG 80. Ceiling if all
   841 are recovered with no false additions: P 0.8377, R 0.7652, F1 0.7998
   (from the improved mask baseline). This is the largest mask-only recall item.
2. **Checkbox footprint**: 1,025/1,545 matched boxes have coverage < 0.8; a
   6 pt minimum side gives +90 TP and -90 FP with no family loss. Implement as
   "report the drawn control, not the inner ink square", with a stroke-rect snap
   when available.
3. **Weak stroke/fill borders**: 496/701 missing at vector IoU < 0.8 versus
   116/1,796 at IoU >= 0.8. BAföG 398/440, Wohngeld 62/89, Justiz 35/171.
   Accept and snap to partial frames instead of requiring a closed strong frame.
4. **Embedded-caption cells**: 390/435 missing (BAföG 384/425). Extend the
   existing reconstruction, which currently accepts only 19 BAföG candidates,
   and split combined `Datum`/`Unterschrift` bands at the caption field break
   (+9 TP/+1 FP measured).
5. **Circular radio symbols**: 308/308 Bürgergeld radios missing; the 135 radios
   with fill rectangles match. Detect unfilled 12 pt circles as symbols (relax
   square-frame coverage or add a circle model).

### P2 — precision and boundary repair

1. Suppress generic mask signature candidates until a signature model exists:
   -27 FP, 0 TP.
2. Line-height printed-text filter: -19 FP, 0 TP. Wire the existing
   printed-graphic rule to line-height text blocks; the retained records expose
   only cues, not fill/ink features.
3. Trim label+field supersets (116 missing, Wohngeld 106) using OCR label spans.
   Measure only in a native/OCR-enabled run; do not use GT labels to place cuts.
4. Checkbox boundary calibration is already P1; it also raises mean matched IoU.

### P3 — merged and duplicate structure

1. 14 merged GT fields: 7 BAföG wide bands, 6 Justiz stacked widgets, 1
   label-merged cell. The six Justiz GT fields lost by mask-wins are 5 stacked duplicate widgets
   plus 1 wide neighbour merge; native-wins covers them. The BAföG seven are covered by the caption-break
   split.
2. 1 fragmented GT field and 1 prediction covered >= 30 % by another; no
   duplicate predictions at IoU >= 0.5. No broad duplicate-merge machinery is
   justified by this GT.
3. 4 Justiz predictions match two or more GT fields; all are stacked AcroForm
   widgets in `justiz-mahnbescheid-nur`, not a product merge error.

## 11. Reproduction, files, limitations

```sh
python3 reports/fex-de/xform-geometry-2026-12-07/analyze.py \
  --gt-root <crossform-gt-2026-12-07> \
  --dev-run <run-20261206-crossform-fix-on> \
  --dev-off-run <run-20261206-crossform-fix-off> \
  --validation-run <run-20261207-crossform-gt-validation> \
  --out reports/fex-de/xform-geometry-2026-12-07/diagnosis.json

python3 reports/fex-de/xform-geometry-2026-12-07/native_scan.py \
  --gt-root <crossform-gt-2026-12-07> \
  --dev-run <run-20261206-crossform-fix-on> \
  --validation-run <run-20261207-crossform-gt-validation> \
  --corpus-root <corpus/fex-de> \
  --extractor <tools/corpus/fex-de/extract_ground_truth.py> \
  --out reports/fex-de/xform-geometry-2026-12-07/native.json
```

Files:

- `diagnosis.json` — baseline, missing/false taxonomy, boundary and cause
  aggregates, reconstruction effect, prototype metrics.
- `native.json` — per-form native widget counts, exclusions, native/mask/merged
  scores, mechanism counts.
- `label-metrics.json` — mask-only label and fully-correct metrics from the
  pinned cross-form optimizer harness.
- `analyze.py`, `native_scan.py` — harnesses; no product code.

Limitations:

- Native-only detection is a structural ceiling. GT and native rectangles share
  the AcroForm source; the independent quantity is the 2,190-field production
  gap, not an accuracy claim of 1.0000.
- The native API carries only rectangles today. The 0.9310 same-type result
  assumes the AcroForm type is carried; rectangle-only inference gives 0.8412.
- Native and merged label metrics require a native-enabled corpus run. This lab
  measures geometry only.
- Reconstruction-off evidence exists only for the 26 development forms. No
  paired off run exists for Wohngeld, Rente or Justiz.
- The fresh `3f87ecd` run failed at VM-service connect before the first form;
  its evidence directory is empty. Retained runs are used, as in the frozen
  cross-form baseline.
- Rights clearance for the corpus is still pending-owner-confirmation. This
  report contains counts and rectangles-derived aggregates, no PDF bytes and no
  personal data.
