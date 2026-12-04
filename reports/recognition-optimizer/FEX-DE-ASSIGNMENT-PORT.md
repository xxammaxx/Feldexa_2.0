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

- The existing 300 pt header reach, 2.0 x width factor, 0.5 column overlap,
  2.5 x above-gap factor, position priority, ambiguity and typing precedence
  are unchanged.
- No GT label, threshold, form id, page number, coordinate or form-specific
  label vocabulary was added. The only new word list is a closed grammatical
  connector/preposition set used by the caption cue.
- The block builder is a helper inside the existing `FieldTyping.assign`
  call; ownership, ambiguity and typing still run once in that single path.

## 4. Tests

New file: `packages/feldexa_recognition/test/assignment_port_test.dart` (10
tests). It builds real synthetic rasters through
`FormFieldMaskBuilder -> FormFieldDetector -> FieldTyping.assign`.

RED cases on base (4):

1. `page-2 household table: a stacked header is one label unit`
2. `page-4 income table: a bullet legend block is one label unit`
3. `a parenthetical continuation is one caption`
4. `a shared header labels every aligned cell with the full block`

On base all four failed; on the port all 10 pass. The six regression tests
pin no duplicate ordinary ownership, no far/intervening header, a short line
above losing to a credible side caption, an aligned checkbox group sharing one
header, unresolved fields staying visible, and observation-order independence.

Existing expectations updated to the fuller block labels (intended port
effect, not correct loss):

- `field_typing_test.dart`: the page-2 `Geburtsdatum,` / `Geburtsort` stack is
  one header block on both cells, still typed `date`.
- `writing_line_layout_test.dart`: `monatliche Bei-` / `träge` ->
  `monatliche Beiträge` on both cells; `Verwandt-` / `schaftsverhältnis` ->
  `Verwandtschaftsverhältnis`; `antragstellen-` / `den Person` ->
  `antragstellenden Person`.

Committed sf-001 / sf-006 fixture labels are unchanged; the application
cutover suite stays green.

## 5. Verification evidence

| Check | Result |
|---|---|
| New file on base | 4 RED failures (the four cases above) |
| New file on port | 10/10 pass |
| Recognition suite (`packages/feldexa_recognition`) | 586/586 pass |
| Application suite (`packages/feldexa_application`) | 224/224 pass |
| Repository guards (`python3 -m unittest discover -s tools/repo`) | 19 tests, OK |
| Analyzer (`dart analyze` on all changed files) | No issues found |
| Formatter (`dart format --set-exit-if-changed`) | 4 files, 0 changed |

`flutter analyze` over the whole workspace was started twice but was starved
by unrelated host I/O contention (long-running read-only searches in sibling
worktrees); the scoped `dart analyze` covers every changed file and reports no
issues.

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

None for the port or the host-VM gates. The whole-workspace `flutter analyze`
run is the only environment-limited check; it is replaced by a clean scoped
`dart analyze` of every changed file.
