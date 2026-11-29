# T117 follow-ups — useTemplate source staging and fallback version display

**Date**: 2026-11-28 (Europe/Berlin) · **Task**: T117 follow-ups from the
PR #385 reviews · **Evidence class**: `NONE` (host VM tests + repo guards) ·
**Result**: `PASS` for the two host-proven follow-ups; no push, no PR, no
merge, no `tasks.md` change.

## Base and candidate

- **Base**: `1063b97` (`origin/main`, merge of PR #386), fetched before the
  worktree was created; tree clean.
- **Worktree**: `run-tscn02hu/worktrees/t117-use-template-staging`, branch
  `xxammaxx/t117-use-template-staging`.
- **Candidate**: the commit containing this report and its README row. No
  push/PR/merge was performed.
- **Scope boundary**: the T117 use case and its app composition, the narrow
  source-staging capability in ports, the Android and simulated adapters, and
  host tests. No native Kotlin change, no schema, threshold, golden, or
  `tasks.md` change.

## Finding (before the change)

The Android template channel from PR #385 made `loadTemplate` return the
verified head plus its decrypted `sourceBytes`, and `createDocument` already
consumes an aggregate-staged source (`store.stageSource` →
`createDocumentFromStagedSource`). But the product path had two gaps:

1. `useTemplate` passed `source: loaded.template.meta.source` to
   `createDocument` while nothing staged the loaded template's bytes under the
   new document id. On Android the single `createDocument` call would therefore
   fail with `SAVE-003` (`createDocumentFromStagedSource` finds no staged
   source), so the FR-059 flow could not complete on the real store. The
   simulated store masked this because it creates its own aggregate-owned
   copy inside `createDocument`.
2. The start screen passed `meta.latestVersion.versionNumber` to the
   use-template sheet. After an SAVE-004 fallback the newest pointer may name
   the corrupt version while the verified head — and therefore the version the
   derived document pins — is an older listed version. The sheet would show the
   wrong number even though the T117 use case pinned the loaded head.

## Change

### Narrow `SourceStagingPort` (ports)

`packages/feldexa_ports/lib/src/ports/source_staging_port.dart` declares the
deliberately narrow capability:

```dart
Future<void> stageSource({
  required String documentId,
  required String sourceId,
  required Uint8List bytes,
  required String sha256,
});
```

It is **not** part of `SecureStorePort`: staging is the import workflow's
picker/preflight concern. The port contract requires a verified read-back
receipt (same ids, plaintext SHA-256, and size) before it returns.

### Android client

`AndroidStoreClient` now implements `SourceStagingPort` (its existing
`store.stageSource` bridge was already the correct shape). The receipt check
also requires `sizeBytes == bytes.length`; a receipt that does not prove the
staged object throws `FormatException`, so no document can be created from it.

### Simulated adapter

`SimulatedSecureStoreAdapter` implements the same capability. The simulated
backend has no per-aggregate source directory — `createDocument` creates the
aggregate-owned copy itself — so the capability verifies the source's
plaintext via the existing hash-checked staged read-back and fails closed with
`CorruptDataException` (`SAVE-003`) before any document exists. This keeps both
adapters on one use-case path without aliasing the template's source into the
new document.

### Use case

`useTemplate` takes an optional `SourceStagingPort? sourceStaging`. After
building the first revision, and **before** its single `createDocument` call,
it stages exactly once with:

- `documentId` = the new document id,
- `sourceId` = the loaded source reference's id,
- `bytes` = `LoadedTemplate.sourceBytes`,
- `sha256` = the loaded source reference's SHA-256.

The existing `try`/`catch` mapping is unchanged: a `FeldexaException` surfaces
its exact catalog code, any other failure maps to `SAVE-003`, and
`createDocument` is not called. Without the capability the previous behavior is
kept (the simulated store still stages its own copy inside `createDocument`;
an Android composition always supplies the capability).

### App composition and display

`start_screen.dart` detects the capability on the composed store
(`store is SourceStagingPort`) and passes it to `useTemplate`. The sheet now
receives `loaded.template.version.versionNumber` — the loaded/pinned version —
instead of `meta.latestVersion.versionNumber`.

## Tests added

| Lane | Test | Proves |
| --- | --- | --- |
| Application (host) | `template_versions_test.dart` — staging-then-create | One staging call with the new document id and the loaded template's source id/SHA/bytes precedes exactly one `createDocument`; the derived document pins the loaded version |
| Application (host) | `template_versions_test.dart` — no capability | A store without `SourceStagingPort` keeps the single-create behavior |
| Application (host) | `template_versions_test.dart` — failed staging | A thrown staging failure maps to `SAVE-003`, records no create call, and creates no document |
| App host | `use_template_staging_test.dart` — Android channel | A fake `de.feldexa/platform` channel receives `store.loadTemplate` → `store.stageSource`(`documentId` = new doc, source id/SHA/bytes from the loaded version) → `store.createDocument` in order; the create payload references the same source |
| App host | `use_template_staging_test.dart` — SAVE-004 display | A template whose `meta.latestVersion` names version 2 while the verified head is version 1 shows `Version 1`, never `Version 2` |
| Android adapters (host) | `android_store_client_test.dart` | `AndroidStoreClient` is a `SourceStagingPort`; a receipt with the wrong `sizeBytes` is rejected |
| Simulated adapters (host) | `simulated_store_test.dart` | The capability verifies the staged source and fails closed (`SAVE-003`) on a damaged read-back |

## Verification

| Lane | Command | Result |
| --- | --- | --- |
| Format | `dart format --output=none --set-exit-if-changed` on the 10 changed Dart files | 10 files, 0 changed |
| Analyze | `flutter analyze --no-pub` | 0 issues |
| Focused use case | `flutter test packages/feldexa_application/test/template_versions_test.dart` | 10/10 passed |
| Application suite | `flutter test packages/feldexa_application` | 230/230 passed |
| Ports (host) | `flutter test packages/feldexa_ports` | 138/138 passed (re-measured in the 2026-11-29 P3 round; the PR body reported this lane, this table had omitted it) |
| Android adapters | `flutter test packages/feldexa_adapters_android` | 26/26 passed |
| Simulated adapters | `flutter test packages/feldexa_adapters_simulated` | 115 passed, 6 skipped (documented pre-existing skips) |
| App host | `flutter test apps/feldexa_app/test` | 724/724 passed |
| Repo guards | `python3 -m unittest discover -s tools/repo -p 'test_*.py'` | 19/19 passed |
| Instrumented | targeted Android template/use journey | `NOT_RUN` — emulator instability (same blocker as PR #385) |

## Instrumented lane (`NOT_RUN`)

No emulator run was attempted for this slice: the standard AVD remained
unstable in PR #385 (boot never completed; the device disappeared from
`adb devices`). The change is host-proven at the channel boundary with a fake
`de.feldexa/platform` channel that orders `stageSource` before
`createDocument`; the native `stageSource`/`createDocumentFromStagedSource`
implementation is unchanged and is covered by PR #385's JVM store tests. The
instrumented lane was `NOT_RUN` in PR #385 and is not claimed here. The product
journey on a stable device is still required for Android runtime acceptance and
remains **not claimed**.

## Residual risks / notes

- The simulated adapter's capability proves the receipt but does not create a
  second physical copy under `documentId`; its `createDocument` already stages
  the aggregate-owned copy. This is intentional and documented in the adapter.
- The Android fake-channel test pins the client-side ordering and payload; the
  native aggregate ownership is covered by PR #385's JVM store tests and is
  unchanged here. The instrumented lane remains `NOT_RUN` (no device evidence
  is claimed for T117).
- No template, document, or port schema changed; the appended `SourceStagingPort`
  is additive and optional.
