# Review notes — 2026-11-29 (two independent audits)

The driver files in this directory are the run output and are not edited. These
notes correct two summary statements that the audits found too broad:

1. **Artifact 3 harness summary.** `run-status.txt` reports
   `harness_summary=artifact_3=6P/0F`, but `harness-artifact-3.json` has
   `pass=6, fail=0, partial=1 (text content), not_run=6`. The pixel-comparison
   row ("original appearance") is `NOT_RUN` for the AcroForm leg because only
   indices 1, 2 and 4 have an `expectations-artifact-N.json`. The AcroForm
   flattening is proven by `artifact-3-acroform.txt` (no `/AcroForm`,
   `/Widget`, `/FT /Tx`), `artifact-3-pdfinfo.txt` (`Form: none`) and
   `artifact-3-pdftotext.txt` (the fixture value survives), not by that row.
2. **Placement `NOT_APPLICABLE` for artifact 3.** The journey leg draws no
   *filled* value; the visible `Feldwert` in artifact 3 is the source fixture's
   own text (a form XObject), so the journey metric does not apply. It is not a
   claim that the artifact contains no text.

Limits carried from the run and the audits: debug APK, no release AAB, no
signature, no Play upload; the run was at detached HEAD `b2467c0f` (empty
`branch` in `git-identity.txt`); the driver's default `T334_EVIDENCE_DIR`
(`2026-11-27-t109-export-harness`) is stale and was bound explicitly to this
directory; permit admission is self-attested (`compute-lock.txt`); artifact 2's
placement reuses the leg-1 field-rect marker (`FIELD_RECT_MATCH=1` in the
integration log).
