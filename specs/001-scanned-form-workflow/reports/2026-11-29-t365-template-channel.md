# T365 / Issue #365 — Android template channel (T115/T117 product path)

**Date**: 2026-11-29 (Europe/Berlin) · **Task**: T365 / Issue #365 ·
**Evidence class**: `NONE` (host VM/JVM) plus a targeted `EMULATOR` lane below ·
**Result**: `PASS` for the channel slice; no push, no PR, no merge, no `tasks.md`.

## Base and candidate

- **Base**: `d0093fc` (`origin/main`, merge of PR #384), fetched before the
  worktree was created; tree clean.
- **Worktree**: `run-tscn02hu/worktrees/t365-template-channel`, branch
  `xxammaxx/t365-template-channel`.
- **Candidate**: the commit containing this report and its README row. No
  push/PR/merge was performed; `tasks.md` is untouched.
- **Scope boundary**: channel specification, native dispatch, Dart client,
  host/JVM/instrumented tests. No UI, use-case, threshold, golden, export, or
  document-flow change.

## Finding (before the change)

`EncryptedStore` already implemented `createTemplate`, `saveTemplateVersion`,
and `loadTemplate`, but the channel was fail-closed:

- `StoreService.kt` routed `store.createTemplate`,
  `store.saveTemplateVersion`, and `store.loadTemplate` to
  `PlatformFailure.unsupported()` with the comment that §4 only showed `{…}`.
- `AndroidStoreClient` threw `UnsupportedOperationException` for the three
  `SecureStorePort` template methods, so the T115/T117 product path could only
  run on the simulated adapter.
- `saveTemplateVersion` committed the version object and head but never
  appended the new version pointer to `meta.fx1`. `TemplateMeta` is the
  persisted pointer list (`storage-format.md` §3.3), and the Dart
  `StoredTemplate` read model requires the loaded version to be listed there.
  Consequently every version after the first would have been unloadable even
  after opening the channel.

## Contract (§4) — exact payloads

`contracts/platform-channel.md` §4 no longer uses ellipses for the template
methods:

| Method | Request | Response (terminal `data`) |
| --- | --- | --- |
| `store.createTemplate` | `{ "title", "source": SourceFileRef, "version": TemplateVersionContent }` | `StoredMeta` read back from the committed aggregate |
| `store.saveTemplateVersion` | `{ "templateId", "version": TemplateVersionContent, "expectedHead": uuid\|null }` | `{ versionId, versionNumber, verified:true }` |
| `store.loadTemplate` | `{ "templateId", "versionId": uuid\|null }` | `{ meta: TemplateMeta, version: TemplateVersionContent, head, sourceBytes: Uint8List }` |

Rules added beside the table:

- `TemplateVersionContent` is the persisted `ver/<versionId>.fx1` plaintext
  `{ schemaVersion:1, pageSnapshot:[Page…], fieldSnapshot:[ConfirmedField…],
  fieldOrder:[uuid…] }`; `SourceFileRef`/`TemplateMeta`/`StoredMeta` are the
  existing core/port JSON models. No field was invented.
- The DTOs carry no identity. The native store generates lowercase UUIDv4
  template/version ids; `createTemplate` exposes them through the committed
  `StoredMeta`, `saveTemplateVersion` returns `versionId` and its one-based
  `versionNumber`. Client-supplied template/version ids are not accepted.
- `createTemplate.source` resolves the already staged source owned by a
  document aggregate, verifies `sha256`/`sizeBytes`, requires
  `pageSnapshot.length == source.pageCount`, and writes a fresh template-owned
  encrypted source copy (§3.3).
- Error mapping is exact and content-free: `TPL-001`/`template.invalid`
  (source absent/unreadable, empty snapshot, page-count mismatch),
  `SAVE-006`/`template.versionConflict` (expected-head mismatch; previous
  head preserved), `SAVE-003`/`template.notFound` (missing template/version),
  ordinary `SAVE-001/002/003/008`, `PLT-003`/`PLT-002` for malformed payloads
  and ids.

## Native implementation

- `StoreService.kt`: the three methods dispatch to real handlers.
  - `createTemplate` validates the title/source/version payload, resolves and
    verifies the staged source bytes through the authenticated document
    store, builds a schema-shaped `TemplateMeta` with a fresh template-owned
    source id and first version pointer, calls `EncryptedStore.createTemplate`,
    then returns the read-back `projectListing`.
  - `saveTemplateVersion` validates the version content, pre-checks template
    existence (`template.notFound`), generates the version id, maps
    `ConcurrentSaveException` to `SAVE-006`/`template.versionConflict`, and
    returns `{versionId, versionNumber, verified}`.
  - `loadTemplate` validates ids, returns `{meta, version, head, sourceBytes}`
    from the verified `LoadedAggregate`, with `template.notFound` for a missing
    template or version.
- `EncryptedStore.saveTemplateVersion` now appends the new newest-first
  pointer to `meta.fx1`, updates `latestVersion`/`updatedAt`, read-backs the
  meta, and reports `versionNumber` in `CommitReceipt`. A meta commit failure
  restores the previously verified head, so a failed save never advances it.
  `loadTemplate` makes the returned `head.revisionId`/`plaintextSha256`
  describe the requested (possibly pinned) version.
- `FeldexaPlugin` payload rules for `store.createTemplate` now declare
  `title`, `source`, `version` (revision-size capped); `saveTemplateVersion`
  caps `version` at the revision limit.

## Dart client

`AndroidStoreClient` implements the three methods against the §4 payloads:

- `createTemplate` sends the canonical `SourceFileRef` JSON and a
  `TemplateVersionContent` built from the request, uses the asynchronous
  start/result path, and validates the returned template `StoredMeta`.
- `saveTemplateVersion` derives the contiguous field order from the sorted
  snapshot (the DTO has no fieldOrder), validates the receipt and the
  `versionNumber`, then returns metadata only when `store.list` agrees with
  the committed head.
- `loadTemplate` parses `TemplateMeta`/`TemplateVersionContent`, requires the
  version to be listed, verifies the canonical content SHA-256 against
  `head.plaintextSha256`, joins `StoredTemplate`, and returns the decrypted
  `sourceBytes` in `LoadedTemplate`.
- `throwAndroidChannelError` maps `TPL-001` to the adapter-local
  `AndroidTemplateException` so the use cases surface the exact catalog code.
- `_deepValue` preserves a nested `Uint8List`; without it the binary
  `sourceBytes` member of the template response would be flattened to
  `List<Object?>` and rejected.

## Verification

| Lane | Command | Result |
| --- | --- | --- |
| Format | `dart format` on changed Dart files | 3 files, 2 changed; 0 unformatted |
| Analyze | `flutter analyze --no-pub` | 0 issues |
| Adapter host tests | `flutter test packages/feldexa_adapters_android` | 25/25 passed |
| Native JVM | `:app:testDebugUnitTest` (JDK 21, `--offline`) | 447/447 passed |
| App host tests | `flutter test apps/feldexa_app/test` | 722/722 passed |
| App aggregate invocation | `flutter test apps/feldexa_app` | 751 passed / 24 failed; all failures are `integration_test/` device-driver suites started without a driver/device, not host unit tests (the `test/` lane above is the app host result) |
| Repo guards | `python3 -m unittest discover -s tools/repo -p 'test_*.py'` | 19/19 passed |
| Instrumented | targeted template journey on the standard AVD | `NOT_RUN` — emulator instability, see below |

The native commands used `JAVA_HOME=~/.feldexa-toolchain/jdk21`; the default
JDK 27 cannot run the AGP `JdkImageTransform` (`jlink` failure). `local.properties`
with `flutter.sdk`/`sdk.dir` was created locally, untracked.

Host tests added:

- `packages/feldexa_adapters_android/test/android_store_client_test.dart`:
  `createTemplate` §4 payload pin (+7 tests total in the new template group,
  25 in the suite); `saveTemplateVersion` receipt/list agreement;
  `loadTemplate` verified join + source bytes; `TPL-001` mapping.
- `apps/.../storage/StoreServiceTest.kt`: create → list → load → save
  version → pinned/latest load; version conflict preserves head; missing
  source and page-count mismatch are `TPL-001`.
- `apps/.../FeldexaPluginTest.kt` and the instrumented minimal-payload map were
  updated to the new §4 shapes.
- `EncryptedStoreTest` uses a schema-shaped `TemplateMeta` because a version
  save now appends a pointer.

## Instrumented lane (`NOT_RUN`)

A standard AVD (`T025_Pixel7_API35_KVM_20261115`, API 35 google-apis) was bound
by name on port `5556` because a foreign session held `emulator-5580`. The
emulator reached `adb ... device` but `adb shell getprop sys.boot_completed`
never returned within 240 s; a later probe failed with `error: closed`, the
emulator process exited, and the device disappeared from `adb devices`
(`/tmp/t365-emulator.log` shows a cold boot with the missing `default_boot`
snapshot). No instrumented assertion was executed. The added journey
`realStoreTemplateChannelCommitsVersionsAndLoadsThem` (createTemplate → list →
saveTemplateVersion → latest/pinned load, including source bytes) is committed
and ready for a stable device run; it is **not** claimed as passed. Host/JVM
evidence above is the required baseline for this slice.

## Correction round (PR #385 reviews A/B)

**P1 (crash window) — recovery repair chosen.** `saveTemplateVersion` still
promotes the head before `meta.fx1`, but the store now reconciles that window:
whenever a template is opened (including `store.list` and startup recovery),
`recoverAggregate` verifies the head's version object against
`head.plaintextSha256`; if the head is not listed in `meta.versions`, it appends
a pointer (`versionNumber = latestVersion.versionNumber + 1`, clamped
`createdAt`), commits `meta.fx1` atomically and reads it back. An undecodable
meta or an unverifiable repair marks the aggregate unreadable (`SAVE-003`)
instead of returning a head the client cannot join. The null load path loads
the verified head and only requires the newest pointer to be listed, so an
SAVE-004 fallback (newest version missing/corrupt, older verified version
adopted as head, `meta.latestVersion` still naming the corrupt version) stays
loadable; the repair itself covers only an **unlisted** verified head, not a
stale `latestVersion` pointer.

**P2 — meta rollback.** `saveTemplateVersion` snapshots the raw `meta.fx1`
ciphertext before promotion; the shared `restoreRaw` helper restores **both**
the head and the meta bytes on any meta-commit failure, including a
`PROMOTE_FSYNC`/directory-fsync failure after the rename. The fault test fails
the third promote (meta) and asserts both files are byte-identical to their
pre-save bytes.

**P2 — pinned-load listing.** `loadTemplate` decodes `TemplateMeta` first: a
requested `versionId` must be listed in `meta.versions`; the `null` path
resolves `meta.latestVersion` and additionally requires it to equal the
verified head. An unlisted but decryptable version object now fails as
`CorruptDataException` → `SAVE-003`/`template.notFound` before the Dart client
can see a `FormatException`.

**P2 — instrumented Int/Long.** The device journey compares
`CanonicalJson.encode(version)` against the returned map and pins
`meta.versions[0]/[1]`, `latestVersion`, and the head hash. The test is
runnable; the device lane remains `NOT_RUN`.

**P3 — invariants and clock.** The JVM test pins the two-version pointer order,
descending `versionNumber`, `latestVersion == versions[0]`, both head hashes,
and an unlisted-version load failure. Pointer timestamps are clamped to the
previous newest pointer, so a backwards wall-clock step cannot violate the
newest-first meta invariant. A dedicated SAVE-004 test corrupts the newest
`ver/<id>.fx1`, observes the fallback to v1, and asserts that
`loadTemplate(templateId)` returns v1 with the correct head hash while
`meta.latestVersion` still names the corrupt v2 and `store.list` stays
readable.

Correction-round lanes: Format 0, Analyze 0, adapters 25/25, JVM 447/447
(including the new crash-window, rollback, listing, pointer, clock, and
SAVE-004 fallback tests), app host 722/722, repo guards 19/19, instrumented
`NOT_RUN`.
`compileDebugAndroidTestKotlin` succeeds, so the device journey is
compilable; it remains unexecuted until a stable AVD exists.

## Residual risks / notes

- The source-resolution step scans committed document metadata and decrypts
  the matching source through the authenticated path before hashing it; the
  explicit "save as template" action is the only caller, and the source is
  bounded by the existing 80 MiB cap.
- `loadTemplate` returns the decrypted source because the port's
  `LoadedTemplate` requires it; `createTemplate`/`saveTemplateVersion` never
  return source bytes.
- Version retention is unchanged: template versions are never pruned by a
  normal save (FR-103).
