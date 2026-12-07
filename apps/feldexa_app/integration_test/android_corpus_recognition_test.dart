// FEX-DE-CROSSFORM-HARNESS: corpus recognition baseline on the Android
// production path.
//
// Run only through the host driver, which selects and verifies the corpus
// forms, stages them on `emulator-5554`, pulls every per-form prediction file
// while the app is installed, and writes the predictions/summary seam:
//
//   tools/android/fex_corpus_drive.sh --split validation
//
// What this test executes for every form in the staged manifest:
//   * the real production import (debug-only `de.feldexa/test.import` armFile
//     hook, production picker replacement, real preflight, real encrypted
//     staging and verified commit);
//   * the production editor analysis on every page: one RGBA render per page,
//     the adaptive field mask and the colour-agnostic detector, the derived
//     text mask, the real bundled ML Kit OCR, FieldTyping and the assembly;
//   * a separate ML Kit control recognition on page 0's full-page gray8
//     render, so the host can measure raw German OCR quality independently of
//     the production field labels;
//   * the persisted analysis content is written to one app-private JSON per
//     form: evidence class, source hash/size/pages, `content.toJson()`,
//     per-page analysis state, timing and process memory, plus the OCR control
//     section. Recognized text is never written to a log.
//
// The test is generic over the staged manifest. It contains no form id, page
// number, coordinate or label vocabulary. A missing staging directory, a
// malformed manifest, a hash/size/page mismatch, an import rejection, an
// analysis failure, an incomplete page, a missing OCR control or a missing
// host acknowledgement fails the test; nothing is silently skipped.
//
// ignore_for_file: depend_on_referenced_packages, implementation_imports

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:feldexa_adapters_android/feldexa_adapters_android.dart';
import 'package:feldexa_app/features/editor/editor_screen.dart';
import 'package:feldexa_app/features/start/stored_items.dart';
import 'package:feldexa_app/main.dart' as app;
import 'package:feldexa_core/feldexa_core.dart' as core;
import 'package:feldexa_application/src/recognition/ocr_label_debug.dart';
import 'package:feldexa_ports/feldexa_ports.dart';
import 'package:flutter/material.dart' hide PageView;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Host-owned input staging directory prepared by the driver.
///
/// The driver passes the directory it staged via
/// `--dart-define=FEX_CORPUS_DEVICE_DIR=...`; the staged manifest must carry
/// the same `deviceDirectory`, so a custom `--device-dir` cannot be silently
/// paired with a stale default staging directory.
const String _staging = String.fromEnvironment(
  'FEX_CORPUS_DEVICE_DIR',
  defaultValue: '/data/local/tmp/fex-corpus-fixtures',
);

/// App-private output directory the host driver pulls while the test runs.
const String _outputDirName = 'fex-corpus-output';

/// Opt-in diagnostic capture of the production OCR observations.
///
/// Off by default, so a normal corpus run writes exactly the same record as
/// before. With `--dart-define=FEX_CORPUS_OCR_CAPTURE=1` the test harness
/// installs the debug-only production OCR sink and writes every page's
/// `LabelObservation` rectangles/text/confidences and detector candidates into
/// the per-form record under `productionOcr`. This is lab evidence, never a
/// product path.
const bool _captureProductionOcr = bool.fromEnvironment(
  'FEX_CORPUS_OCR_CAPTURE',
);

const String _language = 'de';
const int _ocrControlDpi = 200;
const double _ocrControlDpiScale = 200 / 72.0;

const MethodChannel _testHooks = MethodChannel('de.feldexa/test.import');

const ValueKey<String> _startScreenKey = ValueKey<String>('start-screen');
const ValueKey<String> _editorScreenKey = ValueKey<String>('editor-screen');
const ValueKey<String> _importActionKey = ValueKey<String>('import-action');
const ValueKey<String> _importFailureKey = ValueKey<String>('import-failure');

final RegExp _formIdPattern = RegExp(r'^[a-z0-9][a-z0-9-]*$');
final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

void _marker(String phase) {
  debugPrint('CORPUS_$phase');
}

/// One form from the staged manifest, validated before any byte is read.
final class _CorpusForm {
  const _CorpusForm({
    required this.id,
    required this.family,
    required this.split,
    required this.displayName,
    required this.sha256,
    required this.sizeBytes,
    required this.pageCount,
    required this.sourcePath,
  });

  final String id;
  final String family;
  final String split;
  final String displayName;
  final String sha256;
  final int sizeBytes;
  final int pageCount;
  final String sourcePath;
}

/// The validated staged corpus: its version and selected forms.
final class _StagedCorpus {
  const _StagedCorpus({required this.version, required this.forms});

  final String version;
  final List<_CorpusForm> forms;
}

String _requireString(Map<String, Object?> map, String key, String formId) {
  final Object? value = map[key];
  if (value is! String || value.isEmpty) {
    fail('staged manifest form $formId has an invalid "$key"');
  }
  return value;
}

int _requirePositiveInt(Map<String, Object?> map, String key, String formId) {
  final Object? value = map[key];
  if (value is! int || value <= 0) {
    fail('staged manifest form $formId has an invalid "$key"');
  }
  return value;
}

_StagedCorpus _loadCorpus() {
  final Directory staging = Directory(_staging);
  if (!staging.existsSync()) {
    fail('host driver must stage the corpus fixtures at $_staging');
  }
  final File manifestFile = File('$_staging/manifest.json');
  if (!manifestFile.existsSync()) {
    fail('staged corpus manifest is missing');
  }
  Object? decoded;
  try {
    decoded = jsonDecode(manifestFile.readAsStringSync());
  } on FormatException {
    fail('staged corpus manifest is not valid JSON');
  }
  if (decoded is! Map<String, Object?>) {
    fail('staged corpus manifest root is not an object');
  }
  if (decoded['schemaVersion'] != 1) {
    fail('staged corpus manifest has an unsupported schemaVersion');
  }
  final String deviceDirectory = _requireString(
    decoded,
    'deviceDirectory',
    '<root>',
  );
  if (deviceDirectory != _staging) {
    fail(
      'staged corpus manifest deviceDirectory $deviceDirectory does not match '
      'the test staging directory $_staging',
    );
  }
  final String version = _requireString(decoded, 'corpusVersion', '<root>');
  final Object? rawForms = decoded['forms'];
  if (rawForms is! List<Object?> || rawForms.isEmpty) {
    fail('staged corpus manifest carries no forms');
  }
  final List<_CorpusForm> forms = <_CorpusForm>[];
  final Set<String> ids = <String>{};
  for (final Object? raw in rawForms) {
    if (raw is! Map<String, Object?>) {
      fail('staged corpus manifest form is not an object');
    }
    final String id = _requireString(raw, 'id', '<unknown>');
    if (!_formIdPattern.hasMatch(id)) {
      fail('staged corpus manifest has an unsafe form id');
    }
    if (!ids.add(id)) {
      fail('staged corpus manifest has a duplicate form id $id');
    }
    final String sha256 = _requireString(raw, 'sha256', id);
    if (!_sha256Pattern.hasMatch(sha256)) {
      fail('staged corpus manifest form $id has an invalid sha256');
    }
    final String sourcePath = _requireString(raw, 'sourcePath', id);
    if (!sourcePath.startsWith('$_staging/')) {
      fail('staged corpus manifest form $id points outside the staging dir');
    }
    forms.add(
      _CorpusForm(
        id: id,
        family: _requireString(raw, 'family', id),
        split: _requireString(raw, 'split', id),
        displayName: _requireString(raw, 'displayName', id),
        sha256: sha256,
        sizeBytes: _requirePositiveInt(raw, 'sizeBytes', id),
        pageCount: _requirePositiveInt(raw, 'pageCount', id),
        sourcePath: sourcePath,
      ),
    );
  }
  return _StagedCorpus(version: version, forms: forms);
}

/// Number of document entries the start surface currently shows, or -1 while
/// the start surface is not mounted.
int _startDocumentCount(WidgetTester tester) {
  final Finder finder = find.byType(StoredItemsView);
  if (finder.evaluate().isEmpty) {
    return -1;
  }
  return tester.widget<StoredItemsView>(finder).documents.length;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required Duration timeout,
  required String reason,
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await tester.pump();
    if (condition()) {
      return;
    }
  }
  fail('$reason (bounded wait ${timeout.inSeconds}s expired)');
}

Future<void> _waitForAnalysisTerminal(
  WidgetTester tester,
  EditorScreenState state,
  String formId,
) async {
  final DateTime deadline = DateTime.now().add(
    editorAnalysisTimeout + const Duration(minutes: 2),
  );
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await tester.pump();
    final String? key = state.analysisStateKey;
    if (key == editorAnalysisReadyKey) {
      return;
    }
    if (key == editorAnalysisSkippedKey) {
      fail('the analysis for $formId was skipped; no baseline is possible');
    }
    if (key == editorAnalysisFailedKey) {
      fail('the analysis for $formId reached analysis-failed');
    }
  }
  fail(
    'the analysis for $formId did not reach a terminal state before the bound',
  );
}

Future<void> _armFile(File source, {required String displayName}) async {
  final Map<Object?, Object?>? reply = await _testHooks
      .invokeMethod<Map<Object?, Object?>>('armFile', <String, Object?>{
        'path': source.path,
        'displayName': displayName,
        'forceUnknownPreflight': false,
      });
  expect(reply?['armed'], isTrue);
}

Future<void> _clearHook() async {
  await _testHooks.invokeMethod<void>('clear');
}

String _failureText(WidgetTester tester) {
  final Finder notice = find.byKey(_importFailureKey);
  final Iterable<Text> texts = tester.widgetList<Text>(
    find.descendant(of: notice, matching: find.byType(Text)),
  );
  return texts.map((Text text) => text.data ?? '').join(' | ');
}

Map<String, Object?> _processMemory() {
  int? resident;
  int? peak;
  try {
    resident = ProcessInfo.currentRss;
  } on Object {
    resident = null;
  }
  try {
    peak = ProcessInfo.maxRss;
  } on Object {
    peak = null;
  }
  return <String, Object?>{
    'residentBytes': resident,
    'peakResidentBytes': peak,
  };
}

/// Captures one full-page ML Kit control recognition on page 0.
///
/// This is a separate OCR execution through the same production adapter; it is
/// labelled as a control measurement, never as the production analysis result.
/// The record keeps the raw lines so the host can compare them with the PDF
/// text layer. The lines never reach a log.
Future<Map<String, Object?>> _ocrControl(
  Uint8List pdf, {
  required String sourceId,
  required double pageWidthPt,
  required double pageHeightPt,
  required String formId,
}) async {
  final AndroidPdfrxRasterClient raster = AndroidPdfrxRasterClient(
    sourceBytes: (String _) async => pdf,
  );
  final AndroidOcrClient ocr = AndroidOcrClient();
  try {
    final RasterImage image = await raster.renderPage(
      RasterRequest(
        sourceId: sourceId,
        pageIndex: 0,
        scale: _ocrControlDpiScale,
        format: RasterFormat.gray8,
      ),
    );
    final List<OcrBlock> blocks = await ocr.recognize(
      OcrRequest(
        image: image,
        pageIndex: 0,
        languageHint: _language,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
      ),
    );
    final List<Map<String, Object?>> lines = <Map<String, Object?>>[
      for (final OcrBlock block in blocks)
        for (final OcrLine line in block.lines)
          <String, Object?>{
            'text': line.text,
            'rect': <String, Object?>{
              'x': line.rect.left,
              'y': line.rect.top,
              'width': line.rect.width,
              'height': line.rect.height,
            },
            'confidence': line.confidence,
          },
    ];
    _marker('OCR_CONTROL:$formId:LINES=${lines.length}');
    return <String, Object?>{
      'pageIndex': 0,
      'dpi': _ocrControlDpi,
      'pageWidthPt': pageWidthPt,
      'pageHeightPt': pageHeightPt,
      'source': 'production-raster-port+production-mlkit-control',
      'lines': lines,
    };
  } finally {
    await ocr.dispose();
    await raster.evict(sourceId);
  }
}

Future<void> _waitForOutputPickup() async {
  final File ack = File('$_staging/ack-output-picked-up');
  final DateTime phaseStart = DateTime.now();
  try {
    if (ack.existsSync()) {
      ack.deleteSync();
    }
  } on FileSystemException {
    // The freshness check below still rejects an older acknowledgement.
  }
  _marker('WAITING_FOR_HOST_OUTPUT_PICKUP');
  final DateTime deadline = phaseStart.add(const Duration(minutes: 10));
  while (true) {
    if (_acknowledgedAfter(ack, phaseStart)) {
      return;
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('the host driver did not acknowledge the output pickup');
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}

bool _acknowledgedAfter(File ack, DateTime phaseStart) {
  if (!ack.existsSync()) {
    return false;
  }
  final DateTime modified = ack.lastModifiedSync();
  return !modified.isBefore(phaseStart);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('corpus recognition baseline over the staged manifest', (
    WidgetTester tester,
  ) async {
    final _StagedCorpus corpus = _loadCorpus();
    final List<_CorpusForm> forms = corpus.forms;
    final Directory output = Directory(
      '${Directory.systemTemp.path}/$_outputDirName',
    )..createSync(recursive: true);
    // A rerun must never satisfy a host pull with a stale record.
    for (final FileSystemEntity entity in output.listSync()) {
      entity.deleteSync(recursive: true);
    }
    _marker('OUTPUT_PATH=${output.path}');

    // Opt-in capture of the exact production OCR observations per page. The
    // sink is null in every normal run. It stores only what the production
    // analysis already computed; it never changes a suggestion.
    final Map<int, Map<String, Object?>> productionOcrPages =
        <int, Map<String, Object?>>{};
    if (_captureProductionOcr) {
      debugOcrLabelSink = (DebugOcrLabelPage page) {
        productionOcrPages[page.pageIndex] = <String, Object?>{
          'pageIndex': page.pageIndex,
          'ocrUsed': page.ocrUsed,
          'labels': page.labels,
          'candidates': page.candidates,
        };
      };
    }

    _marker('OCR_CAPTURE:${_captureProductionOcr ? 1 : 0}');
    await app.main();
    await _pumpUntil(
      tester,
      () =>
          find.byKey(_startScreenKey).evaluate().isNotEmpty &&
          find.byType(StoredItemsView).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 300),
      reason: 'the German start surface and stored list did not appear',
    );
    _marker('RUN_START:FORMS=${forms.length}');

    bool hookArmed = false;
    try {
      for (int index = 0; index < forms.length; index++) {
        final _CorpusForm form = forms[index];
        _marker('FORM_START:${form.id}');
        productionOcrPages.clear();
        final File pdfFile = File(form.sourcePath);
        if (!pdfFile.existsSync()) {
          fail('the staged source for ${form.id} is missing');
        }
        final Uint8List pdf = pdfFile.readAsBytesSync();
        final String pdfSha256 = crypto.sha256.convert(pdf).toString();
        if (pdfSha256 != form.sha256) {
          fail('the staged source for ${form.id} has a hash mismatch');
        }
        if (pdf.length != form.sizeBytes) {
          fail('the staged source for ${form.id} has a size mismatch');
        }

        final Map<String, Object?> memoryBefore = _processMemory();
        final DateTime formStart = DateTime.now();
        await _armFile(pdfFile, displayName: form.displayName);
        hookArmed = true;
        final DateTime importStart = DateTime.now();
        await tester.tap(find.byKey(_importActionKey));
        await tester.pump();

        await _pumpUntil(
          tester,
          () =>
              find.byKey(_editorScreenKey).evaluate().isNotEmpty ||
              find.byKey(_importFailureKey).evaluate().isNotEmpty,
          timeout: const Duration(seconds: 600),
          reason: 'no editor route or rejection after the armed import',
        );
        if (find.byKey(_importFailureKey).evaluate().isNotEmpty) {
          final String text = _failureText(tester);
          _marker('IMPORT_REJECTED:${form.id}');
          fail('the corpus form ${form.id} was rejected: $text');
        }
        final DateTime editorReady = DateTime.now();
        final EditorScreenState state = tester.state<EditorScreenState>(
          find.byType(EditorScreen),
        );

        await _waitForAnalysisTerminal(tester, state, form.id);
        final DateTime analysisDone = DateTime.now();
        final core.RevisionContent content = state.content!;
        if (content.pageCount != form.pageCount) {
          fail(
            'page count mismatch for ${form.id}: '
            '${content.pageCount} != ${form.pageCount}',
          );
        }
        if (content.pages.length != form.pageCount) {
          fail('page list length mismatch for ${form.id}');
        }
        final List<int> incompletePages = <int>[
          for (final core.Page page in content.pages)
            if (page.analysis != core.AnalysisState.complete) page.index,
        ];
        if (incompletePages.isNotEmpty) {
          _marker('PAGES_INCOMPLETE:${form.id}:${incompletePages.join(",")}');
          fail(
            'the analysis for ${form.id} left '
            '${incompletePages.length} page(s) incomplete',
          );
        }
        final EditorScreen editor = tester.widget<EditorScreen>(
          find.byType(EditorScreen),
        );
        final String documentId = editor.source.documentId;
        final String sourceId = editor.source.sourceId;
        final double pageWidthPt =
            content.pages.first.geometry.displaySize.width;
        final double pageHeightPt =
            content.pages.first.geometry.displaySize.height;

        final DateTime ocrStart = DateTime.now();
        final Map<String, Object?> ocrControl = await _ocrControl(
          pdf,
          sourceId: sourceId,
          pageWidthPt: pageWidthPt,
          pageHeightPt: pageHeightPt,
          formId: form.id,
        );
        final DateTime ocrDone = DateTime.now();
        final Map<String, Object?> memoryAfter = _processMemory();
        _marker('OCR_PAGES:${form.id}:${productionOcrPages.length}');

        final Map<String, Object?> productionOcr = <String, Object?>{
          'source': 'production-analysis-_OcrStage',
          'pages': <Map<String, Object?>>[
            for (int pageIndex = 0; pageIndex < form.pageCount; pageIndex++)
              if (productionOcrPages[pageIndex] != null)
                productionOcrPages[pageIndex]!,
          ],
        };

        final Map<String, Object?> record = <String, Object?>{
          'schemaVersion': 1,
          'kind': 'fex-de-corpus-form-prediction',
          'task': 'FEX-DE-CROSSFORM-HARNESS',
          'evidenceClass': 'EMULATOR',
          'corpusVersion': corpus.version,
          'generatedAtUtc': DateTime.now().toUtc().toIso8601String(),
          'engine': 'mlkit-latin-bundled-v1',
          'runner': <String, Object?>{
            'kind': 'android-integration-test',
            'test': 'integration_test/android_corpus_recognition_test.dart',
            'device': Platform.operatingSystemVersion,
          },
          'form': <String, Object?>{
            'id': form.id,
            'family': form.family,
            'split': form.split,
            'displayName': form.displayName,
            'selectionIndex': index,
            'selectionCount': forms.length,
          },
          'source': <String, Object?>{
            'documentId': documentId,
            'sourceId': sourceId,
            'sha256': pdfSha256,
            'sizeBytes': pdf.length,
            'pageCount': form.pageCount,
          },
          'content': content.toJson(),
          'ocrControl': ocrControl,
          if (_captureProductionOcr) 'productionOcr': productionOcr,
          'timing': <String, Object?>{
            'importMs': editorReady.difference(importStart).inMilliseconds,
            'analysisMs': analysisDone.difference(editorReady).inMilliseconds,
            'productionAnalysisMs': state.analysisElapsedMs,
            'ocrControlMs': ocrDone.difference(ocrStart).inMilliseconds,
            'totalMs': ocrDone.difference(formStart).inMilliseconds,
          },
          'memory': <String, Object?>{
            'before': memoryBefore,
            'after': memoryAfter,
          },
        };
        final File recordFile = File('${output.path}/${form.id}.json');
        recordFile.writeAsStringSync(
          '${const JsonEncoder.withIndent('  ').convert(record)}\n',
          flush: true,
        );
        _marker(
          'FORM_READY:${form.id}:PAGES=${content.pageCount}:'
          'SUGGESTIONS=${content.suggestions.length}:'
          'MS=${ocrDone.difference(formStart).inMilliseconds}',
        );

        // Close the editor through the production back control. The app runs
        // in German, so the implicit AppBar leading has the localized
        // "Zurück" tooltip and `WidgetTester.pageBack` (which looks for the
        // English "Back" tooltip) cannot find it. The editor route has no
        // unsaved-changes guard: the analysis autosave has already been
        // verified before FORM_READY, so this pop discards no user data.
        final Finder backButton = find.byType(BackButton);
        expect(
          backButton,
          findsOneWidget,
          reason: 'one production back control for ${form.id}',
        );
        await tester.tap(backButton);
        await tester.pump();
        await _pumpUntil(
          tester,
          () =>
              find.byKey(_startScreenKey).evaluate().isNotEmpty &&
              find.byType(StoredItemsView).evaluate().isNotEmpty &&
              _startDocumentCount(tester) == index + 1,
          timeout: const Duration(seconds: 120),
          reason:
              'the start surface did not list ${index + 1} document(s) '
              'after ${form.id} closed',
        );
        _marker(
          'BACK_TO_START:${form.id}:DOCUMENTS=${_startDocumentCount(tester)}',
        );
      }
      expect(
        _startDocumentCount(tester),
        forms.length,
        reason: 'every processed form must remain listed on the start surface',
      );
      _marker('START_FORMS:${forms.length}');
    } finally {
      if (hookArmed) {
        try {
          await _clearHook();
        } on PlatformException {
          // The engine may already be detached; the driver clears app data.
        }
      }
    }

    _marker('OUTPUT_READY');
    await _waitForOutputPickup();
    _marker('OUTPUT_PICKUP_ACKED');
  });
}
