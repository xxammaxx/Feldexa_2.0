# Contract: Flutter ↔ Android Platform Channel

**Feature**: `001-scanned-form-workflow` | **Dart side**: `packages/feldexa_adapters_android` | **Kotlin side**: `apps/feldexa_app/android/app/src/main/kotlin/de/feldexa/app/`

The platform channel is the only boundary between shared Dart and Android production code. It is deliberately small, typed, validated, and free of document content in errors/logs. The Kotlin side implements capabilities; it must not contain UI, form logic, geometry decisions, layout, or field detection.

---

## 1. Channels

| Channel | Type | Purpose |
| --- | --- | --- |
| `de.feldexa/platform` | `MethodChannel` | asynchronous start requests, synchronous request/response capabilities, and cancellation |
| `de.feldexa/events` | `EventChannel` | lifecycle signals and coalesced long-operation progress; never terminal results |
| `de.feldexa/results` | `EventChannel` | terminal `operation.result` for accepted asynchronous operations, with replay for a late listener |
| `de.feldexa/import` | `MethodChannel` (activity-bound) | picker result delivery; registered by `MainActivity` |

All method names are namespaced: `<domain>.<action>`. Payloads are `Map<String, Object?>` with a `schemaVersion` integer; binary payloads are `Uint8List` (never Base64 strings). Unknown top-level fields are rejected with `PLT-003` to catch version drift early.

Methods are either **synchronous** (the `de.feldexa/platform` reply is the terminal result) or **asynchronous** (the reply is a reliable start reply carrying `operationId`; progress follows on `de.feldexa/events` and the terminal result on `de.feldexa/results`). §2.4 is normative for both.

The plugin facade is `FeldexaPlugin`; it delegates to services:

```text
FeldexaPlugin
├── ImportService        (SAF, streaming staging, preflight coordination)
├── PdfPreflight         (PDFBox parse/geometry/encryption/damage)
├── OcrService           (bundled ML Kit Latin)
├── KeystoreService      (per-document/template KEKs, DEK wrap/unwrap)
├── EncryptedStore       (FXC1, revisions, atomic commits, sweep)
├── PdfExportService     (PDFBox page import + overlay + verification)
├── DeliveryService      (SAF save, FileProvider share, print)
└── DiagnosticsService   (redacted on-device events)
```

Rendering is not on the channel: `pdfrx` renders from bytes returned by `store.readSource` (real PDFium), keeping one renderer for Web and Android.

---

## 2. Common envelope

### 2.1 Success

```json
{ "schemaVersion": 1, "ok": true, "data": { } }
```

Dart adapters unwrap `data`; the envelope itself is not exposed to application code.

### 2.2 Error

A `PlatformException` with:
- `code`: catalog code (`IMP-002`, `SAVE-001`, …)
- `message`: a stable machine key, **not** a German UI sentence and **not** a path/name
- `details`:

```json
{
  "schemaVersion": 1,
  "category": "storageFull",
  "retryable": true,
  "pageIndex": null,
  "fieldCount": null,
  "durationMs": 1234
}
```

**Forbidden in `message`/`details`**: file paths, content URIs, document titles, original file names, OCR text, field values, signature bytes, page images, stack traces containing paths. Debug builds may log a stack trace locally with all of the above removed; release builds must not log document-related exceptions beyond the code.

### 2.3 Cancellation

Long operations return `PLT-004` (`cancelled`) when the user cancels. After an asynchronous start reply, cancellation is delivered as the terminal `operation.result` with `error.code = "PLT-004"`; before a start reply there is no operation id and the start rejection is a `PlatformException`. Cancellation must leave no visible partial state; the operation is responsible for deleting its own staged files.

### 2.4 Asynchronous start reply and terminal result

> **Owner decision (T024, 2026-11-15):** a reliable start reply carries
> `operationId`; progress and the terminal result follow on clearly defined
> channels. This supersedes the earlier interpretation that no result-side id was
> authorized. No other result signature or method is introduced.

The following methods are asynchronous:

`import.pickAndImport`, `import.verifySource`, `store.saveRevision`, `store.writeSignature`,
`store.createTemplate`, `store.saveTemplateVersion`, `ocr.recognize`,
`export.validate`, `export.render`.

All other methods are synchronous and retain the ordinary `MethodChannel` result.

**Start reply (authoritative acceptance).** After payload validation, service lookup, aggregate/SAVE-006 admission, and bounded-queue admission, the `de.feldexa/platform` call returns immediately with only:

```json
{ "schemaVersion": 1, "ok": true, "data": { "operationId": "…" } }
```

`data` contains no method-specific response data. `operationId` is a UUID. The reply is the reliable source of the id; no progress event is required to learn it. A validation, service-availability, queue-capacity, or concurrent-save rejection returns a `PlatformException` instead and creates no operation; in that case no result event is emitted.

**Terminal result.** Exactly one terminal result is produced for an accepted operation and emitted on `de.feldexa/results`:

```json
{
  "schemaVersion": 1,
  "event": "operation.result",
  "operationId": "…",
  "ok": true,
  "data": { }
}
```

On failure or cancellation, `data` is absent and `error` is present:

```json
{
  "schemaVersion": 1,
  "event": "operation.result",
  "operationId": "…",
  "ok": false,
  "error": {
    "code": "SAVE-001",
    "message": "save.storageFull",
    "details": {
      "schemaVersion": 1,
      "category": "storageFull",
      "retryable": true,
      "pageIndex": null,
      "fieldCount": null,
      "durationMs": 1234
    }
  }
}
```

`error.code`, `error.message`, and `error.details` use the same §2.2 contract as `PlatformException`; post-start failures are never thrown as `PlatformException` because the start reply was already sent.

**Service Error mapping.** An accepted service that throws an `Error` (including
`AssertionError`, `LinkageError`, or `StackOverflowError`) is still a terminal
failure: it maps to `PLT-001` / `platform.internal` / `internalError` with the
ordinary content-free details. The `Error` message, class name, stack trace, path,
and cause are never copied into the result. Exactly one terminal result is
published; if cancellation won first, the result is `PLT-004` instead.

**Ordering and race rules.**

- The start reply and the terminal result are independent signals. The terminal result may be published before the start reply is delivered when the worker finishes immediately; Dart MUST buffer an unknown `operationId` result and reconcile it with the start reply.
- Progress events are best-effort and may be duplicated, coalesced, or missed. They never replace the terminal result.
- **Terminal/cancel linearization:** the success/error terminal transition and `cancel.operation` are serialized on one operation state. Before the terminal transition wins, cancel returns `true` and the only terminal result is `PLT-004`. Once the terminal state wins, its result is published before the operation is removed from the registry, and `cancel.operation` returns `false`; it MUST NOT return `true` after a terminal result has been published. A success/error result MUST NOT be published after cancellation has won.
- `cancel.operation` returns `false` when the id is unknown, invalid, already terminal, or already cancelled.
- After a terminal result, further progress for that operation is stale and MUST be ignored.

**Missing listener, replay, and retention.** Completed results are retained in memory for the current engine/session in a bounded store (at most 64 results, oldest evicted first). On every `de.feldexa/results` listener attach, all retained results are replayed; duplicates are allowed and Dart MUST deduplicate by `operationId`. On listener detach, results remain retained and are replayed on the next attach. If a result is evicted before any listener attaches, it is no longer recoverable; the start reply still proves acceptance. Results are never persisted; process death loses them.

**Lifecycle.** Activity configuration changes do not clear retained results. `onDestroy`/engine detach cancels workers, clears the result store, and stops emitting results; no result is delivered after teardown. The Kotlin side does not persist or retry results.

---

## 3. Methods — import

### `import.pickAndImport`

Request:

```json
{
  "schemaVersion": 1,
  "maxBytes": 83886080,
  "titleHint": null
}
```

Flow: `MainActivity` launches `OpenDocument` (`application/pdf`), receives the URI, and streams `ContentResolver.openInputStream` through `EncryptedStore.stageSource`. Preflight runs on the staged ciphertext with a decrypting `RandomAccessRead`; on success the initial revision and meta are committed (storage-format §3.2).

This is an asynchronous method (§2.4). The immediate reply is the start reply `{ "operationId": "…" }`. The following is the terminal result `data`:

```json
{
  "sourceId": "…",
  "documentId": "…",
  "sha256": "…",
  "sizeBytes": 1234567,
  "pageCount": 3,
  "pages": [
    { "mediaBox": {"x":0,"y":0,"width":595.28,"height":841.89},
      "cropBox": {"x":0,"y":0,"width":595.28,"height":841.89},
      "rotation": 0 }
  ],
  "displayName": "antrag.pdf"
}
```

Errors after the start reply are terminal result errors: `IMP-001` password-protected, `IMP-002` unreadable/truncated, `IMP-003` missing, `IMP-004` not a PDF/unsupported, `IMP-005` unknown reason, `IMP-006` partially unreadable (success with page failures — see below), `IMP-007` too large, `SAVE-001` no space, `PLT-004` cancelled. Validation/queue errors before acceptance are `PlatformException`s and create no operation.

For `IMP-006`, the terminal result **succeeds** with `pages[].unreadable = true` and a `pageFailures` array; it does not use the error branch. This is the only partial-import case and it creates a document (FR-010).

### `import.verifySource`

Asynchronous (§2.4). Request `{ "schemaVersion":1, "sourceId":"…" }`; start reply carries `operationId`; terminal result `data` is `{ "readable":true, "sha256":"…", "pageCount":3, "pageFailures":[] }`.

### `import.discardStaged`

Synchronous internal cleanup for a failed import: `{ "txnId":"…" }` → `{ "removed": true }`. Idempotent. This is not an operation and has no progress/result event.

---

## 4. Methods — secure store

The asynchronous methods are `store.writeSignature`, `store.saveRevision`,
`store.createTemplate`, and `store.saveTemplateVersion` (§2.4); their Response below
is terminal result `data`. The remaining store methods are synchronous.

| Method | Request | Response |
| --- | --- | --- |
| `store.status` | `{}` | `{ keyAvailable, objectCount, totalBytes }` |
| `store.list` | `{ "kind":"document"\|"template" }` | `{ items:[StoredMeta…] }` |
| `store.stageSource` | `{ "documentId", "sourceId", "bytes", "sha256" }` | `{ sourceId, sha256, sizeBytes, verified:true }` |
| `store.createDocument` | `{ "documentId", "title", "source":{…}, "initialRevision":{…} }` | `StoredMeta` read back from the committed aggregate |
| `store.startupRecovery` | `{}` or `{ "deadlineEpochMs": <integer, ms since epoch> }` | `{ tempEntriesRemoved, incompleteAggregatesRemoved, unreadableAggregates, fallbackAdoptions, orphanAliasesRemoved, orphanAliasesRetained, orphanAliasesFailed, aliasSweepSkipped, ambiguousRevisionOrder, prunedRevisions, deadlineReached }` |
| `store.readSource` | `{ "documentId" }` | `Uint8List` (decrypted, capped 80 MiB) |
| `store.readSignature` | `{ "documentId", "assetId" }` | `Uint8List` (PNG) |
| `store.writeSignature` | `{ "documentId", "assetId", "bytes", "sha256" }` | `{ verified:true }` |
| `store.saveRevision` | `{ "documentId", "revision": {…}, "expectedHead": "…", "kind":"autosave"\|"explicit"\|"recovery" }` | start reply, then `{ revisionId, committedAt, sha256, verified:true, prunedRevisions }` |
| `store.createTemplate` | `{ "title", "source": SourceFileRef, "version": TemplateVersionContent }` | start reply, then `StoredMeta` read back from the committed aggregate (`id`, `latestRevisionId` identify the generated first version) |
| `store.saveTemplateVersion` | `{ "templateId", "version": TemplateVersionContent, "expectedHead": "…"\|null }` | start reply, then `{ versionId, versionNumber, verified:true }` |
| `store.loadDocument` | `{ "documentId" }` | `{ meta, revision, head }` (no source bytes) |
| `store.loadTemplate` | `{ "templateId", "versionId": "…"\|null }` | `{ meta: TemplateMeta, version: TemplateVersionContent, head, sourceBytes: Uint8List }` |
| `store.delete` | `{ "kind", "id", "confirm": { "title", "acknowledged": true } }` | `{ deleted:true, freedBytes }` |
| `store.recoveryStamp` | `{ "kind", "id" }` | `{ verifiedRevisionId, committedAt, headCorrupt, fellBackToOlderRevision }` |

Rules:
- Template payload shapes are normative. `SourceFileRef` is the canonical `feldexa_core` JSON (`id, sha256, sizeBytes, pageCount, originalName, importedAt, integrity`); `TemplateVersionContent` is `{ "schemaVersion":1, "pageSnapshot":[Page…], "fieldSnapshot":[ConfirmedField…], "fieldOrder":["<uuid>"…] }`, the persisted `ver/<versionId>.fx1` plaintext. `TemplateMeta` and `StoredMeta` are the `feldexa_core`/port read models. `Page`, `ConfirmedField`, `TemplateMeta`, and `TemplateVersionContent` are defined by `data-model.md` §3.10–§3.11 and §4.1; this channel only frames them.
- The template DTOs (`CreateTemplateRequest`, `SaveTemplateVersionRequest`) carry no identity. The native store generates lowercase UUIDv4 identities for the template and each immutable version (`createTemplate` returns them as `StoredMeta.id`/`latestRevisionId`; `saveTemplateVersion` returns `versionId` and its one-based `versionNumber`). No client-supplied template/version id is accepted, so a client cannot alias an existing aggregate. `expectedHead` and `versionId` are UUID-validated when present.
- `createTemplate.source` names a source already staged by the import flow and owned by a document aggregate. The native store resolves its decrypted bytes through the authenticated store, requires `sha256`/`sizeBytes` to match, and writes a **new encrypted template-owned source copy** under a fresh source id (`storage-format.md` §3.3); `meta.source` records that copy. `pageSnapshot` must contain exactly `source.pageCount` pages. The template version and meta are committed and read back before the `StoredMeta` is returned; `saveTemplateVersion` appends the version pointer to `meta.fx1` (newest first) inside the same aggregate lock and read-back, and the previous version head is preserved on every failure.
- `loadTemplate` with `versionId: null` loads the verified head; a non-null `versionId` pins that immutable version but must still be listed in `meta.versions`. `head.revisionId`/`head.plaintextSha256` describe the version actually returned. `sourceBytes` is the decrypted template source (the `LoadedTemplate` read model requires it); it never crosses the channel on create or save.
- Template failure mapping is exact and content-free: `TPL-001`/`template.invalid` for an absent or unreadable staged source, an empty page snapshot, or a page-count mismatch; `SAVE-006`/`template.versionConflict` when `expectedHead` does not match the verified version head (retryable, previous head intact); `SAVE-003`/`template.notFound` for a missing template or requested version; the ordinary `SAVE-001`/`SAVE-002`/`SAVE-003`/`SAVE-008` storage codes otherwise; `PLT-003` for malformed payloads and `PLT-002` for a malformed UUID. No template method returns a free-form message.
- `store.stageSource` is synchronous and is the channel bridge for the contract-named `EncryptedStore.stageSource`. It creates the aggregate KEK, writes and read-back-verifies `src/<sourceId>.fxc`, and leaves the aggregate incomplete (no `meta.fx1`/`head.fx1`), so it is never listed as a document. The SAF import service (T038) uses it before `store.createDocument`; the method is not a `SecureStorePort` operation.
- `store.startupRecovery` is synchronous and exposes the T026 native recovery (stale `tmp/`, incomplete aggregates, head fallback, unreferenced signatures, orphan aliases) — that is, `storage-format.md` §4 native steps 1–3 and 5–6. Under the owner decision of 2026-11-17 the startup execution order is 4 → 1 → 2 → 3 → 5 → 6: T031 runs its Dart plaintext export-preview cleanup (step 4) first and then calls this one native method, which performs its own steps in the 1 → 2 → 3 → 5 → 6 order with step 6 last. T031 must not duplicate the native sweep in Dart. Step 4 is bounded, touches only the dedicated export directory (never an aggregate, KEK alias, revision, or source byte), and is not skipped when native recovery fails or times out.
- `store.startupRecovery` accepts one optional `deadlineEpochMs` (integer milliseconds since the epoch); `{}` means the unbounded behavior. When present, the native store checks it before every destructive action, stops at the next one once reached, and returns partial counts with `deadlineReached: true` after still writing the redacted step-6 event. The response field is `false`/absent for an unbounded or completed run. A deadline stop deletes nothing further, commits no head, prunes no revision, and removes no alias; it never counts as success. A caller that times out must still treat the startup as degraded. `FeldexaPlugin` accepts the optional field and validates it as an integer, and no other request or response field is added.
- `store.writeSignature` never replaces an existing asset id. A repeated write is refused with `PLT-002` before any staging or write, and the prior signature bytes, head, and revisions stay unchanged; the asset id is immutable, not an idempotent update.
- `store.createDocument` is synchronous: it persists the provided document ID and initial revision exactly once. The revision must belong to that document and have no parent. A duplicate visible aggregate is rejected without overwriting it; no second identity or initial revision is generated. The staged source must be verified against the supplied hash and size before the aggregate becomes visible. The import flow supplies these values and returns only after this commit has been verified.
- `saveRevision` uses optimistic concurrency: `expectedHead` must equal the current verified head, otherwise `SAVE-006` (concurrent write) and the caller re-reads. The app is single-user, but autosave/lifecycle races are real. A second concurrent save for the same `documentId` is rejected **before** the start reply with `PlatformException("SAVE-006")`; an `expectedHead` mismatch discovered by the storage service after the start reply is a terminal `operation.result` error with `SAVE-006`.
- `saveRevision` performs the owner-decided retention after the verified read-back: last 3 autosave + newest explicit + newest recovery + the protected head. `prunedRevisions` is the count of known-kind files deleted by this save. Unknown/legacy entries and untracked files are retained; a legacy head without history prunes nothing.
- `store.loadDocument` returns `head` with its bounded `history` array (`{revisionId, kind}`, oldest first, at most 16; `kind` may be null for legacy/unknown). The field is absent/empty for an old head.
- `store.loadDocument` returns no source bytes; the app calls `readSource` once, then releases the buffer when the viewport closes. The adapter may cache the decrypted buffer only in memory and only for the open document.
- `store.delete` validates `confirm.acknowledged == true`. For a readable aggregate, `confirm.title` must equal the stored title (case-sensitive, trimmed); for an unreadable aggregate it must equal the stored "Nicht lesbar" placeholder. The confirmation UI still presents a destructive confirmation for the localized unreadable state. Deletion removes the aggregate's objects first and its own KEK alias last; no other alias is touched.
- `store.status.keyAvailable` is a store-level summary: false when at least one known aggregate key is unavailable or a global provider/reset condition exists. It does not identify the context and does not make the whole store fail; per-aggregate detail comes from `store.list` (`StoredMeta.readable`/`unreadableReasonCode`) and the `storage.status` event, whose `SAVE-002`/`SAVE-008` code distinguishes aggregate from global failure.
- No method accepts a path, URI, or file name. `assetId`, `documentId`, `templateId`, `revisionId` are UUID-validated.
- Revision size cap: 32 MiB plaintext (metadata + field values); larger is rejected with `SAVE-007` (invalid data), because field values are text/signature references only.

---

## 5. Methods — OCR

### `ocr.recognize`

Request:

```json
{
  "schemaVersion": 1,
  "pageIndex": 0,
  "imageWidth": 1654,
  "imageHeight": 2339,
  "pageWidthPt": 595.28,
  "pageHeightPt": 841.89,
  "format": "gray8",
  "bytes": "<Uint8List>",
  "language": "de"
}
```

Asynchronous (§2.4): the immediate reply is the start reply `{ "operationId": "…" }`; the following is the terminal result `data`:

```json
{
  "blocks": [
    {
      "text": "Name",
      "rect": { "x": 70.0, "y": 300.0, "width": 40.0, "height": 12.0 },
      "confidence": 0.91,
      "lines": [
        {
          "text": "Name",
          "rect": {…},
          "confidence": 0.93,
          "words": [
            { "text": "Name", "rect": {…}, "confidence": 0.95 }
          ]
        }
      ]
    }
  ],
  "engine": "mlkit-latin-bundled-v1",
  "durationMs": 1180
}
```

Rules:
- Coordinates are converted from raster pixels to source-page display points using the supplied page size and image size; no reliance on device density.
- The service must not open sockets; a bundled model is loaded once and reused. A missing model fails with `REC-001` and the caller falls back to geometry-only detection.
- Text is returned to the caller in memory only; it is not logged or cached by the service.
- Images are passed once per page; the service releases its bitmap reference after the call.
- If the page is rotated, the raster is already in display orientation; no extra rotation.

Errors after the start reply are terminal result errors: `REC-001` OCR unavailable, `REC-002` OCR failed. Validation/queue errors before acceptance are `PlatformException`s (`PLT-003`) and create no operation.

---

## 6. Methods — export

`export.validate` and `export.render` are asynchronous (§2.4); their Response below is terminal result `data`. `export.readArtifact` and `export.deleteArtifact` are synchronous.

| Method | Request | Response |
| --- | --- | --- |
| `export.validate` | `{ "plan": {…} }` | start reply, then `{ ok:true, warnings:[…] }` or terminal `EXP-001/003/004` |
| `export.render` | `{ "plan": {…} }` | start reply, then `{ artifactId, pageCount, byteSize, sha256, verification:{…} }` |
| `export.readArtifact` | `{ "artifactId" }` | `Uint8List` (PDF, for preview) |
| `export.deleteArtifact` | `{ "artifactId" }` | `{ deleted:true }` |

Rules:
- The applier recomputes the CTM from page geometry and rejects a plan whose `ctm` differs by more than 0.01.
- `export.render` runs on a background executor; progress is emitted on `de.feldexa/events` as `{ "event":"export.progress", "operationId":"…", "phase":"importing\|drawing\|verifying\|finalizing", "pageIndex":0, "fraction":0.4 }`.
- Progress events contain no content, labels, or values. They are best-effort and never replace the terminal result.
- `export.render` must complete verification (export-plan §5.8) before the terminal result is published; a returned artifact is always verified.
- `export.readArtifact` is bounded and only serves the current session's artifact; unknown/expired IDs throw `EXP-002` synchronously.
- `export.validate`/`export.render` failures after the start reply are terminal result errors: `EXP-001` blocked by content, `EXP-002` export failed, `EXP-003` geometry invalid, `EXP-004` missing glyph, `EXP-005` source unreadable, `EXP-006` page not copiable, `SAVE-001` no space, `PLT-004` cancelled. Validation/queue errors before acceptance remain `PlatformException`s.

---

## 7. Methods — delivery

Delivery methods are synchronous; the `de.feldexa/platform` reply is the terminal result and no `operation.result` is emitted.

| Method | Request | Response |
| --- | --- | --- |
| `delivery.save` | `{ "artifactId", "suggestedName":"Antrag_ausgefuellt.pdf" }` | `{ completed, cancelled, locationHint }` |
| `delivery.share` | `{ "artifactId", "mimeType":"application/pdf" }` | `{ completed, cancelled }` |
| `delivery.print` | `{ "artifactId", "jobName":"Feldexa Dokument" }` | `{ completed, cancelled }` |

Rules:
- `suggestedName` is derived from the document title, sanitized (no path separators, max 120 chars, `.pdf` appended). It is never logged.
- `save` uses `ACTION_CREATE_DOCUMENT`; after writing, the service re-opens the returned URI and verifies the byte count. A mismatch reports failure, not success.
- `share` uses `FileProvider` with a temporary grant and `FLAG_GRANT_READ_URI_PERMISSION`; no `file://` URI is ever used.
- `print` uses `PrintManager`; the system print UI is the authority on completion.
- Delivery never deletes the durable document; it may delete the ephemeral artifact only after the user dismisses the preview or delivery completes.

---

## 8. Events

### 8.1 `de.feldexa/events`

`de.feldexa/events` emits maps:

| Event | Payload | Notes |
| --- | --- | --- |
| `lifecycle` | `{ "state": "resumed"\|"inactive"\|"paused"\|"detached" }` | forwarded from `MainActivity` |
| `operation.progress` | `{ "operationId", "kind":"import\|analyze\|save\|export", "phase", "fraction", "pageIndex"? }` | coalesced; no content; best-effort |
| `export.progress` | `{ "operationId", "phase":"importing\|drawing\|verifying\|finalizing", "pageIndex"?, "fraction" }` | coalesced export alias from §6; no content; best-effort |
| `storage.status` | `{ "scope":"store"\|"aggregate", "kind":"document"\|"template"\|null, "itemId": string\|null, "keyAvailable": bool, "reasonCode": null\|"SAVE-002"\|"SAVE-008" }` | aggregate or global key error/resume; global uses `scope:"store"` with null kind/itemId; no title or content |
| `import.pickerResult` | `{ "correlationId", "cancelled": bool }` | result of the SAF picker |

Progress is best-effort; Dart MUST tolerate duplicate/missed progress events and MUST ignore progress after the terminal result. Progress never carries terminal data.

### 8.2 `de.feldexa/results`

`de.feldexa/results` emits exactly the `operation.result` maps defined in §2.4:

- success: `{ schemaVersion, event:"operation.result", operationId, ok:true, data }`
- failure/cancellation: `{ schemaVersion, event:"operation.result", operationId, ok:false, error:{ code, message, details } }`

The start reply is the reliable acceptance signal; the result channel is the only
terminal-data channel for asynchronous methods. Results are retained/replayed as
defined in §2.4: bounded at 64, replayed on listener attach, duplicate-tolerant,
deduplicated by `operationId`, and cleared on teardown. A result may arrive before
the start reply; Dart buffers unknown ids.

---

## 9. Threading, lifecycle, and cancellation

- Method call handlers return immediately. For asynchronous methods, the handler
  returns the start reply after bounded-queue admission; for synchronous methods it
  returns the terminal result. Work is dispatched to a bounded background executor;
  the main thread must never decrypt, parse PDFs, run OCR, or write files.
- The executor has at most 2 workers; import/export/OCR are serialized per document to avoid interleaved writes. A second concurrent save for the same document is rejected before a start reply with `SAVE-006`; a storage-level `expectedHead` mismatch after a start reply is the terminal result error `SAVE-006`.
- `MainActivity.onPause/onStop` forwards lifecycle; the Dart autosave coordinator flushes. The Kotlin side must not attempt its own autosave.
- **Cancellation.** `cancel.operation` (`{ "operationId" }` → `{ "cancelled": bool }`) is synchronous. Before the start reply no id exists and cancellation is impossible; after the start reply and before the terminal result, the facade cancels queued work immediately or flags running work for cooperative cancellation, and publishes terminal `PLT-004`. A queued cancellation frees its bounded queue slot. Cancellation cleans staged files and leaves no visible partial state. After a terminal result, cancellation returns `false`.
- **Terminal exactly once.** An accepted operation publishes one terminal result. Replay can duplicate delivery of the same stored result; Dart deduplicates by `operationId`. A start rejection (`PlatformException`) creates no operation and therefore no result.
- **Race.** Terminal result publication is independent of start-reply delivery; result-before-start is legal. Progress may arrive before or after either and is never authoritative.
- **Missing listener.** Completed results are retained and replayed when the result listener attaches; detaching the listener does not delete results. Results are bounded (64) and not persisted, so an evicted result is unrecoverable; the start reply remains the acceptance proof.
- **Dispose is synchronized with publish.** A terminal result racing with teardown is either retained/delivered before teardown or discarded after it; `dispose` clears the retention store under the same lock as `publish` and `attachSink`, so teardown cannot be followed by a refilled store or a post-teardown replay.
- **Lifecycle.** Activity configuration changes retain the engine result store. `onDestroy`/engine detach cancels workers, clears the result store, stops result emission, closes PDFium/PDFBox documents, and deletes session export artifacts. Process death loses in-memory results and is handled by the storage recovery contract, not by the channel.

---

## 10. Payload validation and limits

| Limit | Value | Rejection |
| --- | --- | --- |
| Source PDF | 80 MiB | `IMP-007` |
| Signature PNG | 2 MiB, ≤ 1024 px long edge | `SAVE-007` |
| Revision JSON | 32 MiB | `SAVE-007` |
| OCR raster | ≤ 4096 px long edge, gray8/RGBA | `PLT-003` |
| Export plan | ≤ 8 MiB JSON, ≤ 500 ops/page, ≤ 100 pages | `PLT-003` |
| Method payload | ≤ 96 MiB total | `PLT-003` |
| UUID strings | strict regex | `PLT-002` |
| Strings | UTF-8, no NUL/control chars, length caps per field | `PLT-003` |

Every string that becomes a UI label is capped (title 200, field label 120, `labelText` 200) and rejected if it contains control characters. JSON parsing uses strict schemas; unknown fields are rejected (`PLT-003`) so a Dart/Kotlin version mismatch fails loudly instead of silently dropping data.

---

## 11. Security and logging rules

1. Never log method payloads, bytes, titles, values, OCR text, or URIs. Log only method name, duration, result code, and payload size.
2. Never include a path in an exception. Use `content://` only transiently inside the service, never in errors or analytics.
3. Never write picker URIs or Keystore data to SharedPreferences or files.
4. Do not enable `WebView` debugging, `dart:developer` HTTP logging, or `Print` statements in release.
5. Do not expose a generic "read any file" or "write any path" method; the channel surface is closed.
6. The release manifest omits `INTERNET`; the debug manifest may add it for Flutter tooling only.
7. `MainActivity` sets `FLAG_SECURE` on the editor/export routes to block screenshots and recents thumbnails of sensitive documents. This must be verified on the emulator (no thumbnail content in Recents).

   **Method.** `platform.sensitiveRoute` on `de.feldexa/platform`; synchronous (`§1`), so the reply is the terminal result.

   | Method | Request | Response |
   | --- | --- | --- |
   | `platform.sensitiveRoute` | `{ "schemaVersion": 1, "route": "editor"\|"export"\|"none" }` | `{ "route": "editor", "secure": true }` |

   **Semantics.** `editor` and `export` set `WindowManager.LayoutParams.FLAG_SECURE` on the host window; `none` clears it. The call is idempotent: repeating a route is not an error and never toggles the flag. The response echoes the validated `route` and reports `secure` as the **read-back** flag state of the window, never an assumption — `secure: false` means the route is not protected. Routes: the editor route sets `editor`, the export preview sets `export`, returning from the preview sets `editor` again, and leaving the editor sets `none`.

   **Threading.** The window flag is mutated only on the main thread. A call that arrives on the main thread is applied inline; any other caller is handed to the main thread with a bounded wait (2 s). The reply is not sent before the flag is applied or the wait expires.

   **Errors.** An unknown `route` token, a missing `route`, or an unknown field is `PLT-003` before anything is applied. A missing window, an expired main-thread wait, an interrupted wait, or a throwing host is **not** an error: the reply is a success envelope with `secure: false`. A missing host (engine without activity) is answered the same way.

   **Dart caller.** A failed `platform.sensitiveRoute` must neither block the editor nor be read as protection: the caller keeps the editor usable, treats a throw or `secure: false` as *not protected*, and records that content-free state. No Dart caller logs a route, a window state, or a failure text.
8. `FileProvider` paths are limited to `cacheDir/feldexa_exports/`; no `filesDir` or root path is shared.

---

## 12. Contract tests

| Test | Class | Assertion |
| --- | --- | --- |
| Payload round-trip | Emulator instrumentation | every method accepts a minimal valid payload and rejects unknown fields, bad UUIDs, oversized payloads |
| Async start reply | JVM contract + Emulator instrumentation | every asynchronous method returns `{operationId}` immediately with no method data; synchronous methods keep their direct result |
| Async terminal result | JVM contract + Emulator instrumentation | one `operation.result` success carries the method data; one failure/cancellation carries `{code,message,details}`; post-start failures never arrive as `PlatformException` |
| Service Error | JVM contract + Emulator instrumentation | an accepted service throwing `AssertionError`/`Error` yields exactly one safe `PLT-001`/`internalError` result (or `PLT-004` if cancellation won), with no throwable text, class, stack, or path in the result |
| Async start rejection | JVM contract + Emulator instrumentation | validation, missing service, queue overflow, and concurrent same-document save reject with `PlatformException` and emit no result |
| Async race and late listener | JVM contract + Emulator instrumentation | a result completed before start-reply delivery or before listener attach is retained/replayed; duplicate replay is deduplicated by `operationId` |
| Async cancellation | JVM contract + Emulator instrumentation | queued or running cancellation yields one terminal `PLT-004` result; cancellation after terminal returns `false`; queued cancellation frees the bounded slot |
| Terminal/cancel race | JVM contract + Emulator instrumentation | a result publish in progress blocks cancel on the operation-state lock; cancel returns `false` after success/error publication; cancel before service completion publishes only `PLT-004` |
| Dispose race | JVM contract + Emulator instrumentation | dispose during a blocked publish cannot refill retention, deliver a post-teardown result, or replay it to a later listener |
| Async lifecycle | JVM contract + Emulator instrumentation | result listener detach/reattach replays retained results; engine teardown clears the result store and emits nothing afterwards |
| Encryption detection | Emulator instrumentation | synthetic password-protected PDF (non-empty user password) → `IMP-001`; permission-encrypted PDF with an empty user password (for example AES-128 on an official form) → accepted and its pages readable; unsupported security handler → `IMP-001`/`import.unsupportedEncryption`; truncated PDF → `IMP-002`; random bytes → `IMP-004`; unreadable file → `IMP-005` |
| No plaintext leak | Emulator instrumentation | scan `filesDir`, `cacheDir`, logs, and Recents thumbnail after failures → no `%PDF`, no title, no value |
| Keystore loss | Emulator instrumentation | delete one document's alias → that document gets `SAVE-002`; sibling document and template load; no file deleted; repeat for one template alias. Invalidate all aliases or make the provider unavailable → global `SAVE-008`, no per-aggregate "others unaffected" claim, no file deleted |
| Interrupted commit | Instrumentation with fault hook | kill/abort at each step → previous head readable or verified fallback, never a false success |
| OCR offline | Instrumentation | radios off → `ocr.recognize` succeeds; no sockets opened |
| Export verification | Instrumentation | returned artifact reopens, page count/boxes match, no AcroForm, text extraction contains German characters |
| Delivery | Instrumentation/manual | save writes to the chosen URI and verifies size; share grants a readable URI; print dialog opens |
| Concurrency | Instrumentation | two simultaneous `saveRevision` with the same `expectedHead` → one start reply, one immediate `SAVE-006`; storage-level mismatch after a start is a terminal result `SAVE-006` |
| Lifecycle | Instrumentation | backgrounding during edits flushes and reports saved only after verification |
