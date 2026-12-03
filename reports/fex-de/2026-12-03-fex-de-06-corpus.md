# FEX-DE-06: Amtlicher Referenzkorpus (Pilot 50)

- Task: FEX-DE-06 (issue #446), umbrella #440
- Date: 2026-12-03
- Worktree: `fex-de-06-corpus`, branch `fex-de-06-corpus`
- Base commit: `11aa5e0efcdc36ec721a760cd1191451a3b1904a` (T02 merged, PR #449)
- Corpus: host-local under `run-tscn02hu/corpus/fex-de` (not committed)
- Manifest: `tools/corpus/fex-de/manifest.json` (schema 1.0.0 at the FEX-DE-06
  freeze; re-frozen as schema 1.1.0 by the FEX-DE-06H hardening follow-up)
- Provider disclosure: `SAME_PROVIDER` — deepseek/deepseek-flash
- Report location: this report is committed at
  `reports/fex-de/2026-12-03-fex-de-06-corpus.md`. `reports/fex-de/` is the
  repository convention for FEX-DE run reports; host-local PDFs and run
  artifacts remain outside the repository.

## Result

**PASS — 57 verified official blank forms from 11 families (10 in issue sense), 327 pages.**
All 57 host-local PDFs were re-hashed, re-measured and re-classified independently of the
scout inventory. The frozen manifest contains provenance, terms, SHA-256, page geometry,
AcroForm summary and split membership only. It contains **no ground-truth coordinates**
and **no personal data**, and no PDF is committed.

| Check | Result |
|---|---|
| Forms | 57 (target >= 50) |
| Families | 11 (target >= 5; Kindergeld/Elterngeld counted separately = 10 issue sense) |
| Pages | 327 |
| Bytes | 42,813,678 |
| AcroForm fields | 7,629 |
| Non-empty AcroForm values | 9, all form defaults/calculated values |
| Unique PDF SHA-256 | 57/57 (65 host PDFs including 8 excluded have 65 unique hashes) |
| Page counts verified | 57/57 by `pdfinfo` and `qpdf` |
| Manifest SHA-256 | `2cde4f388351f6300b5b4d524e9485aa1c3714c7101049933f3bc0e5e0290440` |
| Deterministic rebuild | byte-identical |
| Verifier | PASS |
| Tests | 32/32 pass |
| Repository guards | 19/19 pass |

The table records the FEX-DE-06 freeze. FEX-DE-06H later hardened the verifier,
re-froze the manifest as schema 1.1.0, and raised the corpus suite to 45 tests;
see `reports/fex-de/2026-12-03-fex-de-06h-hardening.md`.

## Method

1. Read issue #446 and umbrella #440, the scout inventory
   (`corpus-candidates.json/.md`, `corpus-pdf-sha256sums.txt`) and the host-local PDFs.
2. Indexed all 65 host-local PDFs by SHA-256. The 57 candidates map one-to-one to files;
   the 8 excluded files have distinct hashes and are not counted.
3. Recomputed every candidate SHA-256 from the exact bytes and compared it with the scout
   inventory and `corpus-pdf-sha256sums.txt`: 57/57 match. Recomputed byte sizes: 57/57 match.
4. Re-derived page counts with poppler `pdfinfo` and cross-checked them with
   `qpdf --show-npages`: 57/57 agree. `kindergeld-kg14-weiterleitung.pdf` makes qpdf exit 3
   with "input stream is complete but output may still be valid" after printing the correct
   count; the verifier accepts this warning mode only when the count is present. `pdfinfo`
   and `mutool` read the file consistently.
5. Re-extracted AcroForm fields with `qpdf --json --json-key=acroform`. Field counts,
   field-type counts and `filledWidgetValues` were re-derived. Values were normalised
   (`u:` prefix stripped; `/Off`, `u:` and empty treated as empty). Nine non-empty values
   remain in four forms; every one classifies as a documented default/calculated value
   (`calculated-zero`, `date-default`, `checkbox-default`). No `other` value exists, so no
   filled personal form is present.
6. Checked the text layer with `pdftotext` for personal-data patterns (email, IBAN, phone,
   real-looking dates). Findings were limited to official contact addresses in the München
   form and printed statutory/example dates; none is personal data. BAföG Formblatt 1
   contains an official MUSTER example table with fictional names on page 5; it is documented
   in the manifest and is not real personal data.
7. Checked independence and split integrity: ids, hashes, local paths and
   `(lineage, title, version)` tuples are unique; no candidate hash duplicates an excluded
   hash; all entries of each family and each template lineage lie in exactly one split
   (19 lineages).
8. Checked provenance for every entry: HTTPS source page and HTTPS download URL, access date
   `2026-12-03`, HTTP status 200. The entries use eleven distinct download-URL hosts, ten
   distinct source-page hosts, and twelve distinct hosts in the union.
9. Built the manifest deterministically from the verified host files and proved that a
   regeneration is byte-identical.

### Family and split table

| Family | Key | Forms | Pages | Split |
|---|---|---:|---:|---|
| Ausländer | `auslaender` | 2 | 9 | holdout |
| BAföG | `bafoeg` | 10 | 34 | development |
| Bürgergeld | `buergergeld` | 16 | 65 | development |
| Elterngeld | `elterngeld` | 1 | 23 | holdout |
| Justiz | `justiz` | 6 | 64 | validation |
| Kindergeld | `kindergeld` | 8 | 20 | holdout |
| Meldewesen | `meldewesen` | 2 | 4 | holdout |
| Rente | `rente` | 3 | 46 | validation |
| Sozialhilfe | `sozialhilfe` | 4 | 25 | holdout |
| Steuer | `steuer` | 1 | 2 | validation |
| Wohngeld | `wohngeld` | 4 | 35 | validation |
| **Total** | | **57** | **327** | |

| Split | Forms | Pages | Families |
|---|---:|---:|---|
| development | 26 | 99 | bafoeg, buergergeld |
| validation | 14 | 147 | justiz, rente, steuer, wohngeld |
| holdout | 17 | 81 | auslaender, elterngeld, kindergeld, meldewesen, sozialhilfe |

No family or template lineage crosses a split. No ground truth is derived from the holdout.

### Blank-form defaults

Only these four forms have non-empty AcroForm values; all are defaults/calculated values:

| Form | Pages | Non-empty values | Kinds |
|---|---:|---:|---|
| `justiz-durchsuchungsanordnung` | 3 | 1 | `date-default` (form date placeholder 01.01.2020, equal to default) |
| `justiz-mahnbescheid-nur` | 3 | 2 | `calculated-zero` |
| `sozialhilfe-muenchen-sgb12-teil2` | 15 | 1 | `checkbox-default` (`/Yes` equal to document default) |
| `wohngeld-bayern-verdienstbescheinigung` | 2 | 5 | `calculated-zero` |

## Manifest schema 1.0.0

`tools/corpus/fex-de/manifest.schema.json` freezes the shape. The manifest contains:

- `schemaVersion: "1.0.0"`, `corpusVersion`, `kind`, `freeze` (date, base commit, status,
  verification method, inventory),
- `storage`: `host-local`, `rootEnv: FEX_DE_CORPUS_DIR`, `pdfsInRepository: false`,
- `summary`: 57 forms, 11 families, 327 pages, split/family counts, verified counts,
  blank-form count, mission minimums met,
- `splits`: purpose, families, count and ids for development/validation/holdout,
- `entries`: per form id/family/title/publisher/source page/download URL/access date/version/
  lineage/split/local relative path/SHA-256/bytes/pages/page size/rotation/PDF version/
  AcroForm summary/blank evidence/terms/verification,
- `exclusions`: 8 non-corpus candidates with title, reason, SHA-256 and page count,
- `rightsNotice`, `limitations`, `noGroundTruth: true`, `noPersonalData: true`.

Terms for every entry: official public blank download, free of charge; no explicit
open-data licence confirmed (`license: not-stated`); § 5 UrhG classification recorded as an
assessment only; owner clearance pending. Freeze status is therefore
`frozen-pending-rights-clearance`. The PDFs stay host-local; only metadata is committed.

The verifier enforces the mission minimum of 50 forms and 5 families by default; the JSON
Schema itself is structural and accepts a smaller temporary test manifest.

## Per-entry hashes and pages

Full hashes are also independently checked by the verifier. `localPath` and provenance are
in the manifest.

| ID | Family | Pages | SHA-256 |
|---|---|---:|---|
| `auslaender-aa-nationales-visum` | auslaender | 5 | `238db97a5dd507ed3ae454aac5ee58223b0aeec2fa31714ab4d1c9315031565c` |
| `auslaender-berlin-aufenthaltstitel` | auslaender | 4 | `8d6d2a68e72c70e5013648780c91ae0855029af94b0a6549f8ed895896c75918` |
| `bafoeg-formblatt-1` | bafoeg | 8 | `db226f6a2357bb2095246a5291f9e91b67286775378bdfa0d4e0c008d3b8ffcf` |
| `bafoeg-formblatt-10` | bafoeg | 4 | `b72e9bdd96c426e79a02c4da60de742d0bfa0de041ffe2b141db4db97f9dd3f9` |
| `bafoeg-formblatt-2` | bafoeg | 2 | `e6257c4d5db19684c5d5a1b988873ae74f2856e3383313a9f14521cfa8726814` |
| `bafoeg-formblatt-3` | bafoeg | 6 | `2f15c8d2827bfa0ef84efb6d603eb3da8a6b3e9b1c19310503257344c736d4bf` |
| `bafoeg-formblatt-4` | bafoeg | 2 | `6220f2d8be768cbe561b889bc397153847a1ab14442d94cd0a55067ad858d882` |
| `bafoeg-formblatt-5` | bafoeg | 2 | `3b78c31836a41c50dbf4b006dd1f1d377d616ea70621d26b5b231d2bbba2919d` |
| `bafoeg-formblatt-6` | bafoeg | 2 | `a94fdfcb9fd30027046d7549c99bdd5603b0aa54e4bfb34e7935b54bdc4d350f` |
| `bafoeg-formblatt-7` | bafoeg | 4 | `3967b9d16da57b0758397b60bfa23c6363d62fa8d13a88b29cf7c9a3eb1c0c38` |
| `bafoeg-formblatt-8` | bafoeg | 2 | `ea8fb284da55f57d085c7455c20ccd78caa4158607095323d087195ba0c2f319` |
| `bafoeg-formblatt-9` | bafoeg | 2 | `1c39b12a1769493676efb37790ea56922c0b455c69bb5c511ceb2fe3bfe366f3` |
| `buergergeld-anlage-bb` | buergergeld | 2 | `7f113da78445bc9ef48cf5d0853c3aea474b169ae6aad436cc8f4edcdc6c4cc1` |
| `buergergeld-anlage-ek` | buergergeld | 4 | `78218d99991efbfa03f75c39560e1acbbd5d8d1e1288a1f10e56e7d379a3155d` |
| `buergergeld-anlage-hg` | buergergeld | 2 | `40f602a40f07d86d9e46a3c2e73af633d6f22e876063183efe210035d7e3fbf8` |
| `buergergeld-anlage-kdu` | buergergeld | 3 | `c451fabb6f3110d6a2640c1fd380d203d93f9b226d2f588f3bf4ab276c90ee20` |
| `buergergeld-anlage-ki` | buergergeld | 5 | `6c7f97165fca5f8461b974e9e4b52d100dc82ab5450edd2a32edc104c2772f07` |
| `buergergeld-anlage-meb` | buergergeld | 4 | `99f63a4bc79ed28634455eb012ab831c6dcb5ebf957afd585ca3d730378c3937` |
| `buergergeld-anlage-se` | buergergeld | 3 | `621c1240f1776efe43bdfa8edc3152c1c4973232733ee5a2964857480224f6db` |
| `buergergeld-anlage-sv` | buergergeld | 2 | `c24b142bf60865018067a018413dbfbc39a0a009de1a48891bb3ef57364dd7ab` |
| `buergergeld-anlage-uf` | buergergeld | 7 | `0a68d2af8621cc514ef24472821e394edf21bc1e1c9befe9fd9c9d2794cd261c` |
| `buergergeld-anlage-uh1` | buergergeld | 3 | `3bc7d4141d154fc4d3b1b3966bb2e88387c68e9198be08d89007fe16c398feb0` |
| `buergergeld-anlage-uh2` | buergergeld | 3 | `94c26600242f8f52820a7b920a6aaac2e0344f909f8c1d3a19cb12550c026b87` |
| `buergergeld-anlage-uh3` | buergergeld | 4 | `73b0d29ad99cf64da52ed917e8aead4c4827e903d202dc43736310985a1c5bab` |
| `buergergeld-anlage-ve` | buergergeld | 2 | `acd507c0efa4e563f26f79f3602c7adccaa10641f0fcf0f07124ce8648964b10` |
| `buergergeld-anlage-vm` | buergergeld | 6 | `dd0f8cebc3049d4567ccb43b48e1f0634dee949697c4c01e5a2325a261382a49` |
| `buergergeld-anlage-wep` | buergergeld | 7 | `de9e9b6249d8827888dbd6bc712cd923002978c8fa069e02c736b0f40bc203c2` |
| `buergergeld-hauptantrag` | buergergeld | 8 | `ca83914379b236b229de91f6d02a5995cc8db2e8270cbee82be5c4a414b5d99a` |
| `elterngeld-brandenburg-2025` | elterngeld | 23 | `e3735fd8516188073377c7b931dfc096e26c76ffdf385db5c68cb0c11ab0feff` |
| `justiz-beratungshilfe` | justiz | 10 | `887ac79ed78a70c84a81bfb14626519472f0f46bc7864bebdec098af27d3a798` |
| `justiz-durchsuchungsanordnung` | justiz | 3 | `55bd486d7e33294d24f5bcffc5ee0fa2ca4ab76402758d6b052d1e2fa1851f5b` |
| `justiz-insolvenzantrag` | justiz | 32 | `4170909a3ccc9e162e6cbb51eca70aa33f8be59d9f71436db606d8d64b7530ed` |
| `justiz-mahnbescheid-nur` | justiz | 3 | `e8d9bf4c51590c1204145254f00f030f8f49e13f6a833c4349984670b26515ee` |
| `justiz-pkh-erklaerung` | justiz | 9 | `685e67ba335229b3be3060fe0c41b8fb9e8307dd6c8b807e41289b7e972d57fe` |
| `justiz-vollstreckungsauftrag-gv` | justiz | 7 | `80f481580175d47f808f8ec9ad25c0cc4d81660fb4b6ea8f6035b66139899668` |
| `kindergeld-anlage-kind` | kindergeld | 4 | `baf78a8dbaa84490964772b5f37a6a9b2ff3e5c4683b9ef3d678b3d638926f6f` |
| `kindergeld-kg1-anlage-eu` | kindergeld | 2 | `217e886dc173b2215cdd3f29df1ae8bb9a648a8009007aa407fa35efd9a8c512` |
| `kindergeld-kg1-antrag` | kindergeld | 5 | `53651bbe336039b6ca3852f1fa7288b4841349afd1978a4b91469fea15eaac43` |
| `kindergeld-kg12a-pflegekind` | kindergeld | 1 | `7af64c55531c6e3ee03a8074190d68c58efd237da1921196d9e49a57476ea87f` |
| `kindergeld-kg14-weiterleitung` | kindergeld | 1 | `336f46cc1e59b72eec38d13c00b670172212f974d857288c857897d07073770b` |
| `kindergeld-kg1a-vollwaisen` | kindergeld | 5 | `fa19c6e143e266d8076986e4f3b4e81628635e19e34c66ef186e819df170d717` |
| `kindergeld-kg54-arbeitgeberbescheinigung` | kindergeld | 1 | `1ea194d3bf149fd65fb47f21bce8b81378af839fb99cd1acad5d077eaa828fe9` |
| `kindergeld-kg54a-arbeitsbescheinigung` | kindergeld | 1 | `8a695319fdd2f8f48ff8e5567b21e5c581bc7eaf9cd1f13f5058f57c2cc0c07e` |
| `meldewesen-berlin-anmeldung` | meldewesen | 1 | `a67b61d47f2451591793e2b8d4a851ead5882200c1e9fc20ebbee56c72370b85` |
| `meldewesen-hamburg-anmeldung` | meldewesen | 3 | `1b726d4fb38687c9a8a5ed4c4da9453d6ec744fac3c12b6cee4141503288698c` |
| `rente-r0100-versichertenrente` | rente | 22 | `3e5862da461db4faa2505a15931bae9ceaa89dd6f059fd1168122a342eec53cd` |
| `rente-r0110-umwandlungsantrag` | rente | 18 | `c0ace6a8d5ee75c37ff5da6aedd3b7692d13b7e0bec76eb2d66b837e21e9c6a9` |
| `rente-v0100-kontenklaerung` | rente | 6 | `dc44df1b5c26ef63912c6d7e1798ef4842984a5420fcfe8d580d2715a03086af` |
| `sozialhilfe-muenchen-anlage-unterhalt` | sozialhilfe | 3 | `fbfc5d866fc5a47403513148470bb848010fc455409b802182a66f16e3be62ba` |
| `sozialhilfe-muenchen-anlage-wohnung` | sozialhilfe | 5 | `c5745e12440438f671da94908464ff506aa9ffed7640f128f43f6d5126da1f75` |
| `sozialhilfe-muenchen-sgb12-teil1` | sozialhilfe | 2 | `2c99b1b05292ec1202b520c0d65f8cbbb6305099aeb01960882d84ee83956dd5` |
| `sozialhilfe-muenchen-sgb12-teil2` | sozialhilfe | 15 | `8e39600f5915e5d9819c629ea25fb65a6aa598f79d438c1450cbe92c6b066db3` |
| `steuer-est1a-2024` | steuer | 2 | `9c3805e8d0c6903ed64a87d444b8a6cc89c6071b490ff92d25d9382f29e2d8c6` |
| `wohngeld-bayern-mietzuschuss` | wohngeld | 8 | `35a760c0c3b4a6ab5b97e6e1a93310b01e0400c21c23af45f243e24c6970cfb2` |
| `wohngeld-bayern-verdienstbescheinigung` | wohngeld | 2 | `e3a6fa4016c9a90103f8341c92f13a025bdbf4f308b0aa484f0e67bacb10e2d1` |
| `wohngeld-berlin-lastenzuschuss` | wohngeld | 14 | `4f578e74a30974f657e1227a98b1b509c7c4897e0ad4ccf01e6a866d7477e6c8` |
| `wohngeld-berlin-mietzuschuss` | wohngeld | 11 | `ff73f6d22575079b4c6091433b52e5baebbad1f52e50f94ffe87935adfdba744` |

## Reference extractor

`tools/corpus/fex-de/extract_reference.py` extends the reference measurement without
touching the productive recognition pipeline. It emits, where available:

- PDF version, page count, page size, rotation, encryption, byte size, SHA-256;
- AcroForm widgets, field names/types/groups and empty/default classification (never raw
  field values);
- vector rectangles, stroke widths, backgrounds, horizontal thin rules/writing baselines,
  groups and vector colours from MuPDF trace;
- text-line coordinates, block counts, font sizes and text-run colours from MuPDF
  structured text (document text is discarded);
- WCAG contrast ratios for vector/text colours;
- the matching manifest entry by SHA-256 when `--manifest` is supplied.

Coordinates are page-display-space PDF points with top-left origin. The extractor tolerates
invalid bytes, control characters and unescaped XML documents inside `metatext` attributes
by parsing only known geometry tags with a tolerant HTML parser; it never emits text.

### Representative sample (one form per family)

All 11 succeeded (exit 0); counts are actual extractor output, no fabricated values.

| Form | Split | Pages | Fields | Filled | Text lines | Rects | Writing lines | Groups | BGs | Colours | ms |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `auslaender/aa-antrag-nationales-visum` | holdout | 5 | 154 | 0 | 532 | 836 | 1 | 4 | 4 | 2 | 922 |
| `bafoeg/bafoeg-formblatt-1` | development | 8 | 235 | 0 | 1313 | 371 | 142 | 1 | 0 | 5 | 1851 |
| `buergergeld/buergergeld-hauptantrag` | development | 8 | 147 | 0 | 478 | 717 | 10 | 0 | 0 | 1 | 1080 |
| `elterngeld/elterngeld-brandenburg-2025` | holdout | 23 | 537 | 0 | 2188 | 1133 | 266 | 2 | 0 | 12 | 3599 |
| `justiz/justiz-insolvenzantrag` | validation | 32 | 0 | 0 | 1511 | 316 | 2097 | 0 | 0 | 2 | 2035 |
| `kindergeld/kindergeld-kg1-antrag` | holdout | 5 | 95 | 0 | 342 | 104 | 64 | 0 | 0 | 6 | 940 |
| `meldewesen/hamburg-anmeldung-meldebehoerde` | holdout | 3 | 248 | 0 | 329 | 70 | 118 | 0 | 0 | 7 | 930 |
| `rente/rente-r0100-versichertenrente` | validation | 22 | 495 | 0 | 1449 | 245 | 296 | 0 | 0 | 2 | 1765 |
| `sozialhilfe/sozialhilfe-muenchen-sgb12-teil2` | holdout | 15 | 330 | 1 | 1270 | 40 | 288 | 0 | 0 | 2 | 1699 |
| `steuer/steuer-est1a-2024-schwaebisch-hall` | validation | 2 | 0 | 0 | 766 | 279 | 0 | 2 | 2 | 5 | 570 |
| `wohngeld/wog1-1` | validation | 11 | 434 | 0 | 2913 | 746 | 1 | 10 | 0 | 14 | 2339 |

### Full-corpus extraction robustness

The extractor was also run on all 57 entries: **57/57 succeeded**, total wall time about 50 s.
Aggregate counts:

| Metric | Total |
|---|---:|
| Pages | 327 |
| AcroForm fields | 7,629 |
| Non-empty fields (defaults) | 9 |
| Text lines | 30,708 |
| Vector rectangles | 13,927 |
| Horizontal thin rules/writing lines | 5,510 |
| Groups | 60 |
| Large-fill backgrounds | 17 |
| Colour entries (per-document unique) | 179 |

## Commands and exit codes

All commands were run from the worktree root.

| Command | Exit | Evidence |
|---|---:|---|
| `python3 tools/corpus/fex-de/build_manifest.py --candidates <scout-json> --corpus-dir <host-corpus> --output /tmp/manifest-regenerated.json --base-commit 11aa5e0efcdc36ec721a760cd1191451a3b1904a` | 0 | byte-identical to committed manifest |
| `FEX_DE_CORPUS_DIR=<host-corpus> python3 tools/corpus/fex-de/verify_manifest.py` | 0 | `PASS`, 57/57/57 |
| `python3 -m unittest tools/corpus/fex-de/test_verify_manifest.py tools/corpus/fex-de/test_extract_reference.py` | 0 | 32 tests OK |
| `python3 -m unittest discover -s tools/repo -p 'test_*.py'` | 0 | 19 repository guards OK |
| `python3 -m py_compile tools/corpus/fex-de/{fex_de_common,build_manifest,verify_manifest,extract_reference,test_verify_manifest,test_extract_reference}.py` | 0 | compile OK |
| Extraction loop over all 57 manifest `localPath` entries with `extract_reference.py --manifest ...` | 0 | 57/57 succeeded |

Verifier output:

```
PASS: FEX-DE corpus manifest fex-de-0.1-pilot-2026-12-03 (schema 1.0.0)
  forms=57 families=11 pages=327 filled-values=9
  splits=development:26 validation:14 holdout:17
  sha256/page/acroform verified=57/57/57
  freeze=frozen-pending-rights-clearance
```

The verifier rejects: schema drift, missing files, unsafe paths, hash/size/page mismatches,
AcroForm count drift, non-default filled values, duplicate ids/hashes/paths/logical forms,
family or lineage split crossings, summary/split drift, excluded-hash overlap, GT keys,
four-number coordinate arrays, personal-data keys/patterns, and PDFs committed in the
manifest directory.

## Limitations

1. **Steuer caveat:** Steuer is represented by only one municipal copy (Stadt Schwäbisch
   Hall) of the official ESt 1 A 2024. BFINV and other official PDF endpoints returned HTML
   shells/unavailable pages on 2026-12-03.
2. **Rights pending:** No explicit open-data licence was confirmed. § 5 UrhG is an
   assessment, not legal advice. Owner clearance is pending; the manifest records
   `frozen-pending-rights-clearance`. Because only metadata is committed, no PDF
   distribution is implied.
3. **MUSTER page:** BAföG Formblatt 1 contains the official page-5 MUSTER example table with
   fictional names. It is not personal data, but it is not a purely blank page.
4. **Form defaults:** Four forms carry 9 non-empty AcroForm defaults (calculated zeros, a
   date placeholder, one checkbox preselection). The verifier accepts only these classes and
   rejects any other non-empty value.
5. **qpdf warning:** Kindergeld KG14 triggers a qpdf warning/exit 3 after printing the page
   count. The verifier accepts warning mode only with a parseable count; `pdfinfo` and
   `mutool` agree.
6. **Text-layer scanning:** Personal-data scanning was pattern-based (email/IBAN/phone/date)
   plus empty/default AcroForm values and manual inspection of the BAföG MUSTER page. It is
   not a full semantic name/address review.
7. **Writing-line heuristic:** The extractor counts thin horizontal rules as writing
   lines/baselines. Table rules are included, so counts such as 2,097 for the 32-page
   Insolvenzantrag overstate dedicated writing baselines; they are honest geometric counts,
   not a semantic classification.
8. **Backgrounds:** Only large explicit vector fills are reported. Most forms have no
   explicit large fill; white paper is the implied background.
9. **Visual review:** No page-by-page visual review of all 327 pages was performed. Blank
   evidence rests on official sources, text layer and empty/default AcroForm values.
10. **Family counting:** Kindergeld and Elterngeld are separate families (11); the issue
    counts them as one family (10 in issue sense).
11. **No GT leakage:** The manifest contains no reference rectangles or coordinates. The
    extractor output is host-local measurement data and is not committed; the productive
    raster/recognition path was not modified.

## Deliverables

- `tools/corpus/fex-de/manifest.json` — frozen corpus manifest, schema 1.0.0.
- `tools/corpus/fex-de/manifest.schema.json` — schema.
- `tools/corpus/fex-de/verify_manifest.py` — independent verifier.
- `tools/corpus/fex-de/extract_reference.py` — reference extractor.
- `tools/corpus/fex-de/build_manifest.py` — deterministic authoring tool.
- `tools/corpus/fex-de/fex_de_common.py` — shared blank-value classification.
- `tools/corpus/fex-de/test_verify_manifest.py` — 24 verifier/manifest tests.
- `tools/corpus/fex-de/test_extract_reference.py` — 8 extractor tests.
- No product recognition code, no threshold change, no PDF committed, no personal data.

## Commands for independent re-run

```bash
export FEX_DE_CORPUS_DIR="<host-corpus-root>/corpus/fex-de"  # set to the local corpus root
python3 tools/corpus/fex-de/verify_manifest.py
python3 -m unittest tools/corpus/fex-de/test_verify_manifest.py tools/corpus/fex-de/test_extract_reference.py -v
python3 tools/corpus/fex-de/extract_reference.py \
  --pdf "$FEX_DE_CORPUS_DIR/wohngeld/wog1-1.pdf" \
  --output /tmp/wog1-extraction.json \
  --manifest tools/corpus/fex-de/manifest.json
```
