# FEX-DE-10F2 — hierarchical graph assignment port

| Field | Value |
|---|---|
| Task | `FEX-DE-10F2` (Pi Maintainer recovery) |
| Date | 2026-12-05 |
| Worktree | `worktrees/fex-de-graph-port` |
| Branch | `fex-de-graph-port` |
| Base | `1baae77` |
| Reference | `rec-opt-graph@9131357`; combined geometry `rec-opt-combined2@879db69` |
| Model | `deepseek/deepseek-v4-flash` only; ZAI not used |

## 1. Verdict

The graph decision model is ported as a standalone pure-Dart module with a
deterministic capacitated assignment, frozen Python goldens on the two real
production corpora, and the gated geometry header-fill. The module is behind a
product feature flag that defaults off, so no existing recognition output
changes. The full product cutover and OCR transfer measurement are explicitly
left as follow-up (section 8).

## 2. Delivered

- `packages/feldexa_recognition/lib/src/graph_assignment.dart`
  - document/page/section/row/column/cell hierarchy, caption blocks, option
    regions and 1..N-line option windows;
  - the reference cost model (relation evidence, base/gap/alignment/overlap/
    shape/structure/confidence/uncertainty/type and hierarchy terms);
  - header domains and kinds, primary-header guard, row-option pass,
    header-capacity stabilisation;
  - deterministic rectangular Hungarian assignment over
    `fields x (unit slots + unresolved options)`; forbidden edges use the
    reference `1e15`, ties use the reference SHA-256 stable edge rank;
  - `GraphGeometryHeaderFill` gated on caller-supplied reconstructed PDF
    vector cells with `measuredSides >= 3` and a compact header; no cells =>
    no effect.
- `FieldTypingConfig.graphAssignment` (default `false`) and the opt-in wiring
  in `FieldTyping.assign`; optional `graphCellsByPage` input applies the
  geometry fill only when the caller supplies measured cells.
- Fixtures: `packages/feldexa_recognition/test/fixtures/graph_parity/`
  - `t403_input.json` / `t403_expected.json` — 337 boxes, 727 text lines;
  - `corpus_b_input.json` / `corpus_b_expected.json` — 333 boxes, 730 lines;
  - `geometry_corpus_b_expected.json` — 424 reconstructed cells, 8 pages,
    12 accepted / 9 rejected fills;
  - `geometry_fill_expected.json` — small semantic fill case;
  - full provenance: run/PDF SHA-256, corrected-GT SHA-256, module SHA-256,
    Python/NumPy/SciPy, Poppler, MuPDF, reference commit and generation
    command.
- `packages/feldexa_recognition/test/graph_assignment_parity_test.dart`.

## 3. Parity (semantic and numeric)

| Corpus | Boxes | Assigned | Ambiguous | Unresolved | Semantic parity | Cost parity |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| T403 (`2026-12-04-label-words-r2`) | 337 | 265 | 38 | 34 | 337/337 | 337/337 |
| Corrected-GT B (`2026-12-04-smoke-2forms-r2`) | 333 | 258 | 39 | 36 | 333/333 | 333/333 |

Compared per box: status, label, anchor observation id, block id, header kind,
header domain size, window/region flags and cost (`< 1e-9`), plus page
observation/candidate/shared-label counts. The first run was RED on cost
precision only (goldens were rounded to 6 decimals); the semantic fields
matched. Goldens now store the reference float verbatim.

## 4. Geometry header-fill

The real corpus run reconstructed 424 cells from the PDF vector rules. With
`minCellSides = 3`, the fill accepted 12 and rejected 9, exactly matching the
combined2 report:

- accepted: `s_p1_0007, s_p1_0018, s_p1_0029, s_p1_0040, s_p1_0051,
  s_p4_0014, s_p4_0015, s_p4_0023, s_p4_0046, s_p7_0003, s_p7_0005,
  s_p7_0006`;
- rejected: lowercase starts and one unbalanced parenthesis
  (`s_p1_0049`, `s_p2_0027`, `s_p3_0025`, `s_p3_0031`, `s_p3_0035`,
  `s_p4_0022`, `s_p4_0024`, `s_p4_0041`, `s_p4_0048`).

The pass gates on the original suggestion type (`text`, `multiline`, `date`,
`number`, `signature`), not the graph-normalised `text/checkbox`; date and
signature fields are therefore not skipped. Without cells the pass returns the
input unchanged.

## 5. Feature flag / contract

`FieldTypingConfig.graphAssignment` defaults to `false`; `FieldTyping.assign`
only routes through `GraphAssignmentEngine` when a caller opts in. The public
`FieldAssignment` / suggestion export contract is unchanged. The module adds no
form id, page number, coordinate, GT label or vocabulary table, and starts no
second OCR pipeline.

## 6. Gates

| Gate | Result |
| --- | --- |
| Targeted parity/geometry test | 6/6 pass |
| Recognition suite | 614/614 pass (608 pre-existing + 6 new) |
| `dart format --set-exit-if-changed` | clean |
| `dart analyze` (changed files) | clean |
| Whole-suite behavior with flag off | unchanged |

RED on the first run: `t403: Python graph parity on 337 boxes`,
`corpus_b: Python graph parity on 333 boxes`,
`real corpus geometry: 424 vector cells, 12 accepted / 9 rejected`.
GREEN after the golden-precision and rejected-label-view fixes; all six tests
pass.

## 7. Determinism

Two solves of the 333-box corpus render byte-identical assignment maps. The
edge rank is the reference SHA-256 rank; the solver never uses row/column
position as a tie-break.

## 8. Explicit gaps / TODO

1. **Product cutover is opt-in only.** `FieldTypingConfig.graphAssignment`
   is wired and tested, but no app/application call site enables it and no
   end-to-end OCR/ML Kit transfer metric is measured. The Python lab uses the
   PDF text layer as an OCR stand-in.
2. **Native vector-cell adapter.** `GraphGeometryHeaderFill` consumes measured
   cells; extracting them from the platform PDF/MuPDF trace into
   `GraphCell` is not part of this slice.
3. **Controlled textnorm E** is not ported here (separate lane).
4. **Solver algorithm parity** relies on the stable SHA-256 rank making the
   optimum unique; semantic and cost parity on both corpora is exact, but the
   Hungarian implementation is not scipy's LAPJV.
5. **Typing** stays on the existing single path; graph labels do not change
   `proposedType` or cue derivation.
