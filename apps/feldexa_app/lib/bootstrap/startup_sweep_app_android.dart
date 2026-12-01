// T031 Android/Dart production startup-sweep composition.
//
// Owner: `apps/feldexa_app/lib/bootstrap/startup_sweep_app_android.dart`
// (T031). Selected only by `startup_sweep_app.dart` on `dart:library.io`
// targets; the Web build never resolves this file.
//
// The startup path needs the real T027 store and the native T026 recovery. It
// deliberately composes the full `AndroidPlatformRuntime` so it uses the
// established T027 seam rather than constructing a second adapter set. Startup
// owns neither loaded-document bytes nor page geometry, so its source-bytes
// resolver fails closed; it never calls rendering or OCR. The editor bootstrap
// replaces this composition when it owns the loaded document. This is not a
// simulated adapter and is never used to claim startup evidence.

import 'dart:io';

import 'android_platform_runtime.dart';

import 'startup_sweep.dart';
import 'startup_sweep_io.dart';
import 'startup_sweep_platform.dart';
import 'startup_sweep_recovery.dart';

/// Creates the real Android startup sweep.
StartupSweep? createAppStartupSweep() {
  final AndroidPlatformRuntime runtime = AndroidPlatformRuntime.create(
    sourceBytes: (String sourceId) async => null,
  );
  final NativeStartupRecovery? nativeRecovery = platformStartupRecovery(
    runtime,
  );
  return StartupSweep(
    store: runtime.store,
    clock: runtime.adapters.clock,
    files: IoStartupSweepFileSystem(
      exportDirectory: Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}feldexa_exports',
      ),
    ),
    nativeRecovery: nativeRecovery,
  );
}
