# Frozen cross-form benchmark — 38 forms, 5,349 fields

| Field | Value |
|---|---|
| Task | `xform-benchmark` |
| Role | worker |
| Baseline | `main` `3f87ecd` (`3f87ecd67dd6d903f6a7cff9be6d78e77593a97f`) |
| GT freeze commit | `50f01b4` (`50f01b4c9de203ad5b6601347d261e85e3cdb02c`) |
| Benchmark artifact | `reports/fex-de/crossform-benchmark-2026-12-07/` |
| Ground truth | `reports/fex-de/crossform-gt-2026-12-07/` — 38 documents, 5,349 fields, 212 pages |
| Corpus | `fex-de-0.1-pilot-2026-12-03`, manifest `b088f9db...6a89f5` |
| Development predictions | `run-20261206-crossform-fix-on` (`f0685e8`, explicit recall=1, equivalent to `3a8b4a0` default), 26 forms / 99 pages / 1,427 predictions |
| Validation predictions | `run-20261207-crossform-gt-validation` (`3a8b4a0`), 13 forms / 145 pages / 4,070 predictions; 12 forms / 2,654 predictions scored |
| Metric tool | `tools/metrics/field_metrics.dart`, IoU >= 0.5, official normalizer |
| Device | `emulator-5554`, AVD `T025_Pixel7_API35_KVM_20261115`, API 35 |
| Evidence class | EMULATOR |
| Product code changed | none |

## 1. Result

The benchmark is frozen on **38 of 39** forms in the five target families:
**5,349 GT fields over 212 pages**. The only unscored form is
`justiz-insolvenzantrag` (32-page static PDF, no AcroForm, extractor emits an
empty field set). The 38 documents passed **29/29 verification checks each**:
source PDF SHA-256, GT JSON SHA-256, family/split/path, page count, coordinate
space, zero rotation, label/type/widget counts, corpus-manifest identity, host
PDF SHA-256 and size, extractor contract, and metric-file consistency.

| Family | Split | Corpus forms | GT forms | GT pages | Corpus AcroForm entries | GT fields |
|---|---|---:|---:|---:|---:|---:|
| Wohngeld | validation | 4 | 4 | 35 | 1437 | 1429 |
| Bürgergeld | development | 16 | 16 | 65 | 1230 | 1230 |
| BAföG | development | 10 | 10 | 34 | 822 | 822 |
| Rente | validation | 3 | 3 | 46 | 1031 | 1031 |
| Justiz | validation | 6 | 5 | 32 | 850 | 837 |
| **Total** |  | **39** | **38** | **212** | **5,370** | **5,349** |

The 21 excluded widgets are 3 pushbuttons, 8 hidden text widgets and 10
calculation-helper text widgets. All 10 calculation helpers carry the Print
annotation flag; they are excluded because they have calculation actions
without independent fill semantics, not because they are invisible. They remain
unscored. The GT includes **2 signature fields** in `justiz-pkh-erklaerung`;
the current detector has only text and checkbox kinds, so a same-type match is
impossible and both are unmatched. They stay in the 5,349-field denominator.
Excluding them would change overall detection recall from 0.5895 to 0.5897 and
fully-correct from 0.2930 to 0.2931. GT covers every accepted paper field; the
documented exclusions are unscored.

## 2. Metric definitions

Every number below comes from `tools/metrics/field_metrics.dart`. Matching is
same-page, **type-agnostic IoU >= 0.5**, candidates sorted by IoU descending,
GT order, prediction order, greedy one-to-one. `M` = matched pairs; `A` =
matched GT fields with label text; `L` = GT fields with `labelRequired = true`.
All rates are emitted with numerator and denominator.

1. **Detection, type-agnostic**: `TP = |M|`, `FP = predictions - TP`,
   `FN = GT fields - TP`; `P = TP/(TP+FP)`, `R = TP/(TP+FN)`, `F1` harmonic mean.
2. **Detection, same type**: `TP` counts only pairs with equal type; `FP` and
   `FN` use the same formulas.
3. **Label accuracy** = normalized-correct claims / `A`. A matched labeled GT
   field with no claim counts as wrong.
4. **Label coverage** = matched label-required GT fields with a claim / matched
   label-required GT fields.
5. **End-to-end label recall** = normalized-correct matched label-required GT
   fields / all label-required GT fields.
6. **Label precision** = normalized-correct claims / every prediction with a
   claim, including false detections.
7. **Label F1** = harmonic mean of label precision and end-to-end label recall.
8. **Exact label match** = claim equals GT label after whitespace collapse only.
9. **Normalized label match** = equality after whitespace collapse, lowercase,
   `ä/ö/ü/ß -> ae/oe/ue/ss`, and every non-letter/non-digit run folded to one
   space.
10. **Type accuracy** = same-type pairs / matched pairs.
11. **Fully correct E2E** = matched + same type + (if label-required,
    normalized-correct label claim) / all GT fields.
12. Corpus GT was converted mechanically to field GT v1: `radio -> checkbox`,
    `choice -> text`; geometry, labels and all other types unchanged.

**No oracle in recognition.** The product path receives only the rendered page
and OCR. It never receives this GT, the PDF text layer, field ids or labels.
Scoring is post-hoc. No GT, label, type, threshold or scorer was used to
generate predictions.

## 3. Baseline metrics

### 3.1 Overall

| Family | Forms | Pages | GT fields | Pred. | Match | P | R | F1 | Label acc. | Label cov. | E2E label recall | Label P | Label F1 | Type acc. | Fully correct |
|---|---:|---:|---:|---:|---:|---|---|---|---|---|---|---|---|---:|---|
| wohngeld | 4 | 35 | 1429 | 1349 | 1020 | 0.7561 | 0.7138 | 0.7343 | 656/975 = 0.6728 | 914/1020 = 0.8961 | 656/1429 = 0.4591 | 656/1204 = 0.5449 | 0.4983 | 902/1020 = 0.8843 | 583/1429 = 0.4080 |
| buergergeld | 16 | 65 | 1230 | 1022 | 820 | 0.8023 | 0.6667 | 0.7282 | 601/809 = 0.7429 | 753/820 = 0.9183 | 601/1230 = 0.4886 | 601/888 = 0.6768 | 0.5675 | 714/820 = 0.8707 | 518/1230 = 0.4211 |
| bafoeg | 10 | 34 | 822 | 405 | 251 | 0.6198 | 0.3054 | 0.4091 | 160/251 = 0.6375 | 247/251 = 0.9841 | 160/822 = 0.1946 | 160/387 = 0.4134 | 0.2647 | 249/251 = 0.9920 | 160/822 = 0.1946 |
| rente | 3 | 46 | 1031 | 582 | 536 | 0.9210 | 0.5199 | 0.6646 | 132/536 = 0.2463 | 535/536 = 0.9981 | 132/1031 = 0.1280 | 132/572 = 0.2308 | 0.1647 | 492/536 = 0.9179 | 101/1031 = 0.0980 |
| justiz | 5 | 32 | 837 | 723 | 526 | 0.7275 | 0.6284 | 0.6744 | 248/509 = 0.4872 | 482/526 = 0.9163 | 248/837 = 0.2963 | 248/612 = 0.4052 | 0.3423 | 442/526 = 0.8403 | 205/837 = 0.2449 |
| **All 38** | **38** | **212** | **5349** | **4081** | **3153** | **0.7726** | **0.5895** | **0.6687** | **1797/3080 = 0.5834** | **2931/3153 = 0.9296** | **1797/5349 = 0.3360** | **1797/3663 = 0.4906** | **0.3988** | **2799/3153 = 0.8877** | **1567/5349 = 0.2930** |

### 3.2 By split

| Split | Forms | Pages | GT fields | Pred. | Match | P | R | F1 | Label acc. | Label cov. | E2E label recall | Type acc. | Fully correct |
|---|---:|---:|---:|---:|---:|---|---|---|---|---|---|---:|---|
| development | 26 | 99 | 2052 | 1427 | 1071 | 0.7505 | 0.5219 | 0.6157 | 761/1060 = 0.7179 | 1000/1071 = 0.9337 | 761/2052 = 0.3709 | 963/1071 = 0.8992 | 678/2052 = 0.3304 |
| validation | 12 | 113 | 3297 | 2654 | 2082 | 0.7845 | 0.6315 | 0.6997 | 1036/2020 = 0.5129 | 1931/2082 = 0.9275 | 1036/3297 = 0.3142 | 1836/2082 = 0.8818 | 889/3297 = 0.2696 |

Validation has 12 scored forms / 2,654 predictions. The retained validation run
also contains `justiz-insolvenzantrag` with 1,416 unscored predictions; adding
them gives the run inventory of 13 forms / 4,070 predictions. The 32 pages of
that form are not part of the 113 scored validation pages.

### 3.3 Per form

| Family | Form | Split | GT | Pred. | Match | P | R | F1 | Label acc. | Label cov. | E2E label recall | Type acc. | Fully correct |
|---|---|---|---:|---:|---:|---|---|---|---|---|---:|---|
| wohngeld | `wohngeld-bayern-mietzuschuss` | validation | 385 | 367 | 295 | 0.8038 | 0.7662 | 0.7846 | 190/288 = 0.6597 | 284/295 = 0.9627 | 190/385 = 0.4935 | 203/295 = 0.6881 | 133/385 = 0.3455 |
| wohngeld | `wohngeld-bayern-verdienstbescheinigung` | validation | 133 | 123 | 109 | 0.8862 | 0.8195 | 0.8516 | 19/86 = 0.2209 | 70/109 = 0.6422 | 19/133 = 0.1429 | 104/109 = 0.9541 | 15/133 = 0.1128 |
| wohngeld | `wohngeld-berlin-lastenzuschuss` | validation | 477 | 422 | 304 | 0.7204 | 0.6373 | 0.6763 | 218/290 = 0.7517 | 273/304 = 0.8980 | 218/477 = 0.4570 | 293/304 = 0.9638 | 213/477 = 0.4465 |
| wohngeld | `wohngeld-berlin-mietzuschuss` | validation | 434 | 437 | 312 | 0.7140 | 0.7189 | 0.7164 | 229/311 = 0.7363 | 287/312 = 0.9199 | 229/434 = 0.5276 | 302/312 = 0.9679 | 222/434 = 0.5115 |
| buergergeld | `buergergeld-anlage-bb` | development | 27 | 32 | 23 | 0.7188 | 0.8519 | 0.7797 | 16/21 = 0.7619 | 20/23 = 0.8696 | 16/27 = 0.5926 | 17/23 = 0.7391 | 12/27 = 0.4444 |
| buergergeld | `buergergeld-anlage-ek` | development | 77 | 70 | 59 | 0.8429 | 0.7662 | 0.8027 | 47/59 = 0.7966 | 54/59 = 0.9153 | 47/77 = 0.6104 | 55/59 = 0.9322 | 43/77 = 0.5584 |
| buergergeld | `buergergeld-anlage-hg` | development | 26 | 27 | 18 | 0.6667 | 0.6923 | 0.6792 | 17/18 = 0.9444 | 18/18 = 1.0000 | 17/26 = 0.6538 | 11/18 = 0.6111 | 11/26 = 0.4231 |
| buergergeld | `buergergeld-anlage-kdu` | development | 80 | 83 | 74 | 0.8916 | 0.9250 | 0.9080 | 56/69 = 0.8116 | 62/74 = 0.8378 | 56/80 = 0.7000 | 67/74 = 0.9054 | 50/80 = 0.6250 |
| buergergeld | `buergergeld-anlage-ki` | development | 82 | 57 | 44 | 0.7719 | 0.5366 | 0.6331 | 28/44 = 0.6364 | 43/44 = 0.9773 | 28/82 = 0.3415 | 38/44 = 0.8636 | 24/82 = 0.2927 |
| buergergeld | `buergergeld-anlage-meb` | development | 41 | 51 | 35 | 0.6863 | 0.8537 | 0.7609 | 31/34 = 0.9118 | 34/35 = 0.9714 | 31/41 = 0.7561 | 29/35 = 0.8286 | 26/41 = 0.6341 |
| buergergeld | `buergergeld-anlage-se` | development | 33 | 44 | 33 | 0.7500 | 1.0000 | 0.8571 | 21/33 = 0.6364 | 28/33 = 0.8485 | 21/33 = 0.6364 | 28/33 = 0.8485 | 16/33 = 0.4848 |
| buergergeld | `buergergeld-anlage-sv` | development | 19 | 19 | 9 | 0.4737 | 0.4737 | 0.4737 | 8/9 = 0.8889 | 9/9 = 1.0000 | 8/19 = 0.4211 | 5/9 = 0.5556 | 5/19 = 0.2632 |
| buergergeld | `buergergeld-anlage-uf` | development | 167 | 164 | 147 | 0.8963 | 0.8802 | 0.8882 | 101/146 = 0.6918 | 124/147 = 0.8435 | 101/167 = 0.6048 | 140/147 = 0.9524 | 95/167 = 0.5689 |
| buergergeld | `buergergeld-anlage-uh1` | development | 44 | 52 | 38 | 0.7308 | 0.8636 | 0.7917 | 27/38 = 0.7105 | 34/38 = 0.8947 | 27/44 = 0.6136 | 28/38 = 0.7368 | 21/44 = 0.4773 |
| buergergeld | `buergergeld-anlage-uh2` | development | 44 | 52 | 38 | 0.7308 | 0.8636 | 0.7917 | 30/38 = 0.7895 | 34/38 = 0.8947 | 30/44 = 0.6818 | 31/38 = 0.8158 | 24/44 = 0.5455 |
| buergergeld | `buergergeld-anlage-uh3` | development | 78 | 69 | 54 | 0.7826 | 0.6923 | 0.7347 | 42/54 = 0.7778 | 50/54 = 0.9259 | 42/78 = 0.5385 | 47/54 = 0.8704 | 35/78 = 0.4487 |
| buergergeld | `buergergeld-anlage-ve` | development | 20 | 18 | 10 | 0.5556 | 0.5000 | 0.5263 | 9/10 = 0.9000 | 10/10 = 1.0000 | 9/20 = 0.4500 | 5/10 = 0.5000 | 5/20 = 0.2500 |
| buergergeld | `buergergeld-anlage-vm` | development | 212 | 92 | 78 | 0.8478 | 0.3679 | 0.5132 | 58/78 = 0.7436 | 78/78 = 1.0000 | 58/212 = 0.2736 | 66/78 = 0.8462 | 49/212 = 0.2311 |
| buergergeld | `buergergeld-anlage-wep` | development | 133 | 92 | 75 | 0.8152 | 0.5639 | 0.6667 | 52/74 = 0.7027 | 73/75 = 0.9733 | 52/133 = 0.3910 | 69/75 = 0.9200 | 48/133 = 0.3609 |
| buergergeld | `buergergeld-hauptantrag` | development | 147 | 100 | 85 | 0.8500 | 0.5782 | 0.6883 | 58/84 = 0.6905 | 82/85 = 0.9647 | 58/147 = 0.3946 | 78/85 = 0.9176 | 54/147 = 0.3673 |
| bafoeg | `bafoeg-formblatt-1` | development | 235 | 87 | 46 | 0.5287 | 0.1957 | 0.2857 | 25/46 = 0.5435 | 45/46 = 0.9783 | 25/235 = 0.1064 | 46/46 = 1.0000 | 25/235 = 0.1064 |
| bafoeg | `bafoeg-formblatt-10` | development | 55 | 32 | 27 | 0.8438 | 0.4909 | 0.6207 | 16/27 = 0.5926 | 27/27 = 1.0000 | 16/55 = 0.2909 | 27/27 = 1.0000 | 16/55 = 0.2909 |
| bafoeg | `bafoeg-formblatt-2` | development | 90 | 44 | 38 | 0.8636 | 0.4222 | 0.5672 | 33/38 = 0.8684 | 38/38 = 1.0000 | 33/90 = 0.3667 | 38/38 = 1.0000 | 33/90 = 0.3667 |
| bafoeg | `bafoeg-formblatt-3` | development | 127 | 74 | 44 | 0.5946 | 0.3465 | 0.4378 | 20/44 = 0.4545 | 43/44 = 0.9773 | 20/127 = 0.1575 | 44/44 = 1.0000 | 20/127 = 0.1575 |
| bafoeg | `bafoeg-formblatt-4` | development | 50 | 25 | 13 | 0.5200 | 0.2600 | 0.3467 | 12/13 = 0.9231 | 13/13 = 1.0000 | 12/50 = 0.2400 | 13/13 = 1.0000 | 12/50 = 0.2400 |
| bafoeg | `bafoeg-formblatt-5` | development | 21 | 5 | 3 | 0.6000 | 0.1429 | 0.2308 | 3/3 = 1.0000 | 3/3 = 1.0000 | 3/21 = 0.1429 | 3/3 = 1.0000 | 3/21 = 0.1429 |
| bafoeg | `bafoeg-formblatt-6` | development | 67 | 32 | 21 | 0.6562 | 0.3134 | 0.4242 | 12/21 = 0.5714 | 20/21 = 0.9524 | 12/67 = 0.1791 | 21/21 = 1.0000 | 12/67 = 0.1791 |
| bafoeg | `bafoeg-formblatt-7` | development | 83 | 31 | 15 | 0.4839 | 0.1807 | 0.2632 | 3/15 = 0.2000 | 14/15 = 0.9333 | 3/83 = 0.0361 | 14/15 = 0.9333 | 3/83 = 0.0361 |
| bafoeg | `bafoeg-formblatt-8` | development | 51 | 41 | 26 | 0.6341 | 0.5098 | 0.5652 | 22/26 = 0.8462 | 26/26 = 1.0000 | 22/51 = 0.4314 | 26/26 = 1.0000 | 22/51 = 0.4314 |
| bafoeg | `bafoeg-formblatt-9` | development | 43 | 34 | 18 | 0.5294 | 0.4186 | 0.4675 | 14/18 = 0.7778 | 18/18 = 1.0000 | 14/43 = 0.3256 | 17/18 = 0.9444 | 14/43 = 0.3256 |
| rente | `rente-r0100-versichertenrente` | validation | 495 | 260 | 235 | 0.9038 | 0.4747 | 0.6225 | 59/235 = 0.2511 | 234/235 = 0.9957 | 59/495 = 0.1192 | 225/235 = 0.9574 | 50/495 = 0.1010 |
| rente | `rente-r0110-umwandlungsantrag` | validation | 380 | 206 | 190 | 0.9223 | 0.5000 | 0.6485 | 47/190 = 0.2474 | 190/190 = 1.0000 | 47/380 = 0.1237 | 184/190 = 0.9684 | 42/380 = 0.1105 |
| rente | `rente-v0100-kontenklaerung` | validation | 156 | 116 | 111 | 0.9569 | 0.7115 | 0.8162 | 26/111 = 0.2342 | 111/111 = 1.0000 | 26/156 = 0.1667 | 83/111 = 0.7477 | 9/156 = 0.0577 |
| justiz | `justiz-beratungshilfe` | validation | 121 | 129 | 99 | 0.7674 | 0.8182 | 0.7920 | 53/99 = 0.5354 | 95/99 = 0.9596 | 53/121 = 0.4380 | 70/99 = 0.7071 | 31/121 = 0.2562 |
| justiz | `justiz-durchsuchungsanordnung` | validation | 32 | 58 | 27 | 0.4655 | 0.8438 | 0.6000 | 7/22 = 0.3182 | 26/27 = 0.9630 | 7/32 = 0.2188 | 26/27 = 0.9630 | 6/32 = 0.1875 |
| justiz | `justiz-mahnbescheid-nur` | validation | 48 | 56 | 11 | 0.1964 | 0.2292 | 0.2115 | 5/11 = 0.4545 | 10/11 = 0.9091 | 5/48 = 0.1042 | 7/11 = 0.6364 | 1/48 = 0.0208 |
| justiz | `justiz-pkh-erklaerung` | validation | 286 | 277 | 237 | 0.8556 | 0.8287 | 0.8419 | 125/237 = 0.5274 | 221/237 = 0.9325 | 125/286 = 0.4371 | 190/237 = 0.8017 | 109/286 = 0.3811 |
| justiz | `justiz-vollstreckungsauftrag-gv` | validation | 350 | 203 | 152 | 0.7488 | 0.4343 | 0.5497 | 58/140 = 0.4143 | 130/152 = 0.8553 | 58/350 = 0.1657 | 149/152 = 0.9803 | 58/350 = 0.1657 |

`metrics/<id>.metrics.json` and `manifest.json` carry every numerator,
denominator, geometry sample and type-confusion row per form. The table omits
label precision and label F1 per form only for width; both are in the JSON.

## 4. Exact error budget

Against 5,349 GT fields and 4,081 scored predictions:

| Loss component | Count | Denominator | Rate |
|---|---:|---|---:|
| GT fields with no matching prediction | 2,196 | 5,349 | 0.4106 |
| Matched pairs with wrong type | 354 | 3,153 | 0.1123 |
| Matched labeled GT fields with no label claim | 180 | 3,080 | 0.0584 |
| Matched labeled GT fields with wrong normalized label | 1,103 | 3,080 | 0.3581 |
| Fully correct fields | 1,567 | 5,349 | 0.2930 |

Label accuracy is 1,797 / 3,080 = 0.5834. The optimizer gap
`matchedWrongClaim = 1,283` is not a disjoint wrong-text count: it includes
the 180 matched labeled fields that make no claim. The disjoint split is
**1,103 wrong normalized claims + 180 missing labeled claims**:

| Family | Wrong normalized claims | Missing labeled claims | Total incorrect matched labeled fields |
|---|---:|---:|---:|
| BAföG | 87 | 4 | 91 |
| Bürgergeld | 148 | 60 | 208 |
| Justiz | 223 | 38 | 261 |
| Rente | 403 | 1 | 404 |
| Wohngeld | 242 | 77 | 319 |
| **All 38** | **1,103** | **180** | **1,283** |

The dominant label loss is **wrong text**, not silence. The dominant detection
loss is **missing proposals**: 2,196 of 5,349 GT fields (41.1 %) have no
prediction at IoU >= 0.5.

Type confusion on matched pairs:

| GT type | Predicted type | Count |
|---|---|---:|
| checkbox | checkbox | 1,545 |
| text | text | 1,244 |
| text | multiline | 171 |
| text | date | 121 |
| text | number | 49 |
| multiline | multiline | 10 |
| multiline | text | 13 |

All 354 type errors are text/multiline subtype errors; no matched checkbox was
typed as a different class.

## 5. Causes, as general rules

The causes below are post-hoc descriptions of prediction behaviour. They are
not recognition inputs and do not use GT at run time.

1. **Unproposed writing bands and table cells drive BAföG recall.** BAföG has
   P 0.6198, R 0.3054 and F1 0.4091. 571 of 822 GT fields have no prediction.
   Matched pairs are nearly perfect by type (249/251 = 0.9920) and label
   coverage is high (247/251 = 0.9841), so the loss is detection recall, not
   type or label coverage. `bafoeg-formblatt-7` misses 68/83 fields;
   `bafoeg-formblatt-1` misses 189/235.
2. **Question-versus-option label selection dominates Rente.** Rente has the
   highest detection precision (0.9210) and very high label coverage
   (535/536 = 0.9981), but label accuracy is only 132/536 = 0.2463 and
   end-to-end label recall 132/1,031 = 0.1280. 403 of its 535 verifiable claims
   are wrong; 337 of those 403 share no normalized token with the GT label
   (token-set diagnostic, not a semantic classification). The observed error
   pattern is a checkbox under a numbered question labelled with the question
   or instruction instead of the option word (`ja`, `nein`, `ist beigefügt`),
   or the reverse. `rente-r0100-versichertenrente` alone has 175/234 verifiable
   labels wrong while 197 matched pairs are checkboxes.
3. **Adjacent-cell merges create both false positives and misses in Justiz.**
   Justiz has P 0.7275, R 0.6284, label accuracy 248/509 = 0.4872 and type
   accuracy 442/526 = 0.8403. `justiz-mahnbescheid-nur` has 45/56 predictions
   unmatched; four predictions each overlap 2-3 adjacent GT widgets, and only
   11/48 GT fields match. 51 matched text fields are typed `multiline` and 16
   are typed `number`.
4. **Dense option groups and caption corruption create wrong labels in Justiz
   and Bürgergeld.** Justiz has 111 wrong labels with no normalized token
   overlap with the GT label, 78 substring and 34 partial-token-overlap wrong
   labels (token-set diagnostic, not a semantic classification); examples
   include `Sparkasse` -> `Spakasse`, `Ich` -> `lch`, and question text
   captured instead of the option. Bürgergeld is the strongest family (F1 0.7282, fully correct 0.4211)
   but still has 86 text->date, 8 text->multiline and 12 text->number type
   errors and adjacent-label merges such as `11 Hausnummer 12 Postleitzahl`.
5. **Label association, not detection, is the Wohngeld
   Verdienstbescheinigung failure.** That form has P 0.8862 and R 0.8195 but
   label accuracy 19/86 = 0.2209 and fully correct 15/133 = 0.1128. 28 of 86
   matched labeled fields have no claim and 39 of 58 verifiable claims are
   wrong. Its detection is strong; the labels are attached to the wrong
   caption or omitted.
6. **Large Bürgergeld annexes lose recall.** `buergergeld-anlage-vm` has 212 GT
   fields, 92 predictions and 78 matches (R 0.3679); 134 fields are missing.
   `buergergeld-anlage-ve` and `-sv` are also low-recall but have small
   denominators (20 and 19 fields), so their rates are noisy.

## 6. Weakest forms and families

### 6.1 Weakest forms by fully-correct E2E

| Rank | Form | Family | Fully correct | Detection F1 | Label acc. | Cause |
|---:|---|---|---:|---|---:|---|
| 1 | `justiz-mahnbescheid-nur` | justiz | 0.0208 | 0.2115 | 0.4545 | 45/56 predictions unmatched; 4 predictions merge 2-3 adjacent GT cells; 37/48 GT fields missing; 4/11 matched types wrong. |
| 2 | `bafoeg-formblatt-7` | bafoeg | 0.0361 | 0.2632 | 0.2000 | 68/83 GT fields missing; only 31 predictions; 11/14 matched labels wrong; type accuracy 14/15. |
| 3 | `rente-v0100-kontenklaerung` | rente | 0.0577 | 0.8162 | 0.2342 | 45/156 GT fields missing; 85/111 matched labels wrong; 28/111 matched types wrong. |
| 4 | `rente-r0100-versichertenrente` | rente | 0.1010 | 0.6225 | 0.2511 | 260/495 GT fields missing; 175/234 verifiable labels wrong; 197 matched checkbox cells. |
| 5 | `bafoeg-formblatt-1` | bafoeg | 0.1064 | 0.2857 | 0.5435 | 189/235 GT fields missing; 20/45 verifiable labels wrong; type accuracy 46/46. |
| 6 | `rente-r0110-umwandlungsantrag` | rente | 0.1105 | 0.6485 | 0.2474 | 190/380 GT fields missing; 143/190 matched labels wrong. |
| 7 | `wohngeld-bayern-verdienstbescheinigung` | wohngeld | 0.1128 | 0.8516 | 0.2209 | 28/86 matched labeled fields have no claim and 39/58 verifiable claims are wrong; detection is strong (P 0.886, R 0.820). |
| 8 | `bafoeg-formblatt-5` | bafoeg | 0.1429 | 0.2308 | 1.0000 | 18/21 GT fields missing; only 5 predictions; small denominator, all 3 matches fully correct. |
| 9 | `bafoeg-formblatt-3` | bafoeg | 0.1575 | 0.4378 | 0.4545 | 83/127 GT fields missing; 24/44 matched labels wrong. |
| 10 | `justiz-vollstreckungsauftrag-gv` | justiz | 0.1657 | 0.5497 | 0.4143 | 198/350 GT fields missing; 66/140 verifiable labels wrong and 16 matched labeled fields have no claim. |

The ordering is sensitive to denominator size. `bafoeg-formblatt-5` has only
21 GT fields and 5 predictions; its 3/3 matched labels are correct, so its
0.1429 fully-correct rate is a recall effect, not a label effect.

### 6.2 Per-family worst three by fully-correct E2E

| Family | Worst three (fully correct, detection F1, label accuracy) |
|---|---|
| Wohngeld | `wohngeld-bayern-verdienstbescheinigung` 0.1128 / 0.8516 / 0.2209; `wohngeld-bayern-mietzuschuss` 0.3455 / 0.7846 / 0.6597; `wohngeld-berlin-lastenzuschuss` 0.4465 / 0.6763 / 0.7517 |
| Bürgergeld | `buergergeld-anlage-vm` 0.2311 / 0.5132 / 0.7436; `buergergeld-anlage-ve` 0.2500 / 0.5263 / 0.9000; `buergergeld-anlage-sv` 0.2632 / 0.4737 / 0.8889 |
| BAföG | `bafoeg-formblatt-7` 0.0361 / 0.2632 / 0.2000; `bafoeg-formblatt-1` 0.1064 / 0.2857 / 0.5435; `bafoeg-formblatt-5` 0.1429 / 0.2308 / 1.0000 |
| Rente | `rente-v0100-kontenklaerung` 0.0577 / 0.8162 / 0.2342; `rente-r0100-versichertenrente` 0.1010 / 0.6225 / 0.2511; `rente-r0110-umwandlungsantrag` 0.1105 / 0.6485 / 0.2474 |
| Justiz | `justiz-mahnbescheid-nur` 0.0208 / 0.2115 / 0.4545; `justiz-vollstreckungsauftrag-gv` 0.1657 / 0.5497 / 0.4143; `justiz-durchsuchungsanordnung` 0.1875 / 0.6000 / 0.3182 |

### 6.3 Family ranking

- **Strongest detection F1:** Wohngeld 0.7343, then Bürgergeld 0.7282, Justiz
  0.6744, Rente 0.6646, BAföG 0.4091.
- **Strongest fully-correct E2E:** Bürgergeld 0.4211, Wohngeld 0.4080, Justiz
  0.2449, BAföG 0.1946, Rente 0.0980.
- **Weakest detection family:** BAföG, because 571/822 fields are not proposed.
- **Weakest end-to-end and label family:** Rente, because 403/535 verifiable
  labels are wrong despite 0.9210 detection precision.
- **Weakest type family:** Justiz 0.8403.

## 7. Verification evidence

`verification.json` lists every per-form check. Summary:

| Check | Result |
|---|---|
| Extractor contract (`validate_document`) | 38/38 |
| Manifest/source-binding/corpus-manifest PDF SHA-256 | 38/38 |
| Host-local PDF SHA-256 and size | 38/38 |
| GT JSON SHA-256 against coverage and metrics summary | 38/38 |
| Family, split, path and page count consistency | 38/38 |
| Coordinate space `page-display-points-top-left`, rotation 0 on every page | 38/38 |
| Recomputed field/widget/type/label/verification counts | 38/38 |
| Metric-file metadata and matching consistency | 38/38 |
| GT manifest SHA-256 `3de3bbca...5d124f` | matches coverage |
| Corpus manifest SHA-256 `b088f9db...6a89f5` | matches coverage |
| Totals 38 forms / 212 pages / 5,349 fields / 5,370 widgets | reconciled |
| Excluded widgets | 3 pushbutton, 8 hidden, 10 calculation-helper; all 10 calculation widgets carry the Print flag |
| Signature GT fields | 2 disclosed in `justiz-pkh-erklaerung`; 0 same-type matches possible; sensitivity in `manifest.json` |

Independent corroboration: the frozen optimizer baseline
`main-3f87ecd-retained-crossform-evidence` (branch `fex-de-xform-opt`, commit
`172a402`) matches this artifact on 684 per-form values (GT fields,
predictions, matches, TP/FP/FN, detection F1, label numerators/denominators,
type accuracy and fully-correct counts) with **0 mismatches**.

**Missing 39th form — `justiz-insolvenzantrag`.** Corpus entry SHA-256
`4170909a...b7530ed`, 32 pages, 777,588 bytes, `acroForm.present = false`.
Direct re-extraction was run on the host PDF: 32 pages, **0 fields, 0 widgets,
0 excluded widgets**, result `empty-field-set`. The extractor's print-only
fallback emits printed tick-box squares only and found none; it does not emit
text or writing-line GT. The form is therefore not scored. The validation run
still produced 1,416 predictions on it; those are unscored.

## 8. Splits, holdout status and proposal

**Development and validation were both inspected and scored.** Validation is
observed and is not a pristine holdout. There is **no independent holdout** for
the five target families in this benchmark.

### 8.1 The existing corpus holdout is not pristine

The corpus holdout split has 17 forms in five families (Ausländer, Elterngeld,
Kindergeld, Meldewesen, Sozialhilfe). It does **not** have "no field GT". Two
forms already have prior extractor-1.2.0 field GT:

| Holdout form | Prior GT fields | GT SHA-256 | Source PDF SHA-256 |
|---|---:|---|---|
| `auslaender-aa-nationales-visum` | 154 | `50a6f250d63495413ed1f087730e4b4eabed1ff5714fc38065c14c3dc4a8fa26` | `238db97a5dd507ed3ae454aac5ee58223b0aeec2fa31714ab4d1c9315031565c` |
| `kindergeld-kg1-antrag` | 92 | `e5711c9b7f97ec1ebcc9750f6295d6a581e1f18271b545832a3a00da0fd0a60a` | `53651bbe336039b6ca3852f1fa7288b4841349afd1978a4b91469fea15eaac43` |

The prior artifact is
`specs/001-scanned-form-workflow/reports/artifacts/2026-12-04-fex-de-gt`; the
audit is `crossform-gt-2026-12-07/existing-gt-audit.json`.

**Audit.** `reports/recognition-optimizer/FEX-DE-GT-AUDIT.md` says the two
holdout forms were sealed and that "No holdout data was used." That blanket
claim is not supported: `reports/recognition-optimizer/FEX-DE-GEOMETRY.md`
reports P/R/F1 for `auslaender-aa-nationales-visum` and
`kindergeld-kg1-antrag` as part of a six-form cross-form suite, and
`tools/research/recognition_optimizer/recognition_optimizer/geometry/suite.py`
lists both forms in that suite. The prior GT was therefore extracted and
scored in research. No evidence shows that it changed product extractor, label
or recognition rules: the geometry report scopes itself to a Python/OpenCV
research prototype with "No product Dart edit in this slice" and says its rules
ran unchanged on six forms. A pristine holdout still cannot be claimed for
these two forms. They are **excluded** from the proposal below.

The other 15 holdout forms have no prior GT in the audit. They were not
inspected for this benchmark and remain the candidate pool.

### 8.2 Proposed holdout

**Primary: hold out the whole Meldewesen family.** Two forms, 4 pages, 301
AcroForm fields, with no prior GT and no GT or recognition-report use beyond
corpus metadata:

| Form | Pages | AcroForm fields | Source PDF SHA-256 |
|---|---:|---:|---|
| `meldewesen-berlin-anmeldung` | 1 | 53 | `a67b61d47f2451591793e2b8d4a851ead5882200c1e9fc20ebbee56c72370b85` |
| `meldewesen-hamburg-anmeldung` | 3 | 248 | `1b726d4fb38687c9a8a5ed4c4da9453d6ec744fac3c12b6cee4141503288698c` |

The two forms are independent municipal templates (Berlin and Hamburg). The
whole family is unscored, so there is no near-duplicate edition split. Rules:
extract GT with extractor 1.2.0 only after this benchmark and all rules are
frozen; construct GT from primary document evidence without product
predictions or labels; keep the family out of tuning; score once.

**Secondary: add five additional official forms or editions**, one per target
family, whose source SHA-256 and edition date are not in the corpus. Verify
availability first. If no distinct edition exists, do not substitute a
re-download, page-range variant or minor typo edition. Candidate families are
BAföG Formblatt 1, Bürgergeld Hauptantrag, a Wohngeld Land edition not in the
corpus, Rente R0100 and Justiz Beratungshilfe. No specific later edition is
asserted.

**Do not tune on holdout.** Inspect and score the proposed set only after the
benchmark and all rules are frozen; report one final result.

## 9. Native digital-PDF fields: production gap and counterfactual

The production editor builds pages with
`analysis.DocumentAnalysisPage.fromGeometry(...)` in
`apps/feldexa_app/lib/features/editor/editor_screen.dart`. That factory creates
a page without `nativePdfFields`; the field's own documentation says:
*"Production currently supplies none; the door is open for an importer that has
the metadata."* The detector already supports the path:
`FormFieldDetector.detect` appends native rectangles that do not overlap an
accepted mask candidate at IoU >= 0.5, never replaces a mask candidate, and
never applies the printed-graphic filter to a native field. The production
pipeline therefore leaves a document-bound digital-PDF evidence path unused.

`native-fields-probe.json` measures a counterfactual. Native rectangles were
extracted from the host-local PDFs with qpdf AcroForm metadata, using the same
paper-field exclusions as GT. No text layer and no committed GT geometry or
label was used to build them. Native-only, mask-only and merged predictions
were scored with the pinned Python reference of the official metric tool; that
reference reproduced all 38 official mask-only metric files with **0
mismatches**. Native type is the detector's own heuristic: checkbox when
`4 <= shortSide`, `longSide <= 20` and `longSide/shortSide <= 1.35`, otherwise
text. Merged adds every native rectangle with IoU < 0.5 against every mask
prediction. Native additions carry no label claim. The document-bound
extraction produced 5,349 native widgets and 21 exclusions, exactly the GT
field set.

| Family | Mask P | Mask R | Mask F1 | Merged P | Merged R | Merged F1 | Delta F1 | Mask label acc. | Merged label acc. | Mask fully correct | Merged fully correct |
|---|---:|---:|---:|---:|---:|---:|---:|---|---|---|---|
| wohngeld | 0.7561 | 0.7138 | 0.7343 | 0.8096 | 0.9790 | 0.8863 | +0.1519 | 656/975 = 0.6728 | 656/1325 = 0.4951 | 583/1429 = 0.4080 | 583/1429 = 0.4080 |
| buergergeld | 0.8023 | 0.6667 | 0.7282 | 0.8573 | 0.9870 | 0.9176 | +0.1894 | 601/809 = 0.7429 | 601/1203 = 0.4996 | 518/1230 = 0.4211 | 518/1230 = 0.4211 |
| bafoeg | 0.6198 | 0.3054 | 0.4091 | 0.8411 | 0.9915 | 0.9101 | +0.5010 | 160/251 = 0.6375 | 160/764 = 0.2094 | 160/822 = 0.1946 | 160/822 = 0.1946 |
| rente | 0.9210 | 0.5199 | 0.6646 | 0.9559 | 0.9670 | 0.9614 | +0.2968 | 132/536 = 0.2463 | 132/997 = 0.1324 | 101/1031 = 0.0980 | 101/1031 = 0.0980 |
| justiz | 0.7275 | 0.6284 | 0.6744 | 0.8050 | 0.9713 | 0.8803 | +0.2060 | 248/509 = 0.4872 | 248/775 = 0.3200 | 205/837 = 0.2449 | 205/837 = 0.2449 |
| **All 38** | **0.7726** | **0.5895** | **0.6687** | **0.8495** | **0.9792** | **0.9098** | **+0.2411** | **1797/3080 = 0.5834** | **1797/5064 = 0.3549** | **1567/5349 = 0.2930** | **1567/5349 = 0.2930** |

Interpretation:

- **Native-only is a geometry ceiling, not a recognition result.** All accepted
  document widgets match GT at IoU 1.0, so native-only detection is P/R/F1 =
  1.0 by construction. Native-only same-type F1 is 0.9035 because the heuristic
  types every non-square rectangle as text; label metrics are 0 because this
  probe attaches no labels.
- **Merged native+mask is a general detection win in every family.** Detection
  F1 rises from 0.6687 to 0.9098 overall (+0.2411), with per-family gains from
  +0.1519 (Wohngeld) to +0.5010 (BAföG). Recall rises from 0.5895 to 0.9792
  and precision from 0.7726 to 0.8495. This is document-bound structure, not a
  form-specific rule.
- **Type accuracy drops, same-type F1 still rises.** Merged type accuracy is
  4429/5238 = 0.8456 versus 0.8877 for mask-only, because the native type
  heuristic cannot express `multiline`. Same-type detection F1 still rises
  from 0.5936 to 0.7693 because the recall gain dominates.
- **Labels are the unresolved part.** Merged label accuracy falls to
  1797/5064 = 0.3549 and label coverage to 2931/5238 = 0.5596 because the
  native additions have no claim; E2E label recall and fully-correct remain
  0.3360 and 0.2930. These are **lower bounds**. In the real pipeline the
  typing/assembly pass would attach OCR labels to native candidates, so a
  controlled run is required to measure the label effect.
- **Current production does not realize the detection win.** The actionable
  general change is a document-bound native-field importer that passes
  AcroForm rectangles in `DocumentAnalysisPage.nativePdfFields`, followed by a
  controlled multi-family run to measure labels. It must not use GT or the PDF
  text layer as recognition input. No form-specific rule is needed.

Reproduction:
`reports/fex-de/crossform-benchmark-2026-12-07/harness/native_fields_probe.py`
and the raw probe JSON `native-fields-probe.json`.

## 10. Provenance and limitations

1. **Prediction commit vs baseline.** The scored corpus was produced at
   `f0685e8` (development, explicit recall=1, equivalent to `3a8b4a0` default)
   and `3a8b4a0` (validation). Baseline `3f87ecd` adds OCR label hygiene in
   `packages/feldexa_recognition/lib/src/label_observation.dart` only.
   Detection and matching are unaffected; label accuracy may improve on a
   fresh `3f87ecd` run. The fresh `run-20261207-crossform-main-3f87ecd` run
   failed before writing any form records: the integration build finished, but
   Flutter could not connect to the VM Service (`Connecting to the VM Service
   timed out`). It is not used. Re-score when a fresh `3f87ecd` run completes
   and report label deltas separately.
2. **PDFs are host-local and not committed.** Source-edition verification used
   SHA-256 and size on the host corpus for all 38 forms and for the missing
   form. The committed artifact carries geometry, labels and hashes only.
3. **Rectangles are conservative.** A product rectangle can include the printed
   label while GT is the widget or writing box, lowering IoU. Detection rates
   are therefore conservative.
4. **Ambiguous labels depress normalized accuracy.** 1,703 of 5,174 assigned GT
   labels are marked ambiguous; they are independent and verified against
   primary evidence but remain hard normalized targets.
5. **Small denominators.** Forms with 19-27 GT fields show high rate variance.
   Per-form denominators are always printed.
6. **The native-field probe is a counterfactual.** It supplies document-bound
   AcroForm rectangles and scores them offline; it does not run the production
   typing/assembly pass on native candidates. Its native-only labels are zero by
   construction and its merged label metrics are lower bounds. The detection
   gain is structural and general; the label effect needs a controlled run.
7. **Rights.** Every corpus form is `license: not-stated`, clearance
   `pending-owner-confirmation`; the recorded basis is *amtliches Werk, § 5
   UrhG* as an assessment, not legal advice.
8. **No holdout score.** No final-evaluation claim is made.
9. **Holdout integrity.** Two corpus holdout forms have prior extractor-1.2.0
   GT and were scored in the geometry research suite; they are excluded from
   the proposal. The proposed Meldewesen family has no prior GT in the audited
   reports, but the broader 17-form corpus split is not pristine.

## 11. Reproduction and changes

```sh
python3 reports/fex-de/crossform-benchmark-2026-12-07/harness/consolidate_benchmark.py

FEX_DE_CORPUS_DIR=/path/to/corpus/fex-de \
python3 reports/fex-de/crossform-benchmark-2026-12-07/harness/consolidate_benchmark.py \
  --check-host-pdfs --check-missing-pdf

dart run tools/metrics/field_metrics.dart \
  --run <run>/forms/<id>.json --gt <converted-field-gt-v1>.json \
  --output reports/fex-de/crossform-gt-2026-12-07/metrics/<id>.metrics.json

FEX_DE_CORPUS_DIR=/path/to/corpus/fex-de \
python3 reports/fex-de/crossform-benchmark-2026-12-07/harness/native_fields_probe.py
```

Only `reports/fex-de/crossform-benchmark-2026-12-07/**` is added. No product
code, scorer, threshold, GT document, corpus manifest or prediction is changed.
