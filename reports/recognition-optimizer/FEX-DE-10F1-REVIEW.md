# FEX-DE-10F1 — Independent Review: controlled checkbox option normalization

| Field | Value |
|---|---|
| Task | `FEX-DE-10F1` — independent review |
| Date | 2026-12-05 |
| Reviewer role | Independent read-only reviewer (no product edits) |
| Worktree | `worktrees/fex-de-textnorm-port` |
| Branch | `fex-de-textnorm-port` |
| Candidate | `bbd454f85d87ac25a36ba5d51cd51ae21bc25128` |
| Base | `1baae77ac6a1a8221efcc5dbf2708b0dcef70dba` (`git merge-base` = base) |
| Model policy | `deepseek/deepseek-v4-flash` only; ZAI not used |
| Verdict | **PASS** |
| Merge recommendation | **MERGE** — no P1/P2; five P3 notes and two evidence limitations |

## 1. Verdict

All five requested verification areas pass. The change is additive: one new
pure recognition library, one required assignment field, and one post-typing
pass. Outside a controlled checkbox label the typed assignment is copied
unchanged, so type, cues and confidence do not move.

No P1 or P2 finding was found. Five P3 notes and two evidence limitations are
recorded in sections 4 and 5. The candidate is safe to merge. A real ML Kit /
corpus re-run after merge is recommended to confirm the expected label gain;
that measurement is not part of this commit and is not a merge blocker.

## 2. Change under review

| File | Lines | SHA-256 |
|---|---:|---|
| `packages/feldexa_recognition/lib/src/controlled_option_normalization.dart` | +395 | `c4602f77bd2448d2ffb00a0fd8fe3df88080507382732f14c165ce8f29cc9b94` |
| `packages/feldexa_recognition/lib/src/field_typing.dart` | +81 / −1 | `1bc3f7cd39dc6a3256ed3a0fc49dfe8b10a62b2d1e9fc7c3c8e8d7ac8cf6b378` |
| `packages/feldexa_recognition/test/controlled_option_normalization_test.dart` | +309 | `2b7f2333e94e3421b9eebe081169e3baeab883a901baa16058e137de754201ff` |

`git diff --stat 1baae77 HEAD`: 3 files changed, 785 insertions, 1 deletion.
`git diff --check`: clean.

## 3. Requirement verification

### 3.1 Structure, order independence and raw retention

- **New library.** `normalizeControlledOption` is a pure function over one
  label, the frozen field kind/rect and same-row neighbours
  (`controlled_option_normalization.dart:144-196`). It imports only
  `FormFieldKind` and `DisplayRect`; there is no OCR call, no port DTO and no
  second ingestion path.
- **Post-pass.** `FieldTyping.assign` applies
  `_applyControlledOptionNormalization` once, after all assignments are built
  (`field_typing.dart:675-680`, implementation `:689-721`). The pass reads
  neighbours from the original `fields` list and writes into a copy, so the
  result does not depend on input order.
- **Copy semantics.** `_withControlledLabel` clones the assignment and changes
  only `labelText`; `proposedType`, `addedCues`, `labelConfidence`,
  `assignmentConfidence`, `labelScore`, `labelGapPt`, `ambiguousLabel` and
  geometry are copied verbatim (`field_typing.dart:491-509`).
- **`FieldAssignment.rawLabelText`.** Added as a required field
  (`field_typing.dart:396`, `:433`), populated at all three construction sites
  (`:3099`, `:3137`, `:3236`), and emitted in the report-ready `toJson`
  (`:469`). For `ia` / `ija` it equals the OCR spelling; for a label the
  existing normalizer already cleaned (for example `Jja` → `ja`) it equals the
  cleaned label. See P3-1.
- **`LabelObservation.rawText`.** This field is **pre-existing at the base
  commit** (`label_observation.dart:50`, `:62`); it is not introduced by this
  change. The constructor keeps the OCR spelling in `rawText` and stores the
  normalizer output in `text`. The commit therefore retains raw OCR at that
  boundary rather than adding a new one.
- **No second OCR path, evidence-key change or form vocabulary.** The module
  contains no OCR import, no form id/page number/coordinate gate, and no
  form-specific option list. The only lexical tables are the reviewed
  `ia`/`ija` confusions (`:51-54`) and the existing printed-glyph set plus
  lowercase `j` (`:58-69`). Suggestion evidence maps are untouched (see 3.5).

### 3.2 Rule gates

| Gate | Implementation | Verified by |
|---|---|---|
| Checkbox only | `fieldKind == FormFieldKind.checkbox`; typing loop also skips non-checkboxes | Unit negatives; `field_typing.dart:696-698` |
| Small square | short side ≥ 3 pt, long side ≤ 24 pt, short > 0, aspect ≤ 2.0 | Unit positives at 8.625 pt; large 100×100 negative |
| Same-row neighbour | other checkbox, label core ≥ 2 chars, vertical overlap ≥ −4 pt, horizontal gap ≤ 160 pt | Standalone negative; pair integration |
| Both required | `applied = isCheckbox && smallSquare && sameRowOption && target != null && !hasDigit` | Standalone (geometry only) and large-square (neighbour only) negatives |
| No digit | ASCII `0-9` scan; also rejects in `_optionTarget` | `i1a`, `1.500,00 €` negatives |
| ≤ 2 tokens | whitespace split; more than two rejected | `freie Bemerkung` rejected by length; code path `:259-263` |
| ≤ 8 compact chars | fold, remove spaces, length gate | `controlled_option_normalization.dart:264-269` |
| Reviewed forms | exact folded `ia`/`ija`; glyph prefix + folded `ja`; private-use removal + folded `ja` | Unit positives for all four classes |
| Target closed to `ja` | every accepting branch returns the literal `'ja'` | Code inspection of `:270-322` |

The target classes are exactly the requested closed set. There is no fuzzy
match and no form vocabulary. The fold used for comparison never writes back.

### 3.3 Tests and genuine RED evidence

The new file contains **14 tests**:

- 5 positive rule tests: Wohngeld `s_p0_0028` `ia`, T403 `ia`, `ija`, `Jja`,
  and a private-use glyph on `ja`;
- 5 negative tests: standalone `ia`, non-checkbox `ia`, large checkbox with a
  same-row option, `Name`/`Betrag`/`1.500,00 €`/free text, and
  `i1a`/`ja`/`nein`;
- 4 typing-integration tests: Wohngeld pair, T403 `ija`, T403 `Jja`, and a
  standalone `ia` checkbox. `rawLabelText` is asserted for `ia`, `ija` and the
  standalone case.

Focused run: **14/14 passed** (`flutter test --no-pub .../controlled_option_normalization_test.dart`).

The committed tests are compile-RED at the base commit (the new module and the
new required field do not exist), which is weak behavioral evidence. A genuine
behavioral RED was therefore reproduced independently in a detached worktree at
base `1baae77` with the same synthetic pair and real fixture geometry, using
only the pre-change typing API:

| Case | Base `labelText` | Desired | Result |
|---|---|---|---|
| Wohngeld `s_p0_0028` `ia` | `ia` | `ja` | **genuine RED** |
| T403 `ija` | `ija` | `ja` | **genuine RED** |
| T403 `Jja` | `ja` | `ja` | already green at base; not a RED |

The base probe asserted the post-change contract and failed with
`Expected: 'ja' / Actual: 'ia'` and `Actual: 'ija'`. This confirms the new pass
fixes a real pre-change behavior, not only a missing module.

`Jja` is already normalized to `ja` by the pre-existing
`normalizeLabelText` before the new pass runs
(`label_observation_test.dart:25` maps `Jja` → `ja`). Consequently the
integration test for `Jja` is not a behavioral RED, and the new glyph branch is
mostly redundant in the production typing path. This is a P3 evidence note, not
a correctness failure; see P3-2.

### 3.4 Gate results

| Check | Command | Result |
|---|---|---|
| Focused new tests | `flutter test --no-pub packages/feldexa_recognition/test/controlled_option_normalization_test.dart` | **14 / 14 passed** |
| Recognition package | `flutter test --no-pub packages/feldexa_recognition` | **622 / 622 passed** |
| Application package | `flutter test --no-pub packages/feldexa_application` | **224 / 224 passed** |
| Repository guards | `python3 -m unittest discover -s tools/repo -p 'test_*.py'` | **19 / 19 passed** |
| Analyzer, changed files | `dart analyze --format=machine <3 changed files>` | **exit 0, no diagnostics** |
| Analyzer, all packages | `dart analyze --format=machine packages` | **exit 0, no diagnostics** |
| Formatting | `dart format --output=none --set-exit-if-changed .` | **428 files, 0 changed** |
| Whitespace | `git diff --check 1baae77 HEAD` | **clean** |

Whole-repository `flutter analyze --no-pub` was attempted repeatedly and stayed
at `Analyzing fex-de-textnorm-port...` for more than seven minutes per attempt.
The host load average was about 22-32 on 4 CPUs because several parallel
worktrees ran analyzers and tests at the same time. The exact whole-repo
`flutter analyze` command therefore did not complete in this review. As a
stronger substitute, `dart analyze --format=machine packages` was run over
every production package and completed with **exit 0 and no diagnostics**; the
three changed files were also analyzed directly and are clean. The apps tree
is unchanged by this commit. This is an environment limitation, not a
candidate finding. If the exact whole-repo gate command is mandatory, re-run
it on an idle host.

### 3.5 Suggestion schema and JSON consumers

- The §2 wire suggestion map still receives only
  `assignment.labelText` (`field_assembly.dart:103`, emitted at `:149-171`).
  The only observable change is the label string itself (`ia`/`ija` → `ja`).
- `rawLabelText` is **not** added to a suggestion map and is not a wire key.
  `SuggestionSchema.envelopeKeys` / `suggestionKeys` and the `labelText`
  validation (`suggestion_schema.dart:197`, `:1006-1027`) are unchanged.
- `rawLabelText` is added only to the report-ready `FieldAssignment.toJson`
  (`field_typing.dart:469`). No production or test consumer parses that key;
  the addition is additive for diagnostic readers.
- Type (`proposedType`), cue list, cue families, confidence and uncertainty are
  computed before the post-pass and copied unchanged. No evidence key changes.

## 4. Findings (P3 only)

### P3-1 — `rawLabelText` is post-glyph normalization, not the raw OCR line

`rawLabelText` is initialized from `_displayText(label.text)`
(`field_typing.dart:3236`), where `label.text` has already passed
`normalizeLabelText`. For `ia`/`ija` it happens to equal the OCR spelling, but
for `Jja` it is `ja`, not `Jja`. The true OCR spelling remains only in the
caller-held `LabelObservation.rawText`. The integration test name
"`T403 Jja ... keeps the raw OCR line`" asserts `observation.rawText` and the
final label, but not `FieldAssignment.rawLabelText == 'Jja'`. The documentation
is internally consistent about this, but the field name is easy to
misread. No consumer relies on the wider meaning today.

### P3-2 — The `Jja`/glyph branch is largely redundant in production

`normalizeLabelText` already strips one leading `O/D/U/I/J/N/n/|/\` when the
remainder is a known option (`Jja` → `ja`; see
`label_observation_test.dart:25`). The new glyph branch therefore adds
production behavior only for the lowercase `j` fallback and for direct callers
of the module. The unit test is valid, but it does not prove new end-to-end
behavior for `Jja`. Keep the branch for defense in depth; do not count it as
new production coverage.

### P3-3 — Over-normalization surface is slightly wider than the literal forms

- Confusion matching is done on the folded compact string, so punctuation,
  space and case variants fold to `ia`: `i.a.`, `i-a`, `i a`, `IA`, and
  `i/A` would all map to `ja` when the geometry and neighbour gates pass.
- Private-use removal is position-independent: any BMP private-use rune is
  removed and the remainder must fold to `ja`, not only a trailing rune.
- The neighbour only has to be a checkbox with a label of at least two
  characters; the neighbour itself is not required to be a small square.

All paths still require a checkbox-kind, small-square field and a same-row
checkbox neighbour, and the target is always `ja`. The realistic false-positive
risk is low, but the exact reviewed taxonomy is narrower than the implemented
fold. A future tightening could compare the unfolded token when punctuation is
present and require a small-square neighbour.

### P3-4 — Glyph vocabulary is duplicated

`_glyphPrefixes` (`:58-69`) restates the private `_checkboxGlyphs` set from
`label_observation.dart` and adds `j`; the explicit `j`/`J` entries are also
made redundant by the `value.toLowerCase() == 'j'` fallback (`:328-333`). The
sets can drift if the label normalizer changes. A shared exported glyph set, or
a comment pointing at the single source, would remove the duplication.

### P3-5 — Coverage gaps around the new pass

There is no test for (a) an aspect ratio above 2 with both sides inside the
size window, (b) the 4 pt / 160 pt boundary, (c) reversed candidate order giving
identical labels through the new pass, or (d) explicit equality of
type/cues/confidence before and after normalization. The implementation is
order-independent by construction and the copy preserves all fields, but the
properties are not pinned by a test.

## 5. Risks and evidence limitations

- **Over-normalization:** see P3-3. The gates are narrow; the fold is the
  widest part.
- **ML Kit parity:** the reviewed forms come from ML Kit on bundled fixtures.
  This review ran host-VM Dart tests with injected text and real geometry only.
  No Android/ML Kit run was performed, so live-engine parity is **NOT_RUN**.
- **Corpus effect:** no real-corpus scoring was run in this commit. The earlier
  visual-refresh evidence showed `ja` → `ia` and `ja` → `ija` label
  regressions; this change targets exactly those two forms, but the post-fix
  label-accuracy delta is **NOT_RUN** here. This is a measurement gap, not a
  merge blocker for the narrow deterministic rule.
- No form/GT/threshold/vocabulary change is present in the diff.

## 6. Review method

- Read the full diff at `1baae77..bbd454f` and the surrounding typing,
  observation, assembly and schema code.
- Traced every accepting branch of `_optionTarget` to confirm the target is
  closed to `ja`.
- Ran the focused test, the full recognition and application suites, the
  repository guards, the formatter and a direct analyzer on the changed files.
- Built a detached worktree at the base commit and ran a behavioral probe with
  the pre-change API to obtain the genuine RED evidence in 3.3.

## 7. Read-only statement

The product tree under review was not modified. The only files this review
adds are this report and its JSON companion under
`reports/recognition-optimizer/`. The base probe ran in a temporary detached
worktree under `/tmp`; no product commit was created or amended.
