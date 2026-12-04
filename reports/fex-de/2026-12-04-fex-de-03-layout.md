# FEX-DE-03 — Schreibfluchtlinien und Layoutgruppen (issue #443)

| Field | Value |
|---|---|
| Task | `FEX-DE-03` (#443), umbrella #440; depends on the merged FEX-DE-04 refix and #437 P3-2 |
| Date | 2026-12-04 |
| Worktree | `/home/xxammaxx/Schreibtisch/Feldexa_2.0_Arbeitsbereich/run-tscn02hu/worktrees/fex-de-03-layout` |
| Branch | `fex-de-03-layout` |
| Base | `d92ab9872d00655537d2da83142077c58adf7a5a` (FEX-DE-04 refix + FEX-DE-06H/P3 merged) |
| Code/test commit | `a2901d2bc10719587da8df13da32b8948c1b6166` — `fix(recognition): bound writing-line layout groups and help headers` |
| Provider | **SAME_PROVIDER** — `deepseek/deepseek-flash` (owner policy; zai OPEN/unauthorized). Builder, test author and evaluator share the same provider family; independence is procedural (RED overlay, fresh E2E run, hashes). |
| Evidence class | **EMULATOR** for the qualification run below; host-VM for the Dart suites and static gates |
| Verdict | **PARTIAL, honest.** The three structural error classes are implemented with RED/GREEN tests, all FEX-DE-04 gains are retained and no correct label is lost; `s_p3_0003` now owns the correct header. The last-option zone is bounded but the fused `s_p0_0022` line still carries the first header word; `s_p0_0021` becomes unlabeled. Non-checkbox coverage is unchanged at `0.696296` (not restored), and the unchanged `0.9` label gate remains **FAIL (`0.638889 < 0.9`)**. |

---

## 0. Executive summary

1. **Rules.** `sameRowReachFactor = 40` is gone. A left caption's reach is now the page's own median left-caption gap × 2 (floored at 10 body line heights; sparse pages keep the historical rule). A checkbox option word has its own 2.5 × line-height reach. The last option on a row is bounded by 2 × the row's adjacent-square median, applied only to a vertically fused multi-baseline line, so normal long option phrases are not clipped. A wrapped help-chain continuation yields to a genuine shared column header only when the owned line is a lowercase continuation over a hyphen, the chain head is a multi-token lowercase fragment, and the header sits above the chain.
2. **Tests.** Five new tests in `writing_line_layout_test.dart`; three are RED on base `d92ab98` (distant same-row word, unbounded last option, help continuation) and GREEN on the candidate. Two are guards for the attempt-2 regression class (a wrapped noun phrase and a single-token lowercase prefix keep their own line). Recognition `555`, application `224`, guards `19`, analyze clean, format unchanged.
3. **E2E.** Real `emulator-5554` / API 35 / AVD `T025_Pixel7_API35_KVM_20261115`, GT v2, exact fixture. `TEST_EXIT:0`, `MARKERS_COMPLETE`, `SCORING_EXIT:1` (the known label gate). Label accuracy `0.638889` (base `0.636678`, `+0.002211`), matched `184` (same), mismatched `104` (`−1`), labeled `288` (`−1`), coverage `0.854599`; checkbox `194/162/32`, TP/FN/FP `202/0/0`; type strong `140` / 1 mismatch; CER unchanged `0.0138674884`; export verified, placement `PROVEN`.
4. **Non-checkbox coverage is unchanged at `94/135 = 0.696296`** (matched `22`, mismatched `72`, accuracy `0.234043`) — the benchmark's restoration target is **not** achieved by these layout-only rules. The one label lost (`s_p0_0021`) was the wrong `studentin`; recovering the correct `Beamter/Beamtin` from the fused row line needs OCR word boxes.
5. **Gains retained.** `s_p1_0057` `nein`, `s_p1_0028`/`s_p1_0050` `Derzeit ausgeübte`, `s_p6_0007` address caption, `s_p3_0009` `Höhe der (Brutto-)` are unchanged. `s_p3_0003` moves from `dertem Blatt)` to `Höhe der (Brutto-)`.
6. **Residuals.** `s_p0_0022` is bounded but still contaminated (`oder Auszubildendelr Derzeit`); the last-option split is exact only with OCR word boxes. `s_p0_0021` is now null instead of the wrong `studentin`. The 0.9 gate and the joint benchmark gates remain FAIL.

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

### 2.1 `s_p1_0028` / `s_p1_0050` — unbounded same-row reach

The base config used `maxSameRowLabelGapPt = lineHeight × 40` (≈298 pt at the
Wohngeld body line). A distant same-row word could therefore become a writing
block's left caption. In the real run the fused checkbox option words
(`weiblich`, `männlich`, …) are blocked by the checkbox option-zone rule, so the
shared header wins; the remaining unbounded reach is still unsound. The fix
measures the page's own left-caption gaps: twice their median (floor 10 line
heights). On `sf-001` this keeps the legitimate 222 pt table-row captions
(`p1-betrag-*`), while the synthetic `weiblich` probe at 244 pt is rejected.

### 2.2 Last option zone (`s_p0_0022`, #437 P3-2)

`_rightOptionBoundary` returned `infinity` when no further writable area existed
on the row. The row-0 option line and the neighbouring column header
`Derzeit ausgeübte Tätigkeit` are fused by ML Kit, so the option absorbed the
header. The zone now ends at `squareRight + 2 × median adjacent-square gap`,
but **only for a vertically fused multi-baseline observation**
(`height > 1.45 × single-line median`). A normal long option phrase keeps the
open end. This removes the unbounded absorption; the fused line still yields
`oder Auszubildendelr Derzeit` (see §8).

### 2.3 `s_p3_0003` — wrapped help-text fragment blocks the shared header

The cell at `(290.875, 249.75, 84.125 × 28.5)` owned `dertem Blatt)` (gap
44.7 pt), the second line of the help chain
`…/ggf. bitte auf geson-/dertem Blatt)`, instead of the shared header
`Höhe der (Brutto-)` 120.4 pt above. The fix detects the continuation chain
structurally:

* the owned line starts lowercase;
* the line directly above in the same column ends in a hyphen;
* walking the hyphen chain, the head also starts lowercase and has ≥ 2 tokens;
* the shared header qualifies (≥ 2 aligned cells, width ≤ 2 × cell, gap ≤ 300 pt)
  and sits above the chain head.

The ownership is replaced only under those conditions. The attempt-2 regression
class is guarded by two tests: `Verwandt-/schaftsverhältnis` (head `Verwandt-`,
single token, uppercase) and `antragstellen-/den Person` (single-token lowercase
head) keep their own line. `ggf. Geburtsname`, `ja` and the other attempt-2
labels are not continuations of a hyphen chain and are never touched.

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
| Left caption reach | `_sameRowLeftReach` | page median left-caption gap × 2, floor 10 × line height; sparse pages keep the historical rule |
| Right option reach | `FieldTypingConfig.maxSameRowRightLabelGapPt` | 2.5 × line height |
| Last option zone | `_lastOptionZoneLimit` + `_isVerticallyFused` | 2 × median adjacent-square gap; fused multi-baseline lines only |
| Help continuation | `_isHelpContinuationOverride`, `_helpContinuationHead`, `_lineAbove` | hyphen chain + lowercase multi-token head + header above the chain |
| Non-caption evidence | `_classify` left branch | bare item numbers/unit annotations stay ranked but are never owned |

No form id, page number, coordinate, label vocabulary or GT value selects a
branch. All statistics are page-intrinsic and deterministic; observation order
does not affect the result (existing order-independence test remains green).

---

## 4. Tests and RED/GREEN evidence

New file: `packages/feldexa_recognition/test/writing_line_layout_test.dart`
(5 tests, real raster → mask → detector → `FieldTyping.assign` path).

| Test | Base `d92ab98` | Candidate `a2901d2` |
|---|---|---|
| a distant same-row word cannot take a writing block from its header | **RED** (`weiblich`) | GREEN (`Derzeit ausgeübte`) |
| the last option ends at the row option-zone median, not at infinity | **RED** (whole fused line) | GREEN (`Student/in oder Auszubildende/r`) |
| a help continuation line yields to the shared column header | **RED** (`dertem Blatt)`) | GREEN (`Höhe der (Brutto-)`) |
| a wrapped noun phrase keeps its own continuation line | GREEN (guard) | GREEN |
| a single-token lowercase prefix is not a help sentence | GREEN (guard) | GREEN |

Base overlay proof: `3 failed, 2 passed` (only the three error classes fail).
Candidate: `+5 All tests passed!`.

| Check | Command | Exit | Result |
|---|---|---:|---|
| Recognition | `flutter test packages/feldexa_recognition --no-pub --concurrency=1` | 0 | **+555 passed** |
| Application | `flutter test packages/feldexa_application --no-pub --concurrency=1` | 0 | **+224 passed** (incl. `sf-001` 23/23 and `p1-betrag-4 = text/Summe`) |
| Guards | `python3 -m unittest discover -s tools/repo` | 0 | **Ran 19, OK** |
| Analyze | `flutter analyze --no-pub` | 0 | No issues found |
| Format | `dart format --output=none --set-exit-if-changed <3 files>` | 0 | 0 changed |

The application suite caught one real interaction during development: a blanket
10 × line-height left reach broke the `sf-001` amount-column labels. The final
page-measured median reach keeps them and the pinned type map green.

---

## 5. Emulator E2E — exact metrics

Run: `reports/t403/run-20261204-fex-de-03-layout-final/`.
Baseline: the merged FEX-DE-04 refix2 run (`run-20261204-fex-de-04-refix2`).

| Metric | Refix2 base `d92ab98` | FEX-DE-03 final | Δ |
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

Only three suggestions changed:

* `s_p0_0021` `studentin` → `null`: the old label was the wrong option for the
  `Beamter/Beamtin` square; the bounded zone no longer assigns a neighbour's
  word.
* `s_p0_0022` full `… Derzeit ausgeübte Tätigkeit` → `oder Auszubildendelr
  Derzeit`: the unbounded header absorption is gone, but the fused line still
  leaks the first header word.
* `s_p3_0003` `dertem Blatt)` → `Höhe der (Brutto-)`: the shared header is now
  owned. (The score does not change by this cell alone; the aggregate matched
  count stays 184.)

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
| New tests | 0 | +5 |
| New tests on base `d92ab98` | 1 | 3 failed (the three classes), 2 guards passed |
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

1. **`s_p0_0022` still leaks one header word.** The zone is bounded (no more
   `ausgeübte Tätigkeit`), but the fused line's proportional word estimate
   places `Derzeit` inside the limit. Exact OCR word boxes (`Text.Element`)
   are required for a clean split. This is the #437 P3-2 residual.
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
5. **`sf-001` interaction.** A flat 10 × line-height left reach broke the
   committed table-row labels; the final measured median reach is required to
   keep `p1-betrag-*` green. This is why the left reach is a statistic, not a
   constant.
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
