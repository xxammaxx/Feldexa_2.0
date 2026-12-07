# Cross-form independent ground truth — Wohngeld, Bürgergeld, BAföG, Rente, Justiz

| Field | Value |
|---|---|
| Task | `crossform-gt` |
| Role | worker |
| Branch | `fex-de-crossform-gt` |
| Base / head | `main` `3a8b4a0` |
| GT artifact | `reports/fex-de/crossform-gt-2026-12-07` (38 GT documents, 5,349 fields) |
| Extractor | `tools/corpus/fex-de/extract_ground_truth.py` 1.2.0, schema 1.1.0 |
| Corpus | `fex-de-0.1-pilot-2026-12-03`, manifest `b088f9d` |
| Development metrics run | retained `reports/fex-de/corpus/run-20261206-crossform-fix-on` (`f0685e8`, recall=1) |
| Validation metrics run | fresh `reports/fex-de/corpus/run-20261207-crossform-gt-validation` (`3a8b4a0`) |
| T403 v3 metrics run | retained `reports/t403/run-20261206-main-e2e-501` (`3a8b4a0`) |
| Device | `emulator-5554`, AVD `T025_Pixel7_API35_KVM_20261115`, API 35 |

## 1. Result

Independent GT now covers **38 of 39** forms in the five target families: 5,349
fields over 212 pages. The only form without field GT is
`justiz-insolvenzantrag` (static PDF, no AcroForm; the extractor's print-only
fallback found no tick-box squares, so it would emit an empty field set).

| Family | Split | Corpus forms | GT forms | GT pages | Corpus AcroForm entries | GT fields | Prior GT forms |
|---|---|---:|---:|---:|---:|---:|---:|
| Wohngeld | validation | 4 | 4 | 35 | 1,437 | 1,429 | 1 |
| Bürgergeld | development | 16 | 16 | 65 | 1,230 | 1,230 | 1 |
| BAföG | development | 10 | 10 | 34 | 822 | 822 | 1 |
| Rente | validation | 3 | 3 | 46 | 1,031 | 1,031 | 1 |
| Justiz | validation | 6 | 5 | 32 | 850 | 837 | 0 |
| **Total** |  | **39** | **38** | **212** | **5,370** | **5,349** | **4** |

All 21 excluded widgets are pushbuttons, hidden fields or calculation helpers,
never paper fields. The GT field count therefore covers every accepted paper
field of the 38 forms.

Before this task the target families had independent GT for 4 of 39 forms and
820 of 5,370 AcroForm entries (15.3 %): BAföG Formblatt 1, Bürgergeld Anlage
UH1, Wohngeld Bayern Mietzuschuss and Rente V0100. Justiz had none.

## 2. Existing GT audit

Two committed/reproduced GT artifacts were inspected:

| Artifact | Forms | Fields | Extractor | SHA-256 |
|---|---:|---:|---|---|
| `2026-12-04-fex-de-gt` (authoritative 1.2.0 copy) | 6 | 1,066 | 1.2.0 | manifest `fed34780...` |
| `2026-12-05-t403-gt-full-v3` | 1 (Wohngeld print edition) | 388 | 1.2.0 | field GT `2411a3b7...` |

The `2026-12-04-fex-de-gt` copy in `worktrees/fex-de-corpus-gt` is stale:
extractor 1.1.0, GT file `2c9644f3...` for BAföG Formblatt 1. The newer copy in
`worktrees/fex-de-t403-gt-full` and `worktrees/fex-de-gt-corrections` is
extractor 1.2.0, GT file `430a39d8...`. The difference is label text, not
geometry: for example `p04-radio-001` is the printed question in 1.1.0 and
`ja` in 1.2.0. Using the stale copy changes BAföG Formblatt 1 label accuracy
from 25/46 to 24/46. This task uses the 1.2.0 copy only.

Re-extraction with the current extractor reproduced all four pre-existing
target-family documents byte-for-byte (`bafoeg-formblatt-1` `430a39d8...`,
`buergergeld-anlage-uh1` `98c449cc...`, `rente-v0100-kontenklaerung`
`e6c6ae33...`, `wohngeld-bayern-mietzuschuss` `24967b46...`), so the new
artifact is a consistent superset, not a divergent re-labeling.

## 3. Construction and provenance

Each GT document is built only from primary document evidence:

- native AcroForm widget rectangles from `qpdf` JSON plus `qpdf --show-object`;
- MuPDF structured text char quads for printed labels;
- MuPDF vector traces for rectangles and writing lines;
- page geometry from `pdfinfo` and qpdf page objects.

No product prediction, no network and no cloud service is used. Every document
records `source.sourceBinding.sourcePdfSha256`, `form.sha256`,
`form.localPath`, extractor version, tool versions and the deterministic
coordinate transform. The committed GT carries geometry and printed labels
only; the PDFs remain host-local.

| Property | Value |
|---|---|
| Extractor version | 1.2.0 |
| Schema | 1.1.0 |
| Tools | qpdf 12.4.2, mutool 1.28.5, pdfinfo 26.10.0 |
| Coordinate space | page-display points, top-left, y down |
| Determinism | fresh extraction reproduced the 1.2.0 GT bytes exactly |
| GT manifest SHA-256 | `3de3bbca4667ec179e5db37277fa141750e83fd218a2339d4d903cd0685d124f` |
| Artifact JSON count | 38 GT documents + manifest + coverage + metrics |

The GT manifest lists every form with family, split, page count, source PDF
SHA-256, field counts, label verification and exclusion counts. `coverage.json`
adds the SHA-256 of every committed GT file.

## 4. Rights status

**No family is rights-cleared.** Every one of the 39 corpus entries carries
`terms.clearance = pending-owner-confirmation` and `terms.license = not-stated`;
the corpus freeze status is `frozen-pending-rights-clearance`. The recorded
legal basis is *amtliches Werk, § 5 UrhG* as an assessment, not legal advice.

The GT artifacts contain no PDF bytes, no document images and no personal data.
They contain field rectangles and printed label text only. Committing them does
not redistribute the forms. Owner clearance is still required before any
product distribution or public corpus release.

## 5. Metrics on `main` `3a8b4a0`

Official `tools/metrics/field_metrics.dart` (IoU ≥ 0.5, official normalizer).
Corpus GT 1.1.0 was converted mechanically to field GT v1: `radio → checkbox`,
`choice → text`; geometry, labels and all other types are unchanged.

`P` is type-agnostic detection precision, `R` type-agnostic recall. Label
accuracy is correct claims / matched GT fields with label text. Fully correct
requires matched, same type and, when label-required, a normalized-correct
label.

| Family | GT forms | GT fields | Pred. | Matched | P | R | Label acc. | Label cov. | E2E label recall | Type acc. | Fully correct |
|---|---:|---:|---:|---:|---:|---:|---|---|---|---|---:|
| Wohngeld | 4 | 1,429 | 1,349 | 1,020 | 0.7561 | 0.7138 | 656/975 = 0.6728 | 914/1,020 = 0.8961 | 656/1,429 = 0.4591 | 902/1,020 = 0.8843 | 583/1,429 = 0.4080 |
| Bürgergeld | 16 | 1,230 | 1,022 | 820 | 0.8023 | 0.6667 | 601/809 = 0.7429 | 753/820 = 0.9183 | 601/1,230 = 0.4886 | 714/820 = 0.8707 | 518/1,230 = 0.4211 |
| BAföG | 10 | 822 | 405 | 251 | 0.6198 | 0.3054 | 160/251 = 0.6375 | 247/251 = 0.9841 | 160/822 = 0.1946 | 249/251 = 0.9920 | 160/822 = 0.1946 |
| Rente | 3 | 1,031 | 582 | 536 | 0.9210 | 0.5199 | 132/536 = 0.2463 | 535/536 = 0.9981 | 132/1,031 = 0.1280 | 492/536 = 0.9179 | 101/1,031 = 0.0980 |
| Justiz | 5 | 837 | 723 | 526 | 0.7275 | 0.6284 | 248/509 = 0.4872 | 482/526 = 0.9164 | 248/837 = 0.2963 | 442/526 = 0.8403 | 205/837 = 0.2449 |
| **All 38** | **38** | **5,349** | **4,081** | **3,153** | **0.7726** | **0.5895** | **1,797/3,080 = 0.5834** | **2,931/3,153 = 0.9296** | **1,797/5,349 = 0.3360** | **2,799/3,153 = 0.8877** | **1,567/5,349 = 0.2930** |

Same-type detection is lower than type-agnostic detection in every family; the
full per-form and per-type numbers are in `metrics-summary.json` and
`metrics/<form>.metrics.json`.

The wide family spread is real, not an averaging artifact:

- **Bürgergeld** is the strongest family: 82.0 % type-agnostic precision and
  74.3 % label accuracy over 16 forms.
- **BAföG** has high label coverage (98.4 % of matched fields) and 99.2 % type
  accuracy on matched pairs, but low detection recall (30.5 %) because many
  printed writing bands are not proposed.
- **Rente** has high detection precision (92.1 %) but very low recall (52.0 %)
  and 24.6 % label accuracy; 442 of its 1,031 GT labels are `ambiguous` and
  checkbox labels are dense table cells, so absolute label accuracy is the main
  weakness.
- **Justiz** is a new GT family with 62.8 % detection recall and 48.7 % label
  accuracy over five dense legal forms.
- **Wohngeld** has 71.4 % detection recall and 67.3 % label accuracy across all
  four corpus editions.

## 6. T403 Wohngeld v3 reference (separate print edition)

The T403 artifact is a different Wohngeld edition (fixture `57f4f3f9...`), so it
is not part of the corpus family coverage above. It is reported separately
because the task names it as an existing GT artifact.

| Metric | Value |
|---|---|
| GT fields | 388 |
| Predictions | 371 |
| Matched | 365 |
| Type-agnostic P / R / F1 | 0.9838 / 0.9407 / 0.9618 |
| Label accuracy | 272/365 = 0.7452 |
| Label coverage | 353/365 = 0.9671 |
| E2E label recall | 272/388 = 0.7010 |
| Type accuracy | 285/365 = 0.7808 |
| Fully correct | 225/388 = 0.5799 |

The metrics were recomputed with the official Dart tool from
`field-gt-v3.json` after dropping the optional `labelRect`/`labelSpans` keys,
whose `xPt` fields field GT v1 rejects. Geometry, labels and types were not
changed. These values reproduce the v3 report's official full-form row.

## 7. Per-form table

| Family | Form | Split | GT | Pred. | Match | P | R | Label acc. | Type acc. | Fully correct |
|---|---|---|---:|---:|---:|---:|---:|---|---|---:|
| wohngeld | `wohngeld-bayern-mietzuschuss` | validation | 385 | 367 | 295 | 0.8038 | 0.7662 | 190/288 = 0.6597 | 203/295 = 0.6881 | 133/385 = 0.3455 |
| wohngeld | `wohngeld-bayern-verdienstbescheinigung` | validation | 133 | 123 | 109 | 0.8862 | 0.8195 | 19/86 = 0.2209 | 104/109 = 0.9541 | 15/133 = 0.1128 |
| wohngeld | `wohngeld-berlin-lastenzuschuss` | validation | 477 | 422 | 304 | 0.7204 | 0.6373 | 218/290 = 0.7517 | 293/304 = 0.9638 | 213/477 = 0.4465 |
| wohngeld | `wohngeld-berlin-mietzuschuss` | validation | 434 | 437 | 312 | 0.7140 | 0.7189 | 229/311 = 0.7363 | 302/312 = 0.9679 | 222/434 = 0.5115 |
| buergergeld | `buergergeld-anlage-bb` | development | 27 | 32 | 23 | 0.7188 | 0.8519 | 16/21 = 0.7619 | 17/23 = 0.7391 | 12/27 = 0.4444 |
| buergergeld | `buergergeld-anlage-ek` | development | 77 | 70 | 59 | 0.8429 | 0.7662 | 47/59 = 0.7966 | 55/59 = 0.9322 | 43/77 = 0.5584 |
| buergergeld | `buergergeld-anlage-hg` | development | 26 | 27 | 18 | 0.6667 | 0.6923 | 17/18 = 0.9444 | 11/18 = 0.6111 | 11/26 = 0.4231 |
| buergergeld | `buergergeld-anlage-kdu` | development | 80 | 83 | 74 | 0.8916 | 0.9250 | 56/69 = 0.8116 | 67/74 = 0.9054 | 50/80 = 0.6250 |
| buergergeld | `buergergeld-anlage-ki` | development | 82 | 57 | 44 | 0.7719 | 0.5366 | 28/44 = 0.6364 | 38/44 = 0.8636 | 24/82 = 0.2927 |
| buergergeld | `buergergeld-anlage-meb` | development | 41 | 51 | 35 | 0.6863 | 0.8537 | 31/34 = 0.9118 | 29/35 = 0.8286 | 26/41 = 0.6341 |
| buergergeld | `buergergeld-anlage-se` | development | 33 | 44 | 33 | 0.7500 | 1.0000 | 21/33 = 0.6364 | 28/33 = 0.8485 | 16/33 = 0.4848 |
| buergergeld | `buergergeld-anlage-sv` | development | 19 | 19 | 9 | 0.4737 | 0.4737 | 8/9 = 0.8889 | 5/9 = 0.5556 | 5/19 = 0.2632 |
| buergergeld | `buergergeld-anlage-uf` | development | 167 | 164 | 147 | 0.8963 | 0.8802 | 101/146 = 0.6918 | 140/147 = 0.9524 | 95/167 = 0.5689 |
| buergergeld | `buergergeld-anlage-uh1` | development | 44 | 52 | 38 | 0.7308 | 0.8636 | 27/38 = 0.7105 | 28/38 = 0.7368 | 21/44 = 0.4773 |
| buergergeld | `buergergeld-anlage-uh2` | development | 44 | 52 | 38 | 0.7308 | 0.8636 | 30/38 = 0.7895 | 31/38 = 0.8158 | 24/44 = 0.5455 |
| buergergeld | `buergergeld-anlage-uh3` | development | 78 | 69 | 54 | 0.7826 | 0.6923 | 42/54 = 0.7778 | 47/54 = 0.8704 | 35/78 = 0.4487 |
| buergergeld | `buergergeld-anlage-ve` | development | 20 | 18 | 10 | 0.5556 | 0.5000 | 9/10 = 0.9000 | 5/10 = 0.5000 | 5/20 = 0.2500 |
| buergergeld | `buergergeld-anlage-vm` | development | 212 | 92 | 78 | 0.8478 | 0.3679 | 58/78 = 0.7436 | 66/78 = 0.8462 | 49/212 = 0.2311 |
| buergergeld | `buergergeld-anlage-wep` | development | 133 | 92 | 75 | 0.8152 | 0.5639 | 52/74 = 0.7027 | 69/75 = 0.9200 | 48/133 = 0.3609 |
| buergergeld | `buergergeld-hauptantrag` | development | 147 | 100 | 85 | 0.8500 | 0.5782 | 58/84 = 0.6905 | 78/85 = 0.9176 | 54/147 = 0.3673 |
| bafoeg | `bafoeg-formblatt-1` | development | 235 | 87 | 46 | 0.5287 | 0.1957 | 25/46 = 0.5435 | 46/46 = 1.0000 | 25/235 = 0.1064 |
| bafoeg | `bafoeg-formblatt-10` | development | 55 | 32 | 27 | 0.8438 | 0.4909 | 16/27 = 0.5926 | 27/27 = 1.0000 | 16/55 = 0.2909 |
| bafoeg | `bafoeg-formblatt-2` | development | 90 | 44 | 38 | 0.8636 | 0.4222 | 33/38 = 0.8684 | 38/38 = 1.0000 | 33/90 = 0.3667 |
| bafoeg | `bafoeg-formblatt-3` | development | 127 | 74 | 44 | 0.5946 | 0.3465 | 20/44 = 0.4545 | 44/44 = 1.0000 | 20/127 = 0.1575 |
| bafoeg | `bafoeg-formblatt-4` | development | 50 | 25 | 13 | 0.5200 | 0.2600 | 12/13 = 0.9231 | 13/13 = 1.0000 | 12/50 = 0.2400 |
| bafoeg | `bafoeg-formblatt-5` | development | 21 | 5 | 3 | 0.6000 | 0.1429 | 3/3 = 1.0000 | 3/3 = 1.0000 | 3/21 = 0.1429 |
| bafoeg | `bafoeg-formblatt-6` | development | 67 | 32 | 21 | 0.6562 | 0.3134 | 12/21 = 0.5714 | 21/21 = 1.0000 | 12/67 = 0.1791 |
| bafoeg | `bafoeg-formblatt-7` | development | 83 | 31 | 15 | 0.4839 | 0.1807 | 3/15 = 0.2000 | 14/15 = 0.9333 | 3/83 = 0.0361 |
| bafoeg | `bafoeg-formblatt-8` | development | 51 | 41 | 26 | 0.6341 | 0.5098 | 22/26 = 0.8462 | 26/26 = 1.0000 | 22/51 = 0.4314 |
| bafoeg | `bafoeg-formblatt-9` | development | 43 | 34 | 18 | 0.5294 | 0.4186 | 14/18 = 0.7778 | 17/18 = 0.9444 | 14/43 = 0.3256 |
| rente | `rente-r0100-versichertenrente` | validation | 495 | 260 | 235 | 0.9038 | 0.4747 | 59/235 = 0.2511 | 225/235 = 0.9574 | 50/495 = 0.1010 |
| rente | `rente-r0110-umwandlungsantrag` | validation | 380 | 206 | 190 | 0.9223 | 0.5000 | 47/190 = 0.2474 | 184/190 = 0.9684 | 42/380 = 0.1105 |
| rente | `rente-v0100-kontenklaerung` | validation | 156 | 116 | 111 | 0.9569 | 0.7115 | 26/111 = 0.2342 | 83/111 = 0.7477 | 9/156 = 0.0577 |
| justiz | `justiz-beratungshilfe` | validation | 121 | 129 | 99 | 0.7674 | 0.8182 | 53/99 = 0.5354 | 70/99 = 0.7071 | 31/121 = 0.2562 |
| justiz | `justiz-durchsuchungsanordnung` | validation | 32 | 58 | 27 | 0.4655 | 0.8438 | 7/22 = 0.3182 | 26/27 = 0.9630 | 6/32 = 0.1875 |
| justiz | `justiz-mahnbescheid-nur` | validation | 48 | 56 | 11 | 0.1964 | 0.2292 | 5/11 = 0.4545 | 7/11 = 0.6364 | 1/48 = 0.0208 |
| justiz | `justiz-pkh-erklaerung` | validation | 286 | 277 | 237 | 0.8556 | 0.8287 | 125/237 = 0.5274 | 190/237 = 0.8017 | 109/286 = 0.3811 |
| justiz | `justiz-vollstreckungsauftrag-gv` | validation | 350 | 203 | 152 | 0.7488 | 0.4343 | 58/140 = 0.4143 | 149/152 = 0.9803 | 58/350 = 0.1657 |

## 8. Runs and equivalence

- **Development** (BAföG, Bürgergeld): retained run
  `run-20261206-crossform-fix-on`, head `f0685e8`, explicit
  `FEX_DE_RECALL_RECONSTRUCTION=1`, 26 forms / 99 pages / 1,427 suggestions,
  PASS. Between `f0685e8` and `3a8b4a0` the recognition packages and app lib are
  identical except the editor's default-flag read; the explicit `=1` build is
  exactly the `3a8b4a0` default behavior. This is a bound retained run, not a
  new measurement.
- **Validation** (Wohngeld, Rente, Justiz): fresh run
  `run-20261207-crossform-gt-validation` at head `3a8b4a0`, evidence class
  EMULATOR, 13 forms / 145 pages / 4,070 suggestions, PASS.
  `evidence.json` SHA-256
  `228c26e3099ded9ed664e3375958436962e1af0c2268679b3ca2e119b6a3a515`.
- **T403 v3**: retained `run-20261206-main-e2e-501` at head `3a8b4a0`, 371
  suggestions, PASS.

## 9. Holdout discipline

No target-family form is in the holdout split. The only corpus holdout families
are Ausländer, Elterngeld, Kindergeld, Meldewesen and Sozialhilfe; none was
inspected, scored or used for any decision here. The validation-family results
above are reported as measurements only. This task changes no algorithm,
scorer, threshold, default or product behavior.

## 10. Limitations and open work

1. **`justiz-insolvenzantrag` has no field GT.** It is a 32-page static PDF with
   no AcroForm. The extractor's print-only fallback emits printed tick-box
   squares only and found none. A print-only text/writing-line GT extractor is
   still missing; this form is therefore not scored. Justiz coverage is 5/6
   forms but all 837 accepted paper fields of the five AcroForm forms.
2. **Label ambiguity is high in table-heavy forms.** Rente has 442 of 1,031
   ambiguous GT labels, Justiz 251 of 837 and Wohngeld 410 of 1,429. These labels
   are still independent and verified against the text layer, but they depress
   the normalized label metric.
3. **Product suggestions can include the printed label.** The GT rectangle is
   the widget/writing box, so a product rectangle that spans the label and the
   box has lower IoU. Detection rates here are conservative, as in prior
   cross-form reports.
4. **The stale 1.1.0 GT copy remains in `worktrees/fex-de-corpus-gt`.** This task
   did not edit another worktree. Downstream consumers must use the 1.2.0 copy
   or this artifact.
5. **No holdout scoring.** That is deliberate; no final-evaluation claim is made.

## 11. Reproduction

```sh
# GT for all 39 target forms (skips the static Justiz insolvency form)
FEX_DE_CORPUS_DIR=.../corpus/fex-de python3 tools/corpus/fex-de/extract_ground_truth.py \
  --pdf ... --manifest tools/corpus/fex-de/manifest.json \
  --out reports/fex-de/crossform-gt-2026-12-07/<split>/<id>.json

python3 tools/corpus/fex-de/extract_ground_truth.py \
  --artifact-root reports/fex-de/crossform-gt-2026-12-07

# Fresh validation product run on main 3a8b4a0
tools/android/fex_corpus_drive.sh --family wohngeld --family rente --family justiz \
  --evidence-dir .../run-20261207-crossform-gt-validation

# Official metrics, one form at a time
dart run tools/metrics/field_metrics.dart \
  --run <run>/forms/<id>.json --gt <converted-field-gt-v1>.json \
  --output reports/fex-de/crossform-gt-2026-12-07/metrics/<id>.metrics.json
```

## 12. Changes

Only `reports/fex-de/crossform-gt-2026-12-07/**` is added. No product code,
scorer, threshold, schema, corpus manifest or GT in another worktree is changed.
