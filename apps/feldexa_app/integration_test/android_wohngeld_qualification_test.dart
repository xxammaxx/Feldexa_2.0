// T403 — real Wohngeld form OCR qualification on the Android production path.
//
// Run only through the host driver, which stages the device-owned source, binds
// the emulator, picks the run file and the exported artifact up while the app is
// still installed, and scores the result:
//
//   tools/android/t403_drive_wohngeld_qualification.sh
//
// What this test executes on `emulator-5554`:
//   * the real production import (debug-only `de.feldexa/test.import` armFile
//     hook, production picker replacement, real preflight, real encrypted
//     staging and verified commit) of the 8-page official Wohngeld form;
//   * the production editor analysis on every page: one RGBA render per page,
//     the adaptive field mask and the colour-agnostic detector, the derived
//     text mask, the real bundled ML Kit OCR, FieldTyping and the assembly;
//   * a separate ML Kit control recognizer on page 0's full-page gray8 render,
//     so the host can measure raw German OCR quality against the PDF text layer
//     independently of the production field labels;
//   * production review/fill commands for the detected text, date and number
//     fields, and one production PDF export of the live revision;
//   * the full persisted analysis content is written to an app-private run file
//     for the host scorer. Recognized text is never written to a log.
//
// Evidence class is `EMULATOR` for every run-file section. A missing staging
// directory, a missing device, an import rejection, an analysis failure, a
// missing field, a failed export, or a missing host acknowledgement fails the
// test; nothing is silently skipped.
//
// ignore_for_file: depend_on_referenced_packages, implementation_imports

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:feldexa_adapters_android/feldexa_adapters_android.dart';
import 'package:feldexa_app/features/editor/editor_runtime.dart';
import 'package:feldexa_app/features/editor/editor_screen.dart';
import 'package:feldexa_app/features/export/export_controller.dart';
import 'package:feldexa_app/features/start/stored_items.dart';
import 'package:feldexa_app/main.dart' as app;
import 'package:feldexa_application/src/recognition/ocr_label_debug.dart';
import 'package:feldexa_application/src/review/confirm_suggestion.dart'
    as review;
import 'package:feldexa_application/src/review/set_value.dart' as value_edit;
import 'package:feldexa_core/feldexa_core.dart' as core;
import 'package:feldexa_export/feldexa_export.dart';
import 'package:feldexa_ports/feldexa_ports.dart';
import 'package:flutter/material.dart' hide PageView;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Host-owned input staging directory prepared by the driver.
const String _staging = '/data/local/tmp/t403-fixtures';

/// App-private output directory the host driver pulls while the test runs.
const String _outputDirName = 't403-output';

/// Fixed recognition identities. `sourceId` must be a UUIDv4 for the ports.
const String _sourceId = '7d0f8b1c-3a2e-4f66-9c15-6b0e2d4a8f31';
const String _language = 'de';

const String _fixtureBase = 'Wohngeldantrag';
const String _pdfHeader = '%PDF-';
const String _acroFormToken = '/AcroForm';
const String _widgetToken = '/Widget';
const String _textFieldToken = '/FT /Tx';

const String _platformChannelName = 'de.feldexa/platform';
const MethodChannel _testHooks = MethodChannel('de.feldexa/test.import');
const MethodChannel _platform = MethodChannel(_platformChannelName);

const ValueKey<String> _startScreenKey = ValueKey<String>('start-screen');
const ValueKey<String> _editorScreenKey = ValueKey<String>('editor-screen');
const ValueKey<String> _importActionKey = ValueKey<String>('import-action');
const ValueKey<String> _importFailureKey = ValueKey<String>('import-failure');

void _marker(String phase) {
  debugPrint('T403_$phase');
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
) async {
  final DateTime deadline = DateTime.now().add(
    editorAnalysisTimeout + const Duration(minutes: 2),
  );
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await tester.pump();
    final String? key = state.analysisStateKey;
    if (key == editorAnalysisReadyKey || key == editorAnalysisSkippedKey) {
      return;
    }
    if (key == editorAnalysisFailedKey) {
      final String? detail = state.analysisStateKey;
      fail('the Wohngeld analysis reached analysis-failed ($detail)');
    }
  }
  fail('the Wohngeld analysis did not reach a terminal state before the bound');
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

EditorRuntime _liveRuntime(WidgetTester tester) =>
    tester.widget<EditorScreen>(find.byType(EditorScreen)).runtime;

core.FieldSuggestion? _firstSuggestion(
  List<core.FieldSuggestion> suggestions,
  bool Function(core.FieldSuggestion) predicate,
) {
  for (final core.FieldSuggestion suggestion in suggestions) {
    if (suggestion.resolution == core.SuggestionResolution.unresolved &&
        predicate(suggestion)) {
      return suggestion;
    }
  }
  return null;
}

String _fold(String value) {
  return value
      .toLowerCase()
      .replaceAll('ä', 'ae')
      .replaceAll('ö', 'oe')
      .replaceAll('ü', 'ue')
      .replaceAll('ß', 'ss');
}

/// Captures one full-page ML Kit control recognition on page 0.
///
/// This is a separate OCR execution through the same production adapter; it is
/// labelled as a control measurement, never as the production analysis result.
/// The run file keeps the raw lines, so the host scorer can compare them with
/// the PDF text layer. The lines never reach a log.
Future<Map<String, Object?>> _ocrControl(Uint8List pdf) => _ocrPage(pdf, 0);

/// One controlled ML Kit recognition on a production raster. Lab evidence
/// only; it never feeds the analysis or the export.
Future<Map<String, Object?>> _ocrPage(Uint8List pdf, int pageIndex) async {
  final AndroidPdfrxRasterClient raster = AndroidPdfrxRasterClient(
    sourceBytes: (String _) async => pdf,
  );
  final AndroidOcrClient ocr = AndroidOcrClient();
  try {
    final RasterImage image = await raster.renderPage(
      RasterRequest(
        sourceId: _sourceId,
        pageIndex: pageIndex,
        scale: 200 / 72.0,
        format: RasterFormat.gray8,
      ),
    );
    final List<OcrBlock> blocks = await ocr.recognize(
      OcrRequest(
        image: image,
        pageIndex: pageIndex,
        languageHint: _language,
        pageWidthPt: 595.32,
        pageHeightPt: 841.92,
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
    _marker('OCR_CONTROL:PAGE=$pageIndex:LINES=${lines.length}');
    return <String, Object?>{
      'pageIndex': pageIndex,
      'dpi': 200,
      'source': 'production-raster-port+production-mlkit-control',
      'lines': lines,
    };
  } finally {
    await ocr.dispose();
    await raster.evict(_sourceId);
  }
}

Future<Map<String, Object?>> _ocrDiagnostics(
  Uint8List pdf,
  int pageCount,
) async {
  final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
  for (int index = 0; index < pageCount; index++) {
    pages.add(await _ocrPage(pdf, index));
  }
  return <String, Object?>{
    'dpi': 200,
    'source': 'production-raster-port+production-mlkit-control',
    'pages': pages,
  };
}

/// Compares the exact production OCR input of page 3 with a direct gray8
/// render at the same scale.
///
/// Both images come from the same PDFium page and the same 200 dpi scale; the
/// production path renders RGBA and converts with the Rec. 601 integer
/// luminance, the control renders gray8 in the adapter. A large difference
/// would make the OCR input, not the typing, the first loss point.
Future<Map<String, Object?>> _compareOcrInputs(
  Uint8List pdf,
  Uint8List production,
  Map<String, Object?> productionInput,
) async {
  final AndroidPdfrxRasterClient raster = AndroidPdfrxRasterClient(
    sourceBytes: (String _) async => pdf,
  );
  try {
    final RasterImage control = await raster.renderPage(
      RasterRequest(
        sourceId: _sourceId,
        pageIndex: 3,
        scale: 200 / 72.0,
        format: RasterFormat.gray8,
      ),
    );
    final int count = control.bytes.length < production.length
        ? control.bytes.length
        : production.length;
    int differing = 0;
    int totalAbs = 0;
    int maxAbs = 0;
    for (int index = 0; index < count; index++) {
      final int diff = (control.bytes[index] - production[index]).abs();
      if (diff != 0) {
        differing++;
        totalAbs += diff;
        if (diff > maxAbs) {
          maxAbs = diff;
        }
      }
    }
    return <String, Object?>{
      'pageIndex': 3,
      'controlWidth': control.width,
      'controlHeight': control.height,
      'controlByteLength': control.bytes.length,
      'productionWidth': productionInput['width'],
      'productionHeight': productionInput['height'],
      'productionByteLength': production.length,
      'comparedBytes': count,
      'differingBytes': differing,
      'meanAbsDiffOnDiffering': differing == 0 ? 0 : totalAbs / differing,
      'maxAbsDiff': maxAbs,
    };
  } finally {
    await raster.evict(_sourceId);
  }
}

Future<Uint8List> _readArtifactBytesAsync(String artifactId) async {
  final Object? raw = await _platform.invokeMethod<Object?>(
    'export.readArtifact',
    <String, Object?>{'schemaVersion': 1, 'artifactId': artifactId},
  );
  final Object? value = androidEnvelopeValue(
    raw,
    method: 'export.readArtifact',
  );
  final Uint8List? bytes = androidBytes(value);
  if (bytes == null || bytes.isEmpty) {
    fail('export.readArtifact returned no artifact bytes');
  }
  return bytes;
}

int _indexOfBytes(Uint8List haystack, List<int> needle) {
  if (needle.isEmpty || haystack.length < needle.length) {
    return -1;
  }
  for (int index = 0; index <= haystack.length - needle.length; index++) {
    bool matches = true;
    for (int offset = 0; offset < needle.length; offset++) {
      if (haystack[index + offset] != needle[offset]) {
        matches = false;
        break;
      }
    }
    if (matches) {
      return index;
    }
  }
  return -1;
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
  final DateTime deadline = phaseStart.add(const Duration(minutes: 5));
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

String _failureText(WidgetTester tester) {
  final Finder notice = find.byKey(_importFailureKey);
  final Iterable<Text> texts = tester.widgetList<Text>(
    find.descendant(of: notice, matching: find.byType(Text)),
  );
  return texts.map((Text text) => text.data ?? '').join(' | ');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Wohngeld form recognition, review, fill and export', (
    WidgetTester tester,
  ) async {
    // --- Fixture identity ---------------------------------------------------
    final Directory staging = Directory(_staging);
    expect(
      staging.existsSync(),
      isTrue,
      reason: 'host driver must stage the T403 fixtures',
    );
    final File pdfFile = File('$_staging/$_fixtureBase.pdf');
    expect(pdfFile.existsSync(), isTrue);
    final Uint8List pdf = pdfFile.readAsBytesSync();
    final Map<String, Object?> manifest = jsonDecode(
      File('$_staging/t403-manifest.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final String pdfSha256 = crypto.sha256.convert(pdf).toString();
    expect(pdfSha256, manifest['sha256']);
    expect(pdf.length, manifest['sizeBytes']);
    final int pageCount = manifest['pageCount']! as int;
    expect(pageCount, 8);
    _marker('FIXTURE_VERIFIED:PAGES=$pageCount:SHA256_MATCH=1');

    // Test-only production OCR label capture. The sink is null in every normal
    // run; this test installs it before the analysis starts and writes the
    // observations into its own run file.
    final Map<int, Map<String, Object?>> productionOcrPages =
        <int, Map<String, Object?>>{};
    Uint8List? productionOcrInputPage3;
    debugOcrLabelSink = (DebugOcrLabelPage page) {
      productionOcrPages[page.pageIndex] = <String, Object?>{
        'pageIndex': page.pageIndex,
        'ocrUsed': page.ocrUsed,
        'ocrInput': page.ocrInput,
        'labels': page.labels,
        'candidates': page.candidates,
      };
      if (page.pageIndex == 3) {
        productionOcrInputPage3 = page.ocrInputBytes;
      }
    };

    // --- Production import and analysis ------------------------------------
    await app.main();
    await _pumpUntil(
      tester,
      () =>
          find.byKey(_startScreenKey).evaluate().isNotEmpty &&
          find.byType(StoredItemsView).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 300),
      reason: 'the German start surface and stored list did not appear',
    );
    _marker('START_LIST_READY');

    bool hookArmed = false;
    try {
      await _armFile(pdfFile, displayName: '$_fixtureBase.pdf');
      hookArmed = true;
      _marker('IMPORT_ARMED');
      await tester.tap(find.byKey(_importActionKey));
      await tester.pump();

      await _pumpUntil(
        tester,
        () =>
            find.byKey(_editorScreenKey).evaluate().isNotEmpty ||
            find.byKey(_importFailureKey).evaluate().isNotEmpty,
        timeout: const Duration(seconds: 300),
        reason: 'no editor route or rejection after the armed import',
      );
      if (find.byKey(_importFailureKey).evaluate().isNotEmpty) {
        final String text = _failureText(tester);
        _marker('IMPORT_REJECTED:TEXT=$text');
        fail('the Wohngeld form was rejected: $text');
      }
      final EditorScreenState state = tester.state<EditorScreenState>(
        find.byType(EditorScreen),
      );
      _marker('EDITOR_READY');

      await _waitForAnalysisTerminal(tester, state);
      final core.RevisionContent content = state.content!;
      expect(content.pageCount, pageCount);
      final int suggestionCount = content.suggestions.length;
      expect(
        suggestionCount,
        greaterThan(0),
        reason: 'the Wohngeld analysis must offer fields',
      );
      final int ocrUsed = content.suggestions
          .where((core.FieldSuggestion s) => s.evidence.ocrUsed)
          .length;
      final int labeled = content.suggestions
          .where((core.FieldSuggestion s) => s.labelText != null)
          .length;
      _marker(
        'ANALYSIS_READY:PAGES=${content.pageCount}:'
        'SUGGESTIONS=$suggestionCount:LABELED=$labeled:OCR_USED=$ocrUsed',
      );

      final String documentId = tester
          .widget<EditorScreen>(find.byType(EditorScreen))
          .source
          .documentId;

      // --- ML Kit control recognition --------------------------------------
      final Map<String, Object?> ocrControl = await _ocrControl(pdf);
      expect((ocrControl['lines']! as List<Object?>).isNotEmpty, isTrue);
      final Map<String, Object?> ocrDiagnostics = await _ocrDiagnostics(
        pdf,
        pageCount,
      );
      Map<String, Object?>? ocrInputComparison;
      final Uint8List? productionInput = productionOcrInputPage3;
      final Map<String, Object?>? productionPage3 = productionOcrPages[3];
      if (productionInput != null && productionPage3 != null) {
        final Map<String, Object?> input =
            productionPage3['ocrInput']! as Map<String, Object?>;
        ocrInputComparison = await _compareOcrInputs(
          pdf,
          productionInput,
          input,
        );
        _marker(
          'PRODUCTION_OCR_INPUT:PAGE=4:'
          'DIFFERING=${ocrInputComparison['differingBytes']}:'
          'MAX=${ocrInputComparison['maxAbsDiff']}',
        );
      }
      final Map<String, Object?> productionOcr = <String, Object?>{
        'source': 'production-analysis-_OcrStage',
        'pages': <Map<String, Object?>>[
          for (int index = 0; index < pageCount; index++)
            if (productionOcrPages[index] != null) productionOcrPages[index]!,
        ],
        'inputComparison': ocrInputComparison,
      };

      // Persist the analysis before the review/fill/export legs so a failing
      // later leg still leaves the recognized field inventory for the host
      // scorer. The final run file replaces this diagnostic snapshot.
      final Directory analysisOutput = Directory(
        '${Directory.systemTemp.path}/$_outputDirName',
      )..createSync(recursive: true);
      _marker('OUTPUT_PATH=${analysisOutput.path}');
      final Map<String, Object?> analysisSnapshot = <String, Object?>{
        'schemaVersion': 1,
        'suiteId': 'wohngeld-mz-2023',
        'fixtureId': 'wohngeldantrag-mz',
        'fixtureSha256': pdfSha256,
        'fixtureSizeBytes': pdf.length,
        'engine': 'mlkit-latin-bundled-v1',
        'evidenceClass': 'EMULATOR',
        'runner': <String, Object?>{
          'kind': 'android-integration-test',
          'test': 'integration_test/android_wohngeld_qualification_test.dart',
          'device': Platform.operatingSystemVersion,
        },
        'generatedAtUtc': DateTime.now().toUtc().toIso8601String(),
        'source': <String, Object?>{
          'documentId': documentId,
          'sourceSha256': pdfSha256,
          'sizeBytes': pdf.length,
          'pageCount': pageCount,
        },
        'content': state.content!.toJson(),
        'ocrControl': ocrControl,
        'ocrDiagnostics': ocrDiagnostics,
        'productionOcr': productionOcr,
        'filledTypes': <String>[],
        'textLeg': null,
        'dateLeg': null,
        'numberLeg': null,
        'checkboxLeg': null,
        'export': null,
      };
      File('${analysisOutput.path}/wohngeld-analysis.json').writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(analysisSnapshot)}\n',
        flush: true,
      );
      _marker('ANALYSIS_RUN_WRITTEN');

      // --- Production review/fill (pure in-memory commands) ----------------
      // The same production review commands build the filled revision in
      // memory. The durable store commit follows below, through the same
      // production client, because the 302-suggestion revision is exactly the
      // aggregate whose operation result T403 A3 lost.
      final List<core.FieldSuggestion> suggestions = content.suggestions.toList(
        growable: false,
      );
      final EditorRuntime runtime = _liveRuntime(tester);
      final DateTime now = runtime.clock.nowUtc().toUtc();
      core.RevisionContent filledContent = content;
      final List<String> filledTypes = <String>[];
      core.ConfirmedField? textField;
      String? textValue;
      Map<String, Object?>? dateLeg;
      Map<String, Object?>? numberLeg;
      Map<String, Object?>? checkboxLeg;

      core.ConfirmedField confirmInMemory(core.FieldSuggestion suggestion) {
        final String raw =
            (suggestion.labelText ?? 'Feld ${filledContent.fields.length + 1}')
                .trim();
        final String label = String.fromCharCodes(raw.runes.take(120));
        final review.SuggestionReviewChange change = review.confirmSuggestion(
          filledContent,
          suggestion.id,
          runtime.ids.newId(),
          label,
          now,
        );
        filledContent = change.content;
        return change.confirmedField!;
      }

      void setValue(core.ConfirmedField field, core.FieldValue value) {
        filledContent = value_edit
            .setFieldValue(
              filledContent,
              field.id,
              value: value,
              lastEditedAt: now,
            )
            .content;
      }

      final core.FieldSuggestion? textSuggestion = _firstSuggestion(
        suggestions,
        (core.FieldSuggestion s) =>
            s.proposedType == core.FieldType.text &&
            s.labelText != null &&
            s.rect.width >= 70,
      );
      final core.FieldSuggestion? dateSuggestion = _firstSuggestion(
        suggestions,
        (core.FieldSuggestion s) =>
            s.proposedType == core.FieldType.date && s.labelText != null,
      );
      final core.FieldSuggestion? numberSuggestion = _firstSuggestion(
        suggestions,
        (core.FieldSuggestion s) =>
            s.proposedType == core.FieldType.number && s.rect.width >= 60,
      );
      final core.FieldSuggestion? checkboxSuggestion = _firstSuggestion(
        suggestions,
        (core.FieldSuggestion s) =>
            s.proposedType == core.FieldType.checkbox &&
            s.labelText != null &&
            _fold(s.labelText!) == 'ja',
      );

      if (textSuggestion != null) {
        textField = confirmInMemory(textSuggestion);
        textValue = 'Müller';
        setValue(textField, core.TextValue(text: textValue, lastEditedAt: now));
        filledTypes.add('text');
        _marker(
          'TEXT_FILLED:PAGE=${textField.pageIndex + 1}:'
          'W_MPT=${(textField.rect.width * 1000).round()}',
        );
      }
      if (dateSuggestion != null) {
        final core.ConfirmedField field = confirmInMemory(dateSuggestion);
        setValue(
          field,
          core.DateValue(canonical: '2025-12-24', lastEditedAt: now),
        );
        filledTypes.add('date');
        dateLeg = <String, Object?>{
          'label': field.label,
          'pageIndex': field.pageIndex,
          'rect': <String, Object?>{
            'x': field.rect.left,
            'y': field.rect.top,
            'width': field.rect.width,
            'height': field.rect.height,
          },
          'value': '24.12.2025',
        };
        _marker('DATE_FILLED:PAGE=${field.pageIndex + 1}');
      }
      if (numberSuggestion != null) {
        final core.ConfirmedField field = confirmInMemory(numberSuggestion);
        setValue(
          field,
          core.NumberValue(
            canonical: '1234.56',
            rawGerman: '1234,56',
            lastEditedAt: now,
          ),
        );
        filledTypes.add('number');
        numberLeg = <String, Object?>{
          'label': field.label,
          'pageIndex': field.pageIndex,
          'rect': <String, Object?>{
            'x': field.rect.left,
            'y': field.rect.top,
            'width': field.rect.width,
            'height': field.rect.height,
          },
          'value': '1234,56',
        };
        _marker('NUMBER_FILLED:PAGE=${field.pageIndex + 1}');
      }
      if (checkboxSuggestion != null) {
        final core.ConfirmedField field = confirmInMemory(checkboxSuggestion);
        setValue(field, core.CheckboxValue(checked: true, lastEditedAt: now));
        filledTypes.add('checkbox');
        checkboxLeg = <String, Object?>{
          'label': field.label,
          'pageIndex': field.pageIndex,
          'rect': <String, Object?>{
            'x': field.rect.left,
            'y': field.rect.top,
            'width': field.rect.width,
            'height': field.rect.height,
          },
          'checked': true,
        };
        _marker('CHECKBOX_FILLED:PAGE=${field.pageIndex + 1}');
      }
      expect(
        filledTypes,
        containsAll(<String>['text', 'date']),
        reason: 'the text and date legs are mandatory for the qualification',
      );
      _marker('FILL_COMPLETE:FIELDS=${filledTypes.length}');

      // --- Production store commit -----------------------------------------
      // T403 A3 regression on the real device: the control OCR above created a
      // second operation client. Before the shared result stream fix, this
      // commit's terminal result was delivered to that newer client and this
      // future never completed; the acknowledged start reply is not a commit.
      final StoredMeta committed = await runtime.saveRevision(
        SaveRevisionRequest(
          documentId: documentId,
          expectedHead: state.headRevisionId,
          content: filledContent,
          kind: core.RevisionKind.autosave,
        ),
      );
      expect(committed.id, documentId);
      expect(committed.readable, isTrue);
      expect(committed.latestRevisionId, isNotNull);
      expect(committed.latestRevisionId, isNot(state.headRevisionId));
      _marker(
        'STORE_COMMIT_OK:FIELDS=${filledContent.fields.length}:'
        'SUGGESTIONS=${filledContent.suggestions.length}',
      );

      // --- Production PDF export -------------------------------------------
      final LoadedDocument loaded = await runtime.loadDocument(documentId);
      final String? revisionId = loaded.meta.latestRevisionId;
      expect(revisionId, isNotNull);
      final ExportController controller = ExportController(
        exportPort: runtime.export,
        clock: runtime.clock,
        metrics: await loadExportFontMetrics(),
        evidenceClass: editorEvidenceClass(),
      );
      final ExportPreparation preparation = controller.prepare(
        loaded,
        content: filledContent,
        revisionId: revisionId,
      );
      expect(preparation, isA<ExportPreparationReady>());
      final ExportAttempt attempt = await controller.run(
        preparation as ExportPreparationReady,
      );
      expect(attempt, isA<ExportAttemptSucceeded>());
      final ExportArtifact artifact =
          (attempt as ExportAttemptSucceeded).artifact;
      expect(artifact.state, ExportArtifactState.succeeded);
      expect(artifact.byteSize, isNotNull);
      expect(artifact.byteSize! > 0, isTrue);
      expect(artifact.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(artifact.pageCount, pageCount);
      final ArtifactVerification verification = artifact.verification!;
      expect(verification.pageCountMatches, isTrue);
      expect(verification.mediaBoxesMatch, isTrue);
      expect(verification.fontGlyphsPresent, isTrue);
      expect(verification.noInteractiveFields, isTrue);
      expect(verification.overlayBoundsWithinPage, isTrue);
      expect(verification.allChecksPassed, isTrue);
      _marker(
        'EXPORT_VERIFIED:PAGES=${artifact.pageCount}:'
        'BYTES_GT_0=1:ALL_CHECKS_PASSED=1',
      );

      final Uint8List artifactBytes = await _readArtifactBytesAsync(
        artifact.id,
      );
      expect(artifactBytes.length, artifact.byteSize);
      expect(crypto.sha256.convert(artifactBytes).toString(), artifact.sha256);
      expect(
        String.fromCharCodes(artifactBytes.take(_pdfHeader.length)),
        _pdfHeader,
      );
      expect(
        _indexOfBytes(artifactBytes, _acroFormToken.codeUnits),
        -1,
        reason: 'a flattened product must carry no AcroForm',
      );
      expect(
        _indexOfBytes(artifactBytes, _widgetToken.codeUnits),
        -1,
        reason: 'a flattened product must carry no widget annotation',
      );
      expect(
        _indexOfBytes(artifactBytes, _textFieldToken.codeUnits),
        -1,
        reason: 'a flattened product must carry no text form field',
      );
      _marker(
        'ARTIFACT_TOKENS:ACROFORM=0:WIDGET=0:FT_TX=0:BYTES=${artifactBytes.length}',
      );

      // --- Run file for the host scorer ------------------------------------
      final Directory output = Directory(
        '${Directory.systemTemp.path}/$_outputDirName',
      )..createSync(recursive: true);
      _marker('OUTPUT_PATH=${output.path}');
      File('${output.path}/wohngeld-export.pdf')
          .writeAsBytesSync(artifactBytes, flush: true);
      _marker(
        'ARTIFACT_STORED:BYTES=${artifactBytes.length}:'
        'SHA256=${artifact.sha256}',
      );

      final Map<String, Object?> sourceRef = <String, Object?>{
        'documentId': documentId,
        'sourceSha256': pdfSha256,
        'sizeBytes': pdf.length,
        'pageCount': pageCount,
      };
      final Map<String, Object?> run = <String, Object?>{
        'schemaVersion': 1,
        'suiteId': 'wohngeld-mz-2023',
        'fixtureId': 'wohngeldantrag-mz',
        'fixtureSha256': pdfSha256,
        'fixtureSizeBytes': pdf.length,
        'engine': 'mlkit-latin-bundled-v1',
        'evidenceClass': 'EMULATOR',
        'runner': <String, Object?>{
          'kind': 'android-integration-test',
          'test': 'integration_test/android_wohngeld_qualification_test.dart',
          'device': Platform.operatingSystemVersion,
        },
        'generatedAtUtc': DateTime.now().toUtc().toIso8601String(),
        'source': sourceRef,
        'content': state.content!.toJson(),
        'ocrControl': ocrControl,
        'ocrDiagnostics': ocrDiagnostics,
        'productionOcr': productionOcr,
        'filledTypes': filledTypes,
        'textLeg': textField == null
            ? null
            : <String, Object?>{
                'label': textField.label,
                'pageIndex': textField.pageIndex,
                'rect': <String, Object?>{
                  'x': textField.rect.left,
                  'y': textField.rect.top,
                  'width': textField.rect.width,
                  'height': textField.rect.height,
                },
                'value': textValue,
              },
        'dateLeg': dateLeg,
        'numberLeg': numberLeg,
        'checkboxLeg': checkboxLeg,
        'export': <String, Object?>{
          'artifactSha256': artifact.sha256,
          'byteSize': artifact.byteSize,
          'pageCount': artifact.pageCount,
          'verification': <String, Object?>{
            'pageCountMatches': verification.pageCountMatches,
            'mediaBoxesMatch': verification.mediaBoxesMatch,
            'fontGlyphsPresent': verification.fontGlyphsPresent,
            'noInteractiveFields': verification.noInteractiveFields,
            'overlayBoundsWithinPage': verification.overlayBoundsWithinPage,
            'allChecksPassed': verification.allChecksPassed,
          },
        },
      };
      File('${output.path}/wohngeld-run.json').writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(run)}\n',
        flush: true,
      );
      _marker('RUN_FILE_WRITTEN');
      await tester.pump();
      await _waitForOutputPickup();
      _marker('OUTPUT_PICKUP_ACKED');
    } finally {
      debugOcrLabelSink = null;
      if (hookArmed) {
        try {
          await _clearHook();
        } on PlatformException {
          // The engine may already be detached; the driver clears app data.
        }
      }
    }
  });
}
