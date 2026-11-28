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

/// Stages one verified source under a new document aggregate.
///
/// A successful return proves that the implementation read back the staged
/// object named by [sourceId] from [documentId]'s aggregate, that the stored
/// plaintext hashes to [sha256], and that the staged size matches [bytes].
/// Callers must not invoke [SecureStorePort.createDocument] until this future
/// completes; a failure maps to the caller's stable catalog code and leaves no
/// visible document.
abstract interface class SourceStagingPort {
  /// Stages [bytes] under [documentId] as [sourceId].
  ///
  /// [documentId] and [sourceId] are lowercase UUIDv4 values supplied by the
  /// caller. [sha256] is the lowercase SHA-256 of the plaintext [bytes]. The
  /// implementation fails closed on any receipt disagreement.
  Future<void> stageSource({
    required String documentId,
    required String sourceId,
    required Uint8List bytes,
    required String sha256,
  });
}
