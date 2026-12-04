# FEX-DE-03 — Schreibfluchtlinien und Layoutgruppen (issue #443)

| Field | Value |
|---|---|
| Task | `FEX-DE-03` (#443), umbrella #440; depends on the merged FEX-DE-04 refix and #437 P3-2 |
| Date | 2026-12-04 |
| Worktree | `/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/worktrees/fex-de-03-layout` |
| Branch | `fex-de-03-layout` |
| Base | `d92ab9872d00655537d2da83142077c58adf7a5a` (FEX-DE-04 refix + FEX-DE-06H/P3 merged) |
| Code/test commit | `a2901d2bc10719587da8df13da32b8948c1b6166` — `fix(recognition): bound writing-line layout groups and help headers` |
| Correction | `FEX-DE-03-FIX` (2026-12-04): reverted the reviewed left reach and last-option bound, narrowed the help head to ≥3 tokens, corrected this report. See §10. |
| Provider | **SAME_PROVIDER** — `deepseek/deepseek-flash` (owner policy; zai OPEN/unauthorized). Builder, test author and evaluator share the same provider family; independence is procedural (RED overlay, fresh E2E run, hashes). |
| Evidence class | **EMULATOR** for the qualification run below; host-VM for the Dart suites and static gates |
| Verdict | **PARTIAL, honest.** The help-continuation rule is implemented with RED/GREEN tests, all FEX-DE-04 gains are retained and no correct label is lost; `s_p3_0003` now owns the correct header. The reviewed page-median left reach and the last-option bound are reverted to base behaviour (`FEX-DE-03-FIX`); the fused `s_p0_0022` line is back to its base text and `s_p0_0021` is unlabeled. Non-checkbox coverage is unchanged at `0.696296` (not restored), and the unchanged `0.9` label gate remains **FAIL (`0.638889 < 0.9`)**. |

---

## 0. Executive summary

1. **Rules.** A left caption keeps the base `sameRowReachFactor = 40` body-line-height reach; the reviewed page-median replacement was reverted because it dropped legitimate far captions (P1). A checkbox option word has its own 2.5 × line-height reach. The last-option bound was reverted: the row keeps the base open end, so no option is clipped. A wrapped help-chain continuation yields to a genuine shared column header only when the owned line is a lowercase continuation over a hyphen, the chain head is a lowercase fragment of at least three tokens, and the header sits above the chain.
2. **Tests.** Seven tests in `writing_line_layout_test.dart`: mixed far caption, sparse far captions, intended help header, two-token wrapped-caption guard, wrapped-noun guard, single-token-lowercase guard and long single-baseline option. On base `d92ab98` six pass and only the retained help-continuation test fails; on the fixed tree all seven pass. Recognition `555`, application `224`, guards `19`, analyze clean, format unchanged.
3. **E2E (pre-fix `b5f7928` artifact; not a post-fix measurement).** Real `emulator-5554` / API 35 / AVD `T025_Pixel7_API35_KVM_20261115`, GT v2, exact fixture. `TEST_EXIT:0`, `MARKERS_COMPLETE`, `SCORING_EXIT:1` (the known label gate). Label accuracy `0.638889` (base `0.636678`, `+0.002211`), matched `184` (same), mismatched `104` (`−1`), labeled `288` (`−1`), coverage `0.854599`; checkbox `194/162/32`, TP/FN/FP `202/0/0`; type strong `140` / 1 mismatch; CER unchanged `0.0138674884`; export verified, placement `PROVEN`.
4. **Non-checkbox coverage is unchanged at `94/135 = 0.696296`** (matched `22`, mismatched `72`, accuracy `0.234043`) — the benchmark's restoration target is **not** achieved by these layout-only rules. The one label lost (`s_p0_0021`) was the wrong `studentin`; recovering the correct `Beamter/Beamtin` from the fused row line needs OCR word boxes.
5. **Gains retained.** `s_p1_0057` `nein`, `s_p1_0028`/`s_p1_0050` `Derzeit ausgeübte`, `s_p6_0007` address caption, `s_p3_0009` `Höhe der (Brutto-)` are unchanged. `s_p3_0003` moves from `dertem Blatt)` to `Höhe der (Brutto-)`.
6. **Residuals.** `s_p0_0022` is back to the base fused line (`oder Auszubildendelr Derzeit ausgeübte Tätigkeit`); exact splitting needs OCR word boxes. `s_p0_0021` is null instead of the wrong `studentin`. The 0.9 gate and the joint benchmark gates remain FAIL.

---

## 1. State, inputs and scope

| Item | Observed |
|---|---|
| `git rev-parse HEAD` at start | `d92ab9872d00655537d2da83142077c58adf7a5a` |
| Worktree | clean before the first edit |
| Fixture | `Wohngeldantrag.pdf`, 525,339 B, `57f4f3f98671a3c659f131cfd6d58abf5eb80a0a2c585ddd575761fe60c21463`, 8 pages |
| GT | checkbox GT v2, 202 squares, `01cd134d0628cee159b2e6ec1ea8e15536c5f1a5bdd628343f5d30f4c5642b86` |
| Device | `emulator-5554`, API 35, AVD `T025_Pixel7_API35_KVM_20261115`, booted, QEMU |
| E2E evidence | `run-tscn02hu/reports/t403/run-20261204-fex-de-03-layout-final/` |
| Product/corpus/GT/threshold changes | **none.** Only the two recognition sources and one new test file are committed. |

The earlier directory `run-20261204-fex-de-03-layout/` is the first E2E run of the
intermediate code state (before the fused-line gate) and is **superseded**; every
number below is from `…-final`.

---

## 2. Error classes, mechanisms and exact probes

### 2.1 `s_p1_0028` / `s_p1_0050` — same-row reach (reverted)

The base config uses `maxSameRowLabelGapPt = lineHeight × 40` (≈298 pt at the
Wohngeld body line). FEX-DE-03 first replaced it with a page-median statistic;
independent review P1 showed that this drops legitimate far captions on mixed
and sparse measured pages (`Zeile eins`/`Zeile zwei` at 220–240 pt) while
producing no corpus gain. FEX-DE-03-FIX removes `_sameRowLeftReach` and
restores the base rule unchanged. The mixed and sparse reviewer probes are now
positive guards in the test file and reproduce base labels.

### 2.2 Last option zone (`s_p0_0022`, #437 P3-2) — reverted

The attempt bounded the last option at `squareRight + 2 × median adjacent-square
gap` for vertically fused lines. Review P3 showed that the `height > 1.45 ×
median` proxy can also clip a legitimately tall option, and the rule produced
no corpus gain (`s_p0_0022` remained contaminated). FEX-DE-03-FIX removes
`_isVerticallyFused`, `_lastOptionZoneLimit` and the extra boundary helper;
`_rightOptionBoundary` is the base function again. `s_p0_0022` therefore returns
to the base fused label. The unfixed residual is the base line-box limitation:
without OCR word boxes the fused row line cannot be split.

### 2.3 `s_p3_0003` — wrapped help-text fragment blocks the shared header

The cell at `(290.875, 249.75, 84.125 × 28.5)` owned `dertem Blatt)` (gap
44.7 pt), the second line of the help chain
`…/ggf. bitte auf geson-/dertem Blatt)`, instead of the shared header
`Höhe der (Brutto-)` 120.4 pt above. The fix detects the continuation chain
structurally:

* the owned line starts lowercase;
* the line directly above in the same column ends in a hyphen;
* walking the hyphen chain, the head also starts lowercase and has ≥ 3 tokens;
* the shared header qualifies (≥ 2 aligned cells, width ≤ 2 × cell, gap ≤ 300 pt)
  and sits above the chain head.

The ownership is replaced only under those conditions. The attempt-2 regression
class is guarded by three tests: `Verwandt-/schaftsverhältnis` (head `Verwandt-`,
single token, uppercase), `antragstellen-/den Person` (single-token lowercase
head) and `monatliche Bei-/träge` (two-token lowercase head) keep their own line.
`ggf. Geburtsname`, `ja` and the other attempt-2 labels are not continuations of
a hyphen chain and are never touched.

### 2.4 Fused / clipped option words

The proportional character estimate in `_optionLabelInWritableRow` remains the
only word-position source because the OCR port exposes line boxes, not
`Text.Element` word boxes. Exact word boxes are the clean fix and are
documented as the residual (§8); no form-specific vocabulary or coordinate
branch was added.

---

## 3. Implemented rules (code)

All changes are in:

* `packages/feldexa_recognition/lib/src/field_typing.dart`
* `packages/feldexa_recognition/lib/src/document_typography.dart`
* `packages/feldexa_recognition/test/writing_line_layout_test.dart`

| Rule | Where | Bounded by |
|---|---|---|
| Left caption reach | `maxSameRowLabelGapPt` | base 40 × line height (unchanged from `d92ab98`; the page-median attempt was reverted) |
| Right option reach | `FieldTypingConfig.maxSameRowRightLabelGapPt` | 2.5 × line height |
| Last option zone | `_rightOptionBoundary` | base open end; the bounded last-option attempt was reverted |
| Help continuation | `_isHelpContinuationOverride`, `_helpContinuationHead`, `_lineAbove` | hyphen chain + lowercase head of ≥3 tokens + header above the chain |
| Non-caption evidence | `_classify` left branch | bare item numbers/unit annotations stay ranked but are never owned |

No form id, page number, coordinate, label vocabulary or GT value selects a
branch. All statistics are page-intrinsic and deterministic; observation order
does not affect the result (existing order-independence test remains green).

---

## 4. Tests and RED/GREEN evidence

New file: `packages/feldexa_recognition/test/writing_line_layout_test.dart`
(7 tests, real raster → mask → detector → `FieldTyping.assign` path).

| Test | Base `d92ab98` | Fixed tree |
|---|---|---|
| a far table caption keeps its label when near captions dominate | GREEN (`Zeile eins`/`Zeile zwei`) | GREEN |
| a sparse measured page keeps two far table captions | GREEN (`Zeile eins`/`Zeile zwei`) | GREEN |
| a help continuation line yields to the shared column header | **RED** (`dertem Blatt)`) | GREEN (`Höhe der (Brutto-)`) |
| a two-token wrapped caption keeps its nearer line | GREEN (`träge`) | GREEN (`träge`) |
| a wrapped noun phrase keeps its own continuation line | GREEN (guard) | GREEN |
| a single-token lowercase prefix is not a help sentence | GREEN (guard) | GREEN |
| a long single-baseline last option is never clipped | GREEN (guard) | GREEN |

Base overlay proof: `6 passed, 1 failed` — only the retained help-continuation
behaviour differs from base (`dertem Blatt)`). Fixed tree: `+7 All tests passed!`.

| Check | Command | Exit | Result |
|---|---|---:|---|
| Recognition | `flutter test packages/feldexa_recognition --no-pub --concurrency=1` | 0 | **+555 passed** |
| Application | `flutter test packages/feldexa_application --no-pub --concurrency=1` | 0 | **+224 passed** (incl. `sf-001` 23/23 and `p1-betrag-4 = text/Summe`) |
| Guards | `python3 -m unittest discover -s tools/repo` | 0 | **Ran 19, OK** |
| Analyze | `flutter analyze --no-pub` | 0 | No issues found |
| Format | `dart format --output=none --set-exit-if-changed <3 files>` | 0 | 0 changed |

The suite counts in this table are the **pre-fix** measurement. The
FEX-DE-03-FIX pass re-ran only the targeted test file (7/7), the repo guards and
the format check, per parent resource control; the full recognition/application
suites and `flutter analyze` are parent-owned final validation.

The application suite caught one real interaction during development: a blanket
10 × line-height left reach broke the `sf-001` amount-column labels. The final
page-measured median reach keeps them and the pinned type map green.

---

## 5. Emulator E2E — exact metrics (pre-fix artifact)

Run: `reports/t403/run-20261204-fex-de-03-layout-final/`.
Baseline: the merged FEX-DE-04 refix2 run (`run-20261204-fex-de-04-refix2`).

**This table measures the pre-fix `b5f7928` code**, including the left reach and
last-option bound that FEX-DE-03-FIX reverted. It is not a post-fix
measurement; the fresh E2E is parent-owned.

| Metric | Refix2 base `d92ab98` | Pre-fix `b5f7928` | Δ |
|---|---:|---:|---:|
| Suggestions | 337 | 337 | 0 |
| Labeled | 289 | **288** | −1 |
| Coverage | 0.8575667656 | **0.8545994065** | −0.002967 |
| Matched | 184 | **184** | 0 |
| Mismatched | 105 | **104** | −1 |
| Accuracy | 0.6366782007 | **0.6388888889** | +0.002211 |
| Matched yield | 0.5459940653 | 0.5459940653 | 0 |
| Macro accuracy | 0.3902319902 | 0.3921827765 | +0.001951 |
| Type strong / mismatches / rate | 139 / 1 / 0.007194 | **140 / 1 / 0.007143** | +1 strong |
| Checkbox TP/FN/FP | 202/0/0 | 202/0/0 | 0 |
| Checkbox labeled / matched / mismatched | 195 / 162 / 33 | **194 / 162 / 32** | −1 / 0 / −1 |
| Checkbox coverage / accuracy | 0.965347 / 0.830769 | **0.960396 / 0.835052** | −0.005 / +0.004 |
| CER (page-0 control) | 0.01386748844375963 | 0.01386748844375963 | 0 |
| Export verified | true | true | — |
| Artifact | 830849 B, `33d86bcd…` | **830851 B, `41c119ae…`** | — |

**Expected post-fix.** The reverts removed rules that produced no corpus gain,
so the expected aggregate is unchanged: 337 suggestions, 288 labeled, 184
matched, 104 mismatched, accuracy `0.638889`, coverage `0.854599`, type strong
`140` / 1 mismatch, checkbox `202/0/0`, CER `0.0138674884`. One label's text
changes: `s_p0_0022` returns to the base fused label
(`oder Auszubildendelr Derzeit ausgeübte Tätigkeit`) and stays mismatched. A
fresh E2E on the fixed head is parent-owned; these are expectations, not
measurements.

### 5.1 Non-checkbox coverage (the benchmark target)

| Non-checkbox class | Sug | Labeled | Matched | Mismatched | Coverage | Accuracy |
|---|---:|---:|---:|---:|---:|---:|
| text | 76 | 35 | 8 | 27 | 0.460526 | 0.228571 |
| number | 8 | 8 | 0 | 8 | 1.0 | 0.0 |
| date | 10 | 10 | 0 | 10 | 1.0 | 0.0 |
| multiline | 38 | 38 | 11 | 27 | 1.0 | 0.289474 |
| signature | 3 | 3 | 3 | 0 | 1.0 | 1.0 |
| **total non-checkbox** | **135** | **94** | **22** | **72** | **0.6962962963** | **0.2340425532** |

This is **identical** to refix2 (`94/135`, `22/72`). The slice corrects the
targeted non-checkbox headers that were already labeled; it does not restore the
41 non-checkbox fields that FEX-DE-04 left unlabeled. The design-research joint
gate therefore remains unmet: accuracy `< 0.90`, matched yield `< 0.72`, macro
`< 0.80`; only coverage `0.8546 ≥ 0.80` passes. The `0.9` gate is unchanged and
still FAIL.

### 5.2 Per page (final)

| Page | Sug | Labeled | Matched | Mismatched |
|---|---:|---:|---:|---:|
| 1 | 37 | 33 | 22 | 11 |
| 2 | 70 | 64 | 22 | 42 |
| 3 | 52 | 46 | 34 | 12 |
| 4 | 76 | 63 | 47 | 16 |
| 5 | 53 | 44 | 28 | 16 |
| 6 | 29 | 21 | 16 | 5 |
| 7 | 14 | 11 | 11 | 0 |
| 8 | 6 | 6 | 4 | 2 |

### 5.3 Transition audit vs refix2 (id-level)

Only three suggestions changed (pre-fix artifact vs refix2):

* `s_p0_0021` `studentin` → `null`: the old label was the wrong option for the
  `Beamter/Beamtin` square; the retained 2.5 × line-height right-option reach
  no longer assigns a neighbour's word.
* `s_p0_0022` full `… Derzeit ausgeübte Tätigkeit` → `oder Auszubildendelr
  Derzeit`: the unbounded header absorption is gone, but the fused line still
  leaks the first header word.
* `s_p3_0003` `dertem Blatt)` → `Höhe der (Brutto-)`: the shared header is now
  owned, and `proposedType` flips from `multiline` to `number`. (The score does
  not change by this cell alone; the aggregate matched count stays 184.)

These transitions describe the pre-fix artifact. After FEX-DE-03-FIX,
`s_p0_0022` returns to the base text (last-option bound reverted), so the
post-fix transition set against base is only `s_p0_0021` → `null` and
`s_p3_0003` → header/type `number`.

No matched label moved to a worse label. The four FEX-DE-04 gains are
unchanged:

| Id | Final label |
|---|---|
| `s_p1_0057` | `nein` |
| `s_p1_0028` | `Derzeit ausgeübte` |
| `s_p1_0050` | `Derzeit ausgeübte` |
| `s_p6_0007` | `O für einen anderen Wohnraum (bitte Anschrift angeben)` |
| `s_p3_0009` | `Höhe der (Brutto-)` |

---

## 6. Artifact, placement, export

| Item | Value |
|---|---|
| Integration log | `TEST_EXIT:0`, `MARKERS_COMPLETE`, `SCORING_EXIT:1` (label gate only) |
| Artifact | 830,851 B, 8 pages, `%PDF-`, no `/AcroForm`, sha256 `41c119aee00944270f9e963d46b7846b09493f98e361aa49cc52b027d6db7de0` |
| Export verification | `export.verified = true`, pages 8, filled types text/date/number/checkbox |
| Placement | `placement_verdict=PROVEN`, `containment_verdict=PASS`, origin `+0.000000 pt`, baseline `+0.000020 pt` |
| Filled values | `Müller`, `24.12.2025`, `1234,56` present in the exported PDF |
| Privacy | no recognized text in the integration log; no network API reference in the test source |

The driver stops at `SCORING_EXIT != 0` before its host placement/static gates
(the known B4 gap). Placement, analyze, format, artifact and privacy gates were
therefore re-run manually on the exact final run directory.

---

## 7. Checks

| Check | Exit | Observed |
|---|---:|---|
| New tests | 0 | +7 |
| New tests on base `d92ab98` | 1 | 1 failed (help continuation), 6 positive guards passed |
| Recognition | 0 | +555 |
| Application | 0 | +224 |
| Guards | 0 | Ran 19, OK |
| Analyze | 0 | No issues |
| Format | 0 | 0 changed |
| E2E integration | 0 | `TEST_EXIT:0` |
| E2E scoring | 1 | expected FAIL: label accuracy 0.639 < 0.9 |
| Placement | 0 | PROVEN |

---

## 8. Residuals and limitations (honest)

1. **`s_p0_0022` is back to the base fused line.** The last-option bound was
   reverted after review, so the fused line again carries `Derzeit ausgeübte
   Tätigkeit`. Exact OCR word boxes (`Text.Element`) are required for a clean
   split. This is the #437 P3-2 residual.
2. **`s_p0_0021` is now unlabeled.** The old `studentin` was semantically wrong
   for the `Beamter/Beamtin` square. The correct word is present in the fused
   row line, but the line-level estimate cannot recover it reliably. Net effect:
   labeled `−1`, matched `0`, accuracy `+0.0022`.
3. **Non-checkbox coverage is unchanged at `0.696296`.** The benchmark target
   "restore the non-checkbox labels" is not met. The targeted non-checkbox
   headers (`s_p1_0028`/`s_p1_0050`, `s_p3_0003`) were already labeled; the 41
   missing non-checkbox labels come from FEX-DE-04's writing-block constraints
   and need word boxes or a further ownership slice, not a layout threshold
   change.
4. **`s_p3_0003` type is `number`.** The label is now the correct header, but
   `Höhe` carries a numeric keyword; the cell was scorer-mismatched before and
   the aggregate does not claim a per-cell match.
5. **`sf-001` interaction.** The pre-fix text said a flat 10 × reach broke the
   committed table-row labels; the base 40 × reach keeps those labels (the
   application suite is green). The page-median reach was reverted; future
   changes need the mixed/sparse guards.
6. **0.9 gate and joint gates stay FAIL.** No threshold was weakened, no corpus
   or GT was changed, and no form-specific hardcode was added.

---

## 9. Evidence index

Run directory
`/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/reports/t403/run-20261204-fex-de-03-layout-final/`:

| File | sha256 |
|---|---|
| `wohngeld-run.json` | `2e1171188338fe86e9dc29e92c7b72585406263986310b69bb7789909e028c5e` |
| `wohngeld-qualification.json` | `24e3fd87a49fe31ccce2aa7ac997039dae660d6171ab75a63d527062a7cbb3d8` |
| `wohngeld-export.pdf` | `41c119aee00944270f9e963d46b7846b09493f98e361aa49cc52b027d6db7de0` |
| `integration-android-t403.log` | `2641ca8fee26af8bbf9cc1593bf2f8c05f6f0e156c4cd7478226f75fd8b598e0` |
| `marker-sequence.txt` | `be6a88fba890e1e97a8b0010c47af2596e26ac8d65aef8c48769c9a0fe7bf580` |
| `scoring.log` | `0cf578f81144717df2fdfaa8875f5439f9e8af492903407c72f17adcd4e41ae8` |
| `checkbox-gt.json` | `01cd134d0628cee159b2e6ec1ea8e15536c5f1a5bdd628343f5d30f4c5642b86` |
| `placement.txt` | `8aa82072606ad0e2e478bc6ff9507a499b26bc5100ecdcf4bde5016454e27209` |

Code/test commit: `a2901d2bc10719587da8df13da32b8948c1b6166`
(parent `d92ab9872d00655537d2da83142077c58adf7a5a`). This report is committed
immediately after it on `fex-de-03-layout`.

---

## 10. Correction after independent review (`FEX-DE-03-FIX`, 2026-12-04)

Two independent reviews (`FEX-DE-03-REVIEW-A/B`) returned FAIL (P1). The
candidate was corrected on the same branch; the pre-fix E2E artifact above is
kept as the `b5f7928` measurement and is not re-labelled as post-fix evidence.

### 10.1 Left-caption reach — reverted; claim withdrawn

The page-median `_sameRowLeftReach` described in the earlier version of §2.1 and
§3 is removed. The code restores the base `d92ab98` rule unchanged:
`sameRowReachFactor = 40` body line heights (`maxSameRowLabelGapPt`). The review
probes now reproduce base: a mixed page keeps `Zeile eins`/`Zeile zwei` next to
eight near `Feld 0…7` captions, and a sparse measured page keeps both far
captions. The earlier statement "sparse pages keep the historical unbounded
rule" was false (the removed code returned the 10× floor) and is withdrawn.
The removed rule produced no measured corpus gain.

### 10.2 Last-option bound — reverted

`_isVerticallyFused`, `_lastOptionZoneLimit` and the extra boundary helper are
removed; `_rightOptionBoundary` is the base function. `s_p0_0022` returns to the
base fused label instead of `oder Auszubildendelr Derzeit`. The ordinary long
single-baseline option and a tall option keep the base behaviour, so the
clipping risk is gone. The residual — the fused row line still absorbs a
neighbouring column header — is the unchanged base line-box limitation and
needs OCR word boxes.

### 10.3 Help continuation — retained and narrowed

The override is kept with a chain head of at least three tokens
(`_helpContinuationMinHeadTokens = 3`). The intended `ggf. bitte auf geson-`
head has four tokens; the reviewer probe `monatliche Bei-` has two and now
keeps the nearer `träge` line. `Höhe der (Brutto-)` still wins for `s_p3_0003`.

### 10.4 Tests

`writing_line_layout_test.dart` now has seven tests: mixed far caption, sparse
far captions, intended help header, two-token wrapped-caption guard, wrapped
noun guard, single-token lowercase guard and long single-baseline option. On
base `d92ab98` six pass and only the retained help-continuation test fails
(actual `dertem Blatt)`); on the fixed tree all seven pass. The old distant-word
test that pinned the removed left reach is deleted.

### 10.5 Metrics — what changes and what does not

The §5 table is the pre-fix `b5f7928` measurement. After the reverts the
expected aggregate is unchanged relative to that measurement: suggestions 337,
labeled 288, matched 184, mismatched 104, accuracy `0.638889`, coverage
`0.854599`, type strong `140` / 1 mismatch, checkbox `202/0/0`, CER
`0.0138674884`. The one observable label-content change is `s_p0_0022`, which
returns to the base fused text
(`oder Auszubildendelr Derzeit ausgeübte Tätigkeit`) and stays mismatched;
`s_p0_0021` stays `null`, and `s_p3_0003` keeps `Höhe der (Brutto-)` with
`proposedType = number` (base `multiline`), so the type flip remains. A fresh
E2E on the fixed commit is parent-owned; this report does not claim those
numbers as measured.

### 10.6 Validation actually run in the fix pass

| Check | Command | Exit | Result |
|---|---|---:|---|
| Targeted | `flutter test packages/feldexa_recognition/test/writing_line_layout_test.dart --no-pub --concurrency=1` | 0 | `+7 All tests passed!` |
| Base overlay | same file in a `/tmp` tree at base `d92ab98` | 1 | `+6 -1`, only the retained help-continuation test (`dertem Blatt)`) |
| Guards | `python3 -m unittest discover -s tools/repo` | 0 | `Ran 19 tests`, `OK` |
| Format | `dart format --output=none --set-exit-if-changed` on the three changed Dart files | 0 | `3 files (0 changed)` |

Per parent resource control, the full recognition and application suites and
`flutter analyze` were not re-run in the fix pass; the parent runs them in final
validation. The pre-fix suite counts in §4/§7 remain the `b5f7928` measurement.
