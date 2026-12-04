# FEX-DE-ASSIGNMENT-PORT — deterministic caption blocks and guarded column headers

| Field | Value |
|---|---|
| Task | `FEX-DE-ASSIGNMENT-PORT` (PyMaintainer v8.0.0) |
| Date | 2026-12-04 |
| Worktree | `worktrees/fex-de-assignment-port` |
| Branch | `fex-de-assignment-port` |
| Base | `origin/main` `8ca2770` (label-words already merged) |
| Code commit | `d54814f` |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Scope | Dart recognition label ownership only; no GT/threshold change |
| Reference | `rec-opt-assignment@9c89fc6`, `FEX-DE-ASSIGNMENT-CONT.md` |

## 1. Verdict

The measured general rules of the Python global assignment are ported into the
existing single Dart label-ownership path in
`packages/feldexa_recognition/lib/src/field_typing.dart`. There is no second
pipeline, form id, coordinate, label-vocabulary hardcode, new OCR engine or
threshold/GT change. Existing single-line labels keep their output; the four
target classes (page-2 household table, page-4 income table, multi-line
caption, shared header) now receive the full caption block.

## 2. Rules ported (exact)

### 2.1 Deterministic caption blocks

New private primitives: `_CaptionBlock`, `_BlockLine`, `_ChainChoice`,
`_buildCaptionBlocks`, `_canContinueCaption`, `_strongCaptionContinuation`,
`_shortCentredCaptionHeading`, `_joinCaptionText`.

Lines are grouped once per page from the page's own OCR line boxes, sorted by
`(y, x, text, width, height, -confidence)` so the result is permutation
invariant. Two stacked lines join when:

- both carry at least two letters and neither is value-like (date, number,
  currency, printed mask);
- line-height ratio <= 1.55;
- vertical gap >= -2.5 pt and <= max(3.5, 0.90 x taller line height);
- horizontal continuity >= 0.55 overlap of the narrower line, or indent
  <= 6 pt with >= 0.35 overlap and a width ratio <= 1.9.

The continuation cue is either strong (hyphen/soft hyphen/dash, comma, slash,
ampersand, colon, semicolon, trailing connector/preposition, bullet/quote
start, opening parenthesis, short centred heading <= 4 words) or weak (lower
line starts lowercase, both lines have >= 2 words, gap <= 0.40 x line height).
A block's display text joins its lines in reading order; hyphenated breaks are
re-joined (`antragstellen` + `den Person` -> `antragstellenden Person`).

### 2.2 Guarded table-column headers

`_shareColumnHeaders` now consumes caption blocks instead of raw lines:

- **nearest header first**: blocks are ordered by bottom edge descending, so
  when two stacked headers cover the same cell the physically nearest header
  owns it; the far header cannot win because it is printed higher;
- a single-line block heads a column only when it is heading-like (<= 5 words,
  <= 70 characters, not ending `.` or `;`); a multi-line block is a caption
  unit and may head a column directly;
- unit/currency annotations, bare date masks and numeric fragments are never
  headers;
- wrapped help/instruction chains are not headers (they yield to the real
  header above them);
- member limits keep the existing 300 pt reach, 2.0 x field width and 0.5
  column overlap; new guards add a **72 pt row pitch** and a stop at the first
  **intervening label block** (block width >= 0.60 x field width and band
  overlap >= 0.50). The help-chain override and one-to-many shared headers
  remain;
- a cell that already owns a nearer label keeps it; only null cells and help
  continuations receive the shared header.

### 2.3 Same-row option ownership and anchor-line text

The existing strict position priority already encodes the measured rule: a
short line above loses to a credible same-row caption for a text field
(`left` before `above`) and to the option word for a checkbox (`right` before
`left` before `above`). The port keeps that order and restricts block
expansion to `above`/group headers; a side/right/left/below label keeps its
anchor option line (the line that names the control) and the existing
option-zone clipping. A regression test pins the short-above/side-caption case.

### 2.4 Checkbox groups and visible non-claims

The existing aligned checkbox group exception is kept: one group header may
label several aligned checkboxes (no forced 1:1). A field with no label stays
in the result with `labelText: null`; it is never dropped or invented. Tests
pin both behaviours.

## 3. Deliberately kept / not changed

- The existing 300 pt outer header reach, 2.5 x above-gap factor, position
  priority, ambiguity and typing precedence are unchanged. The reference
  64 pt nearest-row cap is added as a guard. The 2.0 x width factor and 0.5
  boundary band overlap are kept instead of the reference 1.35 / 0.60: the
  committed sf-001/sf-006 projections are pinned to the existing tolerances,
  and the new nearest-row/corroboration guard now bounds the precision risk
  the looser factor exposed (see §9).
- No GT label, threshold, form id, page number, coordinate or form-specific
  label vocabulary was added. The only new word list is a closed grammatical
  connector/preposition set used by the caption cue.
- The block builder is a helper inside the existing `FieldTyping.assign`
  call; ownership, ambiguity and typing still run once in that single path.

## 4. Tests

New file: `packages/feldexa_recognition/test/assignment_port_test.dart` (10
tests at the original port; 12 after FEX-DE-ASSIGNMENT-PORT-P2FIX). It builds
real synthetic rasters through
`FormFieldMaskBuilder -> FormFieldDetector -> FieldTyping.assign`.

RED cases on base (5, corrected — the original report listed 4):

1. `page-2 household table: a stacked header is one label unit`
2. `page-4 income table: a bullet legend block is one label unit`
3. `a parenthetical continuation is one caption`
4. `a shared header labels every aligned cell with the full block`
5. `regression: a far header and an intervening block end the column`

On base all five failed; on the pre-P2 fix port all 10 passed. The six
regression tests pin no duplicate ordinary ownership, no far/intervening
header, a short line above losing to a credible side caption, an aligned
checkbox group sharing one header, unresolved fields staying visible, and
observation-order independence. FEX-DE-ASSIGNMENT-PORT-P2FIX adds two more
tests (12 total): the 64 pt nearest-row cap and the per-cell birth-block type.

Existing expectations updated to the fuller block labels (intended port
effect, not correct loss):

- `field_typing_test.dart`: the page-2 `Geburtsdatum,` / `Geburtsort` stack is
  one header block on both cells, still typed `date`.
- `writing_line_layout_test.dart`: `monatliche Bei-` / `träge` ->
  `monatliche Beiträge` on both cells; `Verwandt-` / `schaftsverhältnis` ->
  `Verwandtschaftsverhältnis`; `antragstellen-` / `den Person` ->
  `antragstellenden Person`. The stale test name "a two-token wrapped caption
  keeps its nearer line" is now "… is one shared block" (P3).

Committed sf-001 / sf-006 fixture labels are unchanged; the application
cutover suite stays green.

## 5. Verification evidence

| Check | Result |
|---|---|
| New file on base (original 10 tests) | 5 RED failures (four cases plus the far/intervening guard) |
| New file on base (final 12 tests) | 7 RED failures (the five above plus the two P2FIX regressions) |
| New file on port (final) | 12/12 pass |
| Recognition suite (`packages/feldexa_recognition`) | 588/588 pass (1:57) |
| Application suite (`packages/feldexa_application`) | 224/224 pass (0:32) |
| Repository guards (`python3 -m unittest discover -s tools/repo`) | 19 tests, OK |
| Analyzer (`flutter analyze`, whole workspace) | No issues found (202.5 s) |
| Formatter (`dart format --set-exit-if-changed`) | 4 files, 0 changed |

`flutter analyze` over the whole workspace reports no issues; the scoped
`dart analyze` of every changed file also reports no issues.

## 6. Metrics expectation

No GT or threshold change, so the Dart E2E metric is not asserted here. The
port is expected to move the same classes the Python lab measured: page-2
household-table and page-4 income-table label coverage rises because stacked
headers and bullet legends become one unit and are shared across their
columns. Single-line labels and the committed sf-001/sf-006 projections are
unchanged. The 2026-12-04 Python lab measured, on the same rule family:

- GT boxes: label accuracy 0.7568 -> 0.7946, coverage 0.8286 -> 0.9688,
  E2E recall 0.7273 -> 0.7636.
- Production boxes: label accuracy 0.6528 -> 0.7454, coverage 0.7277 ->
  0.9643, E2E recall 0.6295 -> 0.7188.

Those numbers are reference expectations, not Dart E2E measurements. The
parent runs the Android/device E2E.

## 7. Files

```
packages/feldexa_recognition/lib/src/field_typing.dart
packages/feldexa_recognition/test/assignment_port_test.dart       (new)
packages/feldexa_recognition/test/field_typing_test.dart
packages/feldexa_recognition/test/writing_line_layout_test.dart
reports/recognition-optimizer/FEX-DE-ASSIGNMENT-PORT.md
reports/recognition-optimizer/FEX-DE-ASSIGNMENT-PORT.json
```

## 8. Blockers

None for the port or the host-VM gates. Recognition, application, repo guards,
whole-workspace analyze and format are all green. The parent runs the E2E.

## 9. P2FIX closure (2026-12-04)

Review `FEX-DE-ASSIGNMENT-PORT-REVIEW.md` returned PARTIAL with two P2 and
several P3 notes. This follow-up closes both P2s and the cheap P3s. No product
pipeline, threshold, GT or fixture geometry changed beyond the typing fix; the
single `FieldTyping.assign` path stays the only owner.

### 9.1 P2-1 — 64 pt nearest-row column-header cap

`_tableHeaderMaxNearestGapPt = 64` is applied after the members are sorted:
a header whose first member top is more than 64 pt below the header bottom no
longer claims the column. The reviewed probe (header at y=100 h=8, two cells
at y=349.875/399.875, nearest gap 241.875 pt) now stays unresolved. The guard
does not break the pinned long-column cases:

- a header over >= 3 aligned rows is corroborated by the table itself
  (`a column header may be far above a long table`, 70 pt);
- a two-cell header keeps its share when help/instruction prose, a unit
  annotation, or another field/row lies between the header and the bottom of
  the first member cell (the page-4 help chain, `- in Euro -`, and the
  lower-row occupation case).

Without the corroboration rule the literal 64 pt cap regressed three pinned
product tests (92–120 pt headers with intervening structure), so it is an
explicit Dart adaptation, not a weakening: a lone far header is rejected, as
the review requires.

### 9.2 P2-2 — typing side effect removed

A caption block stays one label unit for ownership and display
(`Geburtsdatum, Geburtsort` on both birth cells). Typing now reads the block
line that grounds that cell (`_RankedLabel.anchorText`): the upper place cell
uses `Geburtsort` and stays `text`, the lower date cell uses `Geburtsdatum,`
and stays `date`. Shared headers distribute their lines nearest-cell first and
fall back to the nearest line when a header covers more rows than it has
lines. `field_typing_test`'s original expectation is restored and a new
regression asserts the per-cell split; no label assertion was weakened.

### 9.3 P3 resolutions

- Display join is a space (not the reference `\n`); canonical matching is
  whitespace-insensitive and the suggestion surface is one line. Documented on
  `_joinCaptionText`.
- 2.0 x width and 0.5 boundary band overlap are kept and justified against the
  reference 1.35 / 0.60; the 64 pt nearest-row guard closes the precision risk.
- The base RED count is corrected to 5; the stale `writing_line_layout_test`
  name is renamed.
- Help-chain exclusion (`_isHelpChainBlock`) remains a documented Dart-only
  adaptation; it has no direct `column_header_fields` equivalent and its test
  is green.

### 9.4 P2FIX tests and gates

- New file on `origin/main` base with the P2FIX tests: **7 failing** — the five
  pre-existing base failures plus the two new P2FIX regressions.
- New file on the fix: 12/12 pass.
- Recognition suite: 588/588 pass (1:57). Application suite: 224/224 pass
  (0:32). Repository guards: 19 tests, OK. Whole-workspace analyzer: no issues
  (202.5 s). Formatter: 4 files, 0 changed. Full JSON is
  `results/FEX-DE-ASSIGNMENT-PORT-P2FIX.json`.
