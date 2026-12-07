# Cross-form frozen baseline (main 3f87ecd retained evidence)

| Property | Value |
|---|---|
| GT artifact | `crossform-gt-2026-12-07` |
| GT manifest SHA-256 | `3de3bbca4667ec179e5db37277fa141750e83fd218a2339d4d903cd0685d124f` |
| Extractor | 1.2.0 |
| GT forms / fields | 38 / 5349 |
| Fingerprint | `6bbe8afacc68103a7e2104214a9734e8923d37fa8c10b2469db986b1b734d67f` |
| Predictions fingerprint | `e34d049e8c61be2b158a45abcc6209592d047b4849ecd01af6d65141f095d276` |

Metric semantics: `tools/metrics/field_metrics.dart` (IoU >= 0.5, official label normalizer). Fractions are exact; displayed rates use four decimals.

## Families

| Family | Forms | Fields | Pred. | Matched | P | R | F1 | Same P | Same R | Same F1 | Label acc. | Label cov. | E2E recall |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| bafoeg | 10 | 822 | 405 | 251 | 0.6198 | 0.3054 | 0.4091 | 0.6148 | 0.3029 | 0.4059 | 0.6375 | 0.9841 | 0.1946 |
| buergergeld | 16 | 1230 | 1022 | 820 | 0.8023 | 0.6667 | 0.7282 | 0.6986 | 0.5805 | 0.6341 | 0.7429 | 0.9183 | 0.4886 |
| justiz | 5 | 837 | 723 | 526 | 0.7275 | 0.6284 | 0.6744 | 0.6113 | 0.5281 | 0.5667 | 0.4872 | 0.9163 | 0.2963 |
| rente | 3 | 1031 | 582 | 536 | 0.9210 | 0.5199 | 0.6646 | 0.8454 | 0.4772 | 0.6100 | 0.2463 | 0.9981 | 0.1280 |
| wohngeld | 4 | 1429 | 1349 | 1020 | 0.7561 | 0.7138 | 0.7343 | 0.6686 | 0.6312 | 0.6494 | 0.6728 | 0.8961 | 0.4591 |
| **All** | 38 | 5349 | 4081 | 3153 | 0.7726 | 0.5895 | 0.6687 | 0.6859 | 0.5233 | 0.5936 | 0.5834 | 0.9296 | 0.3360 |

## Type accuracy and fully-correct fields

| Family | Fields | Type acc. | Fully correct | Detection recall |
|---|---:|---:|---|---:|
| bafoeg | 822 | 0.9920 | 160/822 = 0.1946 | 0.3054 |
| buergergeld | 1230 | 0.8707 | 518/1230 = 0.4211 | 0.6667 |
| justiz | 837 | 0.8403 | 205/837 = 0.2449 | 0.6284 |
| rente | 1031 | 0.9179 | 101/1031 = 0.0980 | 0.5199 |
| wohngeld | 1429 | 0.8843 | 583/1429 = 0.4080 | 0.7138 |
| **All** | 5349 | 0.8877 | 1567/5349 = 0.2930 | 0.5895 |

## Macro averages

| Metric | Over forms | Over families |
|---|---:|---:|
| detectionTypeAgnosticPrecision | 0.7160 (38) | 0.7653 (5) |
| detectionTypeAgnosticRecall | 0.5914 (38) | 0.5668 (5) |
| detectionTypeAgnosticF1 | 0.6267 (38) | 0.6421 (5) |
| detectionSameTypePrecision | 0.6276 (38) | 0.6878 (5) |
| detectionSameTypeRecall | 0.5064 (38) | 0.5040 (5) |
| detectionSameTypeF1 | 0.5413 (38) | 0.5732 (5) |
| labelAccuracy | 0.6453 (38) | 0.5573 (5) |
| labelCoverage | 0.9420 (38) | 0.9426 (5) |
| endToEndLabelRecall | 0.3771 (38) | 0.3133 (5) |
| labelPrecision | 0.5041 (38) | 0.4542 (5) |
| labelF1 | 0.4209 (38) | 0.3675 (5) |
| exactLabelMatch | 0.6492 (38) | 0.5531 (5) |
| normalizedLabelMatch | 0.6778 (38) | 0.5908 (5) |
| typeAccuracy | 0.8699 (38) | 0.9011 (5) |
| fullyCorrectRate | 0.3144 (38) | 0.2733 (5) |
| fieldMatchRate | 0.5914 (38) | 0.5668 (5) |
| labelE2ECorrectRate | 0.3771 (38) | 0.3133 (5) |
| labelCoverageRate | 0.9420 (38) | 0.9426 (5) |
| sameTypeRate | 0.8699 (38) | 0.9011 (5) |

## Worst cases

Primary ranking metric: `fullyCorrectRate` (matched + same type + normalized-correct label, divided by all GT fields).

| Scope | Id | Value |
|---|---|---:|
| family | `rente` | 0.097963 |
| form | `justiz-mahnbescheid-nur` | 0.020833 |

| Metric | Worst family | Worst form |
|---|---|---|
| detectionTypeAgnosticPrecision | `bafoeg` (0.619753) | `justiz-mahnbescheid-nur` (0.196429) |
| detectionTypeAgnosticRecall | `bafoeg` (0.305353) | `bafoeg-formblatt-5` (0.142857) |
| detectionTypeAgnosticF1 | `bafoeg` (0.409128) | `justiz-mahnbescheid-nur` (0.211538) |
| detectionSameTypePrecision | `justiz` (0.611342) | `justiz-mahnbescheid-nur` (0.125) |
| detectionSameTypeRecall | `bafoeg` (0.30292) | `bafoeg-formblatt-5` (0.142857) |
| detectionSameTypeF1 | `bafoeg` (0.405868) | `justiz-mahnbescheid-nur` (0.134615) |
| labelAccuracy | `rente` (0.246269) | `bafoeg-formblatt-7` (0.2) |
| labelCoverage | `wohngeld` (0.896078) | `wohngeld-bayern-verdienstbescheinigung` (0.642202) |
| endToEndLabelRecall | `rente` (0.128031) | `bafoeg-formblatt-7` (0.036145) |
| labelPrecision | `rente` (0.230769) | `bafoeg-formblatt-7` (0.1) |
| labelF1 | `rente` (0.164691) | `bafoeg-formblatt-7` (0.053097) |
| exactLabelMatch | `rente` (0.22243) | `bafoeg-formblatt-7` (0.142857) |
| normalizedLabelMatch | `rente` (0.246729) | `bafoeg-formblatt-7` (0.214286) |
| typeAccuracy | `justiz` (0.840304) | `buergergeld-anlage-ve` (0.5) |
| fullyCorrectRate | `rente` (0.097963) | `justiz-mahnbescheid-nur` (0.020833) |
| fieldMatchRate | `bafoeg` (0.305353) | `bafoeg-formblatt-5` (0.142857) |
| labelE2ECorrectRate | `rente` (0.128031) | `bafoeg-formblatt-7` (0.036145) |
| labelCoverageRate | `wohngeld` (0.896078) | `wohngeld-bayern-verdienstbescheinigung` (0.642202) |
| sameTypeRate | `justiz` (0.840304) | `buergergeld-anlage-ve` (0.5) |

## Field, label and type gaps

The two labeled-gap columns are disjoint and sum to the label-accuracy gap (matched GT fields with labels minus correct normalized claims). The label-required column uses the coverage denominator and is reported separately.

| Family | Unmatched GT | False predictions | Labeled no claim | Wrong normalized claim | Labeled gap total | Label-required no claim | Wrong type |
|---|---:|---:|---:|---:|---:|---:|---:|
| bafoeg | 571 | 154 | 4 | 87 | 91 | 4 | 2 |
| buergergeld | 410 | 202 | 60 | 148 | 208 | 67 | 106 |
| justiz | 311 | 197 | 38 | 223 | 261 | 44 | 84 |
| rente | 495 | 46 | 1 | 403 | 404 | 1 | 44 |
| wohngeld | 409 | 329 | 77 | 242 | 319 | 106 | 118 |
| **All** | 2196 | 928 | 180 | 1103 | 1283 | 222 | 354 |

## Per form

| Form | Family | Split | Fields | Pred. | Matched | P | R | Label acc. | Label cov. | E2E | Type acc. | Fully correct |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| bafoeg-formblatt-1 | bafoeg | development | 235 | 87 | 46 | 0.5287 | 0.1957 | 0.5435 | 0.9783 | 0.1064 | 1.0000 | 25/235 = 0.1064 |
| bafoeg-formblatt-10 | bafoeg | development | 55 | 32 | 27 | 0.8438 | 0.4909 | 0.5926 | 1.0000 | 0.2909 | 1.0000 | 16/55 = 0.2909 |
| bafoeg-formblatt-2 | bafoeg | development | 90 | 44 | 38 | 0.8636 | 0.4222 | 0.8684 | 1.0000 | 0.3667 | 1.0000 | 33/90 = 0.3667 |
| bafoeg-formblatt-3 | bafoeg | development | 127 | 74 | 44 | 0.5946 | 0.3465 | 0.4545 | 0.9773 | 0.1575 | 1.0000 | 20/127 = 0.1575 |
| bafoeg-formblatt-4 | bafoeg | development | 50 | 25 | 13 | 0.5200 | 0.2600 | 0.9231 | 1.0000 | 0.2400 | 1.0000 | 12/50 = 0.2400 |
| bafoeg-formblatt-5 | bafoeg | development | 21 | 5 | 3 | 0.6000 | 0.1429 | 1.0000 | 1.0000 | 0.1429 | 1.0000 | 3/21 = 0.1429 |
| bafoeg-formblatt-6 | bafoeg | development | 67 | 32 | 21 | 0.6562 | 0.3134 | 0.5714 | 0.9524 | 0.1791 | 1.0000 | 12/67 = 0.1791 |
| bafoeg-formblatt-7 | bafoeg | development | 83 | 31 | 15 | 0.4839 | 0.1807 | 0.2000 | 0.9333 | 0.0361 | 0.9333 | 3/83 = 0.0361 |
| bafoeg-formblatt-8 | bafoeg | development | 51 | 41 | 26 | 0.6341 | 0.5098 | 0.8462 | 1.0000 | 0.4314 | 1.0000 | 22/51 = 0.4314 |
| bafoeg-formblatt-9 | bafoeg | development | 43 | 34 | 18 | 0.5294 | 0.4186 | 0.7778 | 1.0000 | 0.3256 | 0.9444 | 14/43 = 0.3256 |
| buergergeld-anlage-bb | buergergeld | development | 27 | 32 | 23 | 0.7188 | 0.8519 | 0.7619 | 0.8696 | 0.5926 | 0.7391 | 12/27 = 0.4444 |
| buergergeld-anlage-ek | buergergeld | development | 77 | 70 | 59 | 0.8429 | 0.7662 | 0.7966 | 0.9153 | 0.6104 | 0.9322 | 43/77 = 0.5584 |
| buergergeld-anlage-hg | buergergeld | development | 26 | 27 | 18 | 0.6667 | 0.6923 | 0.9444 | 1.0000 | 0.6538 | 0.6111 | 11/26 = 0.4231 |
| buergergeld-anlage-kdu | buergergeld | development | 80 | 83 | 74 | 0.8916 | 0.9250 | 0.8116 | 0.8378 | 0.7000 | 0.9054 | 50/80 = 0.6250 |
| buergergeld-anlage-ki | buergergeld | development | 82 | 57 | 44 | 0.7719 | 0.5366 | 0.6364 | 0.9773 | 0.3415 | 0.8636 | 24/82 = 0.2927 |
| buergergeld-anlage-meb | buergergeld | development | 41 | 51 | 35 | 0.6863 | 0.8537 | 0.9118 | 0.9714 | 0.7561 | 0.8286 | 26/41 = 0.6341 |
| buergergeld-anlage-se | buergergeld | development | 33 | 44 | 33 | 0.7500 | 1.0000 | 0.6364 | 0.8485 | 0.6364 | 0.8485 | 16/33 = 0.4848 |
| buergergeld-anlage-sv | buergergeld | development | 19 | 19 | 9 | 0.4737 | 0.4737 | 0.8889 | 1.0000 | 0.4211 | 0.5556 | 5/19 = 0.2632 |
| buergergeld-anlage-uf | buergergeld | development | 167 | 164 | 147 | 0.8963 | 0.8802 | 0.6918 | 0.8435 | 0.6048 | 0.9524 | 95/167 = 0.5689 |
| buergergeld-anlage-uh1 | buergergeld | development | 44 | 52 | 38 | 0.7308 | 0.8636 | 0.7105 | 0.8947 | 0.6136 | 0.7368 | 21/44 = 0.4773 |
| buergergeld-anlage-uh2 | buergergeld | development | 44 | 52 | 38 | 0.7308 | 0.8636 | 0.7895 | 0.8947 | 0.6818 | 0.8158 | 24/44 = 0.5455 |
| buergergeld-anlage-uh3 | buergergeld | development | 78 | 69 | 54 | 0.7826 | 0.6923 | 0.7778 | 0.9259 | 0.5385 | 0.8704 | 35/78 = 0.4487 |
| buergergeld-anlage-ve | buergergeld | development | 20 | 18 | 10 | 0.5556 | 0.5000 | 0.9000 | 1.0000 | 0.4500 | 0.5000 | 5/20 = 0.2500 |
| buergergeld-anlage-vm | buergergeld | development | 212 | 92 | 78 | 0.8478 | 0.3679 | 0.7436 | 1.0000 | 0.2736 | 0.8462 | 49/212 = 0.2311 |
| buergergeld-anlage-wep | buergergeld | development | 133 | 92 | 75 | 0.8152 | 0.5639 | 0.7027 | 0.9733 | 0.3910 | 0.9200 | 48/133 = 0.3609 |
| buergergeld-hauptantrag | buergergeld | development | 147 | 100 | 85 | 0.8500 | 0.5782 | 0.6905 | 0.9647 | 0.3946 | 0.9176 | 54/147 = 0.3673 |
| justiz-beratungshilfe | justiz | validation | 121 | 129 | 99 | 0.7674 | 0.8182 | 0.5354 | 0.9596 | 0.4380 | 0.7071 | 31/121 = 0.2562 |
| justiz-durchsuchungsanordnung | justiz | validation | 32 | 58 | 27 | 0.4655 | 0.8438 | 0.3182 | 0.9630 | 0.2188 | 0.9630 | 6/32 = 0.1875 |
| justiz-mahnbescheid-nur | justiz | validation | 48 | 56 | 11 | 0.1964 | 0.2292 | 0.4545 | 0.9091 | 0.1042 | 0.6364 | 1/48 = 0.0208 |
| justiz-pkh-erklaerung | justiz | validation | 286 | 277 | 237 | 0.8556 | 0.8287 | 0.5274 | 0.9325 | 0.4371 | 0.8017 | 109/286 = 0.3811 |
| justiz-vollstreckungsauftrag-gv | justiz | validation | 350 | 203 | 152 | 0.7488 | 0.4343 | 0.4143 | 0.8553 | 0.1657 | 0.9803 | 58/350 = 0.1657 |
| rente-r0100-versichertenrente | rente | validation | 495 | 260 | 235 | 0.9038 | 0.4747 | 0.2511 | 0.9957 | 0.1192 | 0.9574 | 50/495 = 0.1010 |
| rente-r0110-umwandlungsantrag | rente | validation | 380 | 206 | 190 | 0.9223 | 0.5000 | 0.2474 | 1.0000 | 0.1237 | 0.9684 | 42/380 = 0.1105 |
| rente-v0100-kontenklaerung | rente | validation | 156 | 116 | 111 | 0.9569 | 0.7115 | 0.2342 | 1.0000 | 0.1667 | 0.7477 | 9/156 = 0.0577 |
| wohngeld-bayern-mietzuschuss | wohngeld | validation | 385 | 367 | 295 | 0.8038 | 0.7662 | 0.6597 | 0.9627 | 0.4935 | 0.6881 | 133/385 = 0.3455 |
| wohngeld-bayern-verdienstbescheinigung | wohngeld | validation | 133 | 123 | 109 | 0.8862 | 0.8195 | 0.2209 | 0.6422 | 0.1429 | 0.9541 | 15/133 = 0.1128 |
| wohngeld-berlin-lastenzuschuss | wohngeld | validation | 477 | 422 | 304 | 0.7204 | 0.6373 | 0.7517 | 0.8980 | 0.4570 | 0.9638 | 213/477 = 0.4465 |
| wohngeld-berlin-mietzuschuss | wohngeld | validation | 434 | 437 | 312 | 0.7140 | 0.7189 | 0.7363 | 0.9199 | 0.5276 | 0.9679 | 222/434 = 0.5115 |

## Prediction sources

| Source | Forms | Head | Evidence class |
|---|---:|---|---|
| run-20261206-crossform-fix-on | 26 | `f0685e86243eff8064139372026555756ff75010` | EMULATOR |
| run-20261207-crossform-gt-validation | 13 | `3a8b4a08ada8102b3bf31be19bba4f3d1748f00d` | EMULATOR |
