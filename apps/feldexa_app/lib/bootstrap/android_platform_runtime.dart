// T027 Android composition root.
//
// This is the only application file that constructs the Android thin clients.
// It is imported by the Android bootstrap (T031) behind a conditional import;
// the Web build must never resolve this file or the adapter package.
//
// `runStartupRecovery()` is the native T026 recovery for §4 steps 1–3 and 5–6.
// Under the owner decision of 2026-11-17 (`contracts/storage-format.md` §4 and
// `contracts/platform-channel.md` §4) T031 runs its Dart export-preview cleanup
// (step 4) first, then calls this native recovery, which performs its own steps
// in the 1 → 2 → 3 → 5 → 6 order. T031 must not duplicate those native steps in
// Dart. The Dart sweep then performs only the contract-visible
// list/recoveryStamp reads.

import 'package:feldexa_adapters_android/feldexa_adapters_android.dart';

import '../platform/registry.dart';
import '../platform/registry_android.dart';

/// Fully composed Android runtime adapters.
final class AndroidPlatformRuntime {
  AndroidPlatformRuntime._({
    required this.adapters,
    required this.store,
    required this.registry,
  });

  /// The ten real adapters used by the Android registry.
  final PlatformAdapterSet adapters;

  /// The concrete store client exposing `stageSource` and native recovery.
  final AndroidStoreClient store;

  /// The validated real-only registry.
  final AndroidAdapterRegistry registry;

  /// Builds the Android runtime.
  ///
  /// [sourceBytes] resolves decrypted source bytes for the PDFium raster port.
  /// It is an explicit production seam, not a simulated substitute; the OCR
  /// page display size travels on `OcrRequest`, so no second seam exists.
  static AndroidPlatformRuntime create({
    required SourceBytesResolver sourceBytes,
  }) {
    final AndroidOperationClient operations = AndroidOperationClient();
    final AndroidStoreClient store = AndroidStoreClient(operations: operations);
    final PlatformAdapterSet adapters = PlatformAdapterSet(
      import: AndroidImportClient(operations: operations),
      raster: AndroidPdfrxRasterClient(sourceBytes: sourceBytes),
      ocr: AndroidOcrClient(operations: operations),
      store: store,
      export: AndroidPdfExportClient(operations: operations),
      delivery: AndroidDeliveryClient(),
      lifecycle: AndroidLifecycleClient(),
      clock: const AndroidClockClient(),
      ids: AndroidIdClient(),
      diagnostics: AndroidDiagnosticsClient(),
    );
    return AndroidPlatformRuntime._(
      adapters: adapters,
      store: store,
      registry: AndroidAdapterRegistry(adapters),
    );
  }

  /// Runs the native T026 startup recovery (storage-format §4 native steps
  /// 1–3 and 5–6).
  ///
  /// [deadlineEpochMs] is the bounded runner's absolute deadline; the native
  /// store stops at its next destructive action once reached and reports
  /// `deadlineReached` with partial counts. Absent means the unbounded
  /// behavior used by callers that do not run under the startup bound.
  Future<AndroidRecoveryReport> runStartupRecovery({int? deadlineEpochMs}) =>
      store.runStartupRecovery(deadlineEpochMs: deadlineEpochMs);
}
