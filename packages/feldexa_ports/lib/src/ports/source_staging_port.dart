// T117 narrow source-staging capability.
//
// Owner: `packages/feldexa_ports/lib/src/ports/source_staging_port.dart`.
// Normative sources:
//   * `contracts/platform-channel.md` §4 (`store.stageSource`);
//   * `contracts/storage-format.md` §3.2/§3.3 (aggregate-owned source copy);
//   * `contracts/ports.md` §2.4/§2.10 (createDocument consumes a staged
//     source);
//   * constitution Principles II, III, and VI.
//
// This is deliberately not part of [SecureStorePort]: picking and preflighting
// the source belongs to the import workflow, while creating a document from a
// template only needs to stage the template's already-verified plaintext under
// the new document aggregate. The capability is therefore narrow, optional,
// and implemented only by stores that need an explicit staging step (the
// Android `store.stageSource` bridge; the simulated store proves the same
// receipt semantics but owns its aggregate copy inside `createDocument`).

import 'dart:typed_data';

/// Stages one verified source before [SecureStorePort.createDocument].
///
/// A successful return proves a verified read-back of the staged object named
/// by [sourceId]: the stored plaintext hashes to [sha256] and its size matches
/// [bytes]. Implementations must also reject a [bytes]/[sha256] disagreement
/// before that read-back and fail closed: the simulated store reports
/// `CorruptDataException` (`SAVE-003`), the Android channel's native store
/// reports its invalid-data code (`SAVE-007`). No document becomes visible on
/// either path.
///
/// On a store with a per-aggregate source directory (Android) the read-back is
/// the object staged under [documentId], and the aggregate becomes visible only
/// through the later `createDocument`. The simulated store has no such
/// directory: its staging receipt covers the existing verified source, and the
/// aggregate-owned copy is materialized inside `createDocument` itself. Both
/// implementations therefore hold the same observable contract at the use-case
/// boundary — exactly one staging receipt precedes exactly one create — without
/// claiming a physical copy under [documentId] at this call.
///
/// Callers must not invoke [SecureStorePort.createDocument] until this future
/// completes; a failure maps to the caller's stable catalog code and leaves no
/// visible document.
abstract interface class SourceStagingPort {
  /// Stages [bytes] for the new document aggregate [documentId] as [sourceId].
  ///
  /// [documentId] and [sourceId] are lowercase UUIDv4 values supplied by the
  /// caller. [sha256] is the lowercase SHA-256 of the plaintext [bytes]. The
  /// implementation hashes [bytes] and fails closed when it disagrees with
  /// [sha256] (`CorruptDataException`/`SAVE-003` in the simulated store,
  /// `SAVE-007` on Android), then verifies the read-back receipt.
  ///
  /// A store with a per-aggregate source directory (Android) stages and reads
  /// back the object under [documentId]; the simulated store verifies the
  /// passed bytes against the existing verified source and materializes the
  /// aggregate-owned copy inside [SecureStorePort.createDocument].
  Future<void> stageSource({
    required String documentId,
    required String sourceId,
    required Uint8List bytes,
    required String sha256,
  });
}
