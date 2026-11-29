// T117 follow-ups: source staging before createDocument and the loaded-version
// display after an SAVE-004 fallback.
//
// Evidence class NONE: host-VM tests only. The first test drives the real
// `AndroidStoreClient` through a fake method channel (an Android-shaped store:
// `createDocument` may only run after a verified `stageSource` receipt). The
// second drives the production start screen and simulated store; the stub
// latest pointer is a meta-only fact and never changes the verified head.

// The T117 use case has no public barrel file; these consumers import its
// stable source library deliberately, matching the production composition.
// ignore_for_file: implementation_imports

@TestOn('vm')
library;

import 'package:crypto/crypto.dart' as crypto;
import 'package:feldexa_adapters_android/feldexa_adapters_android.dart';
import 'package:feldexa_adapters_simulated/feldexa_adapters_simulated.dart';
import 'package:feldexa_app/features/editor/editor_runtime.dart';
import 'package:feldexa_app/features/editor/page_view.dart' as viewer;
import 'package:feldexa_app/features/start/import_runtime.dart';
import 'package:feldexa_app/features/start/start_screen.dart';
import 'package:feldexa_app/features/templates/use_template.dart';
import 'package:feldexa_app/l10n/app_localizations.dart';
import 'package:feldexa_application/src/recognition/raster_page_stage_runner.dart'
    show RecognitionExecution;
import 'package:feldexa_application/src/templates/template_versions.dart';
import 'package:feldexa_core/feldexa_core.dart' as core;
import 'package:feldexa_ports/feldexa_ports.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/editor_runtime_export_stub.dart';

const String _templateId = '123e4567-e89b-42d3-a456-426614174010';
const String _templateVersionId = '123e4567-e89b-42d3-a456-426614174011';
const String _documentId = '123e4567-e89b-42d3-a456-426614174020';
const String _revisionId = '123e4567-e89b-42d3-a456-426614174021';
const String _sourceId = '123e4567-e89b-42d3-a456-426614174001';
const String _importedSourceId = '123e4567-e89b-42d3-a456-426614174002';
final DateTime _at = DateTime.utc(2026, 11, 28, 12);
final Uint8List _sourceBytes = Uint8List.fromList(<int>[1, 2, 3, 4]);
final String _sourceSha = crypto.sha256.convert(_sourceBytes).toString();

final AppLocalizations _de = lookupAppLocalizations(const Locale('de'));

String _uuid(int value) =>
    '00000000-0000-4000-8000-${value.toString().padLeft(12, '0')}';

core.Page _page() => core.Page(
  index: 0,
  geometry: core.PageGeometry(mediaBox: core.Rect.fromLTWH(0, 0, 595, 842)),
);

core.SourceFileRef _source({
  String id = _sourceId,
  String sha256 = '',
  int sizeBytes = 4,
}) {
  return core.SourceFileRef(
    id: id,
    sha256: sha256.isEmpty ? _sourceSha : sha256,
    sizeBytes: sizeBytes,
    pageCount: 1,
    importedAt: _at,
  );
}

Map<String, Object?> _envelope(Map<String, Object?> data) {
  return <String, Object?>{'schemaVersion': 1, 'ok': true, 'data': data};
}

void main() {
  test('useTemplate stages the loaded template source on the Android channel '
      'before its single createDocument', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const MethodChannel channel = MethodChannel('de.feldexa/platform');
    final List<String> methods = <String>[];
    Map<Object?, Object?>? staged;
    Map<Object?, Object?>? created;
    final core.TemplateVersionPointer pointer = core.TemplateVersionPointer(
      versionId: _templateVersionId,
      versionNumber: 1,
      createdAt: _at,
    );
    final core.TemplateMeta meta = core.TemplateMeta(
      id: _templateId,
      title: 'Vorlage',
      createdAt: _at,
      updatedAt: _at,
      source: _source(),
      latestVersion: pointer,
      versions: <core.TemplateVersionPointer>[pointer],
    );
    final core.TemplateVersionContent content = core.TemplateVersionContent(
      pageSnapshot: <core.Page>[_page()],
      fieldOrder: const <String>[],
    );
    final Map<String, Object?> contentJson = content.toJson();
    final String versionSha = crypto.sha256
        .convert(core.canonicalJsonBytes(contentJson))
        .toString();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          methods.add(call.method);
          switch (call.method) {
            case 'store.loadTemplate':
              return _envelope(<String, Object?>{
                'meta': meta.toJson(),
                'version': contentJson,
                'head': <String, Object?>{
                  'revisionId': _templateVersionId,
                  'plaintextSha256': versionSha,
                  'committedAt': '2026-11-28T12:00:00.000Z',
                  'parentRevisionId': null,
                  'kind': 'explicit',
                  'history': <Object?>[],
                },
                'sourceBytes': _sourceBytes,
              });
            case 'store.stageSource':
              staged = call.arguments as Map<Object?, Object?>;
              return _envelope(<String, Object?>{
                'sourceId': _sourceId,
                'sha256': _sourceSha,
                'sizeBytes': _sourceBytes.length,
                'verified': true,
              });
            case 'store.createDocument':
              created = call.arguments as Map<Object?, Object?>;
              final Map<String, Object?> initial =
                  (created!['initialRevision']! as Map<Object?, Object?>)
                      .cast<String, Object?>();
              return _envelope(<String, Object?>{
                'id': _documentId,
                'kind': 'document',
                'title': 'Neues Dokument',
                'createdAt': '2026-11-28T12:00:00.000Z',
                'updatedAt': '2026-11-28T12:00:00.000Z',
                'latestRevisionId': initial['id'],
                'lastDurableAt': '2026-11-28T12:00:00.000Z',
                'readable': true,
                'unreadableReasonCode': null,
              });
          }
          fail('unexpected channel method ${call.method}');
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    final AndroidStoreClient client = AndroidStoreClient(channel: channel);
    final UseTemplateResult result = await useTemplate(
      store: client,
      sourceStaging: client,
      templateId: _templateId,
      documentId: _documentId,
      initialRevisionId: _revisionId,
      initialKind: core.RevisionKind.explicit,
      title: 'Neues Dokument',
      createdAt: _at,
      source: _source(),
    );

    expect(result.isSuccess, isTrue);
    expect(result.pinnedVersionNumber, 1);
    expect(methods, <String>[
      'store.loadTemplate',
      'store.stageSource',
      'store.createDocument',
    ]);
    expect(staged, isNotNull);
    expect(staged!['documentId'], _documentId);
    expect(staged!['sourceId'], _sourceId);
    expect(staged!['sha256'], _sourceSha);
    expect(staged!['bytes'], orderedEquals(_sourceBytes));
    expect(created, isNotNull);
    final Map<Object?, Object?> createdSource =
        created!['source']! as Map<Object?, Object?>;
    expect(createdSource['id'], _sourceId);
    expect(createdSource['sha256'], _sourceSha);
  });

  testWidgets(
    'the use-template sheet shows the loaded version when the latest pointer '
    'is stale (SAVE-004 fallback)',
    (WidgetTester tester) async {
      final SimulatedBackend backend = SimulatedBackend(
        context: SimulatedAdapterContext(),
      );
      final SimulatedSecureStoreAdapter store = SimulatedSecureStoreAdapter(
        backend: backend,
      );
      backend.stageSource(
        sourceId: _importedSourceId,
        fixture: SimulatedFixture(
          id: 'sf-t117-follow-up',
          role: SimulatedFixtureRole.editor,
          status: SimulatedFixtureStatus.valid,
          title: 'sf-t117-follow-up',
          displayName: 't117.pdf',
          bytes: _sourceBytes,
          sha256: _sourceSha,
          sizeBytes: _sourceBytes.length,
          pages: <SimulatedFixturePage>[
            SimulatedFixturePage(
              index: 0,
              widthPt: 595,
              heightPt: 842,
              rotation: 0,
            ),
          ],
          expectedOcr: const <SimulatedOcrPage>[],
          expectedErrorCode: null,
        ),
      );
      final StoredMeta created = await store.createTemplate(
        CreateTemplateRequest(
          title: 'Vorlage',
          source: _source(id: _importedSourceId),
          pages: <core.Page>[_page()],
          fieldOrder: const <String>[],
        ),
      );
      final SimulatedTemplateRecord record = backend.template(created.id)!;
      final SimulatedTemplateVersionRecord head =
          record.versions[record.head!]!;
      // A stale newest pointer: version 2 is listed with a newer number and a
      // later timestamp, but the verified head and the only version object
      // remain version 1. This is the SAVE-004 meta shape.
      final core.TemplateVersion stale = core.TemplateVersion(
        id: _uuid(99),
        templateId: created.id,
        versionNumber: 2,
        createdAt: head.version.createdAt.add(const Duration(seconds: 1)),
        fieldSnapshot: head.version.fieldSnapshot,
        pageSnapshot: head.version.pageSnapshot,
        sha256: head.version.sha256,
      );
      record.versions[stale.id] = SimulatedTemplateVersionRecord(
        version: stale,
        content: head.content,
        canonicalBytes: head.canonicalBytes,
        sha256: head.sha256,
      );
      final LoadedTemplate loaded = await store.loadTemplate(created.id);
      expect(loaded.template.meta.latestVersion.versionNumber, 2);
      expect(loaded.template.version.versionNumber, 1);

      final _RecordingStagingStore recorder = _RecordingStagingStore(store);
      final ImportRuntime runtime = ImportRuntime(
        importPort: _FakeImportPort(),
        readSourceBytes: (String _) async => null,
        store: recorder,
        editorRuntimeFactory: () => _TestEditorRuntime(recorder),
      );
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('de'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: StartScreen(
            importRuntimeFactory: () => runtime,
            pageRendererFactory: (Uint8List _) async => _FakeRenderer(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Finder entry = find.byKey(
        ValueKey<String>('stored-item-${created.id}'),
      );
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      // The start surface shows an indeterminate progress indicator while the
      // sheet is open, so pumpAndSettle would never settle; pump the route
      // transition explicitly.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text(_de.templateEditorVersionLabel(1)), findsOneWidget);
      expect(find.text(_de.templateEditorVersionLabel(2)), findsNothing);
      expect(tester.takeException(), isNull);

      // Cancel first: the sheet closes without any staging/create interaction
      // (the previous coverage of this path must not be lost to the confirm
      // test; the list's own loadTemplate call precedes the sheet).
      await tester.tap(
        find.byKey(const ValueKey<String>(useTemplateCancelKey)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.byKey(const ValueKey<String>(useTemplateSheetKey)),
        findsNothing,
      );
      expect(recorder.events, isEmpty);

      // Re-open the sheet and confirm the wiring/pin path.
      await tester.tap(entry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(
        find.byKey(const ValueKey<String>(useTemplateConfirmKey)),
      );
      // The start surface keeps an indeterminate progress indicator while the
      // editor route is open, so pump explicitly instead of pumpAndSettle.
      for (int i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.byKey(const ValueKey<String>(useTemplateSheetKey)),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      // Start-screen wiring: the capability is detected and staged before the
      // single createDocument. Without the pass-through the recorder would
      // see only 'create' (and this Android-shaped store fails that closed).
      expect(recorder.events, <String>['stage', 'create']);
      final List<SimulatedDocumentRecord> documents = backend.documents.values
          .toList();
      expect(documents, hasLength(1));
      final LoadedDocument derived = await store.loadDocument(
        documents.single.id,
      );
      final core.TemplateOrigin origin = derived.content.templateOrigin!;
      // The derived document pins the loaded/verified head (version 1), never
      // the stale newest pointer (version 2).
      expect(origin.templateVersionId, head.version.id);
      expect(origin.templateVersionNumber, 1);
      expect(origin.templateVersionId, isNot(stale.id));
    },
  );
}

/// Delegates every store call while recording the staging/create order.
///
/// It also behaves like an Android-shaped store: a create without a prior
/// staging call fails closed, so the start-screen composition itself (the
/// capability detection and `sourceStaging` pass-through) is part of what the
/// test proves rather than only the use case.
final class _RecordingStagingStore
    implements SecureStorePort, SourceStagingPort {
  _RecordingStagingStore(this._delegate);

  final SecureStorePort _delegate;
  final List<String> events = <String>[];
  bool _staged = false;

  @override
  CapabilityDescriptor get descriptor => _delegate.descriptor;

  @override
  Future<void> stageSource({
    required String documentId,
    required String sourceId,
    required Uint8List bytes,
    required String sha256,
  }) async {
    await (_delegate as SourceStagingPort).stageSource(
      documentId: documentId,
      sourceId: sourceId,
      bytes: bytes,
      sha256: sha256,
    );
    events.add('stage');
    _staged = true;
  }

  @override
  Future<StoredMeta> createDocument(CreateDocumentRequest request) {
    events.add('create');
    if (!_staged) {
      throw StateError('createDocument before any stageSource');
    }
    return _delegate.createDocument(request);
  }

  @override
  Future<StoredMeta> createTemplate(CreateTemplateRequest request) =>
      _delegate.createTemplate(request);

  @override
  Future<void> delete(
    StoreKind kind,
    String id,
    DeleteConfirmation confirmation,
  ) => _delegate.delete(kind, id, confirmation);

  @override
  Future<List<StoredMeta>> list(StoreKind kind) => _delegate.list(kind);

  @override
  Future<LoadedDocument> loadDocument(String documentId) =>
      _delegate.loadDocument(documentId);

  @override
  Future<LoadedTemplate> loadTemplate(String templateId, {String? versionId}) =>
      _delegate.loadTemplate(templateId, versionId: versionId);

  @override
  Future<Uint8List> readSignature(String documentId, String assetId) =>
      _delegate.readSignature(documentId, assetId);

  @override
  Future<RecoveryStamp> recoveryStamp(String id, StoreKind kind) =>
      _delegate.recoveryStamp(id, kind);

  @override
  Future<StoredMeta> saveRevision(SaveRevisionRequest request) =>
      _delegate.saveRevision(request);

  @override
  Future<StoredMeta> saveTemplateVersion(SaveTemplateVersionRequest request) =>
      _delegate.saveTemplateVersion(request);

  @override
  Future<StoreStatus> status() => _delegate.status();

  @override
  Future<void> writeSignature(WriteSignatureRequest request) =>
      _delegate.writeSignature(request);
}

/// Minimal editor composition for the start-screen seam: real ids, clock and
/// store (so the use case can name the document), but a fail-closed revision
/// load, which the editor handles as `LOAD_UNSUPPORTED`.
final class _TestEditorRuntime
    with FakeEditorRuntimeExportStub
    implements EditorRuntime {
  _TestEditorRuntime(this._store);

  final SecureStorePort _store;
  final _TestIds _ids = _TestIds();
  final _TestClock _clock = _TestClock();

  @override
  PageRasterPort get raster => throw UnsupportedOperationException();

  @override
  OcrPort? get ocr => null;

  @override
  SecureStorePort get store => _store;

  @override
  IdPort get ids => _ids;

  @override
  ClockPort get clock => _clock;

  @override
  RecognitionExecution get recognitionExecution => RecognitionExecution.inline;

  @override
  Future<LoadedDocument> loadDocument(String documentId) async {
    throw UnsupportedOperationException();
  }

  @override
  Future<StoredMeta> saveRevision(SaveRevisionRequest request) async {
    throw UnsupportedOperationException();
  }

  @override
  Future<void> dispose() async {}
}

final class _TestIds implements IdPort {
  int _ordinal = 600;

  @override
  CapabilityDescriptor get descriptor => _idsDescriptor;

  @override
  String newId() => _uuid(_ordinal++);

  @override
  String newIdempotencyKey() => _uuid(_ordinal++);
}

final class _TestClock implements ClockPort {
  @override
  CapabilityDescriptor get descriptor => _clockDescriptor;

  @override
  DateTime nowUtc() => _at;
}

final CapabilityDescriptor _idsDescriptor = CapabilityDescriptor(
  kind: CapabilityKind.ids,
  adapterId: 'test.t117.ids.v1',
  version: '1',
  isSimulated: true,
  evidence: CapabilityEvidence(
    evidenceClass: EvidenceClass.none,
    adapterId: 'test.t117.ids.v1',
  ),
);

final CapabilityDescriptor _clockDescriptor = CapabilityDescriptor(
  kind: CapabilityKind.clock,
  adapterId: 'test.t117.clock.v1',
  version: '1',
  isSimulated: true,
  evidence: CapabilityEvidence(
    evidenceClass: EvidenceClass.none,
    adapterId: 'test.t117.clock.v1',
  ),
);

final class _FakeImportPort implements DocumentImportPort {
  static final CapabilityDescriptor _descriptor = CapabilityDescriptor(
    kind: CapabilityKind.documentImport,
    adapterId: 'test.t117.import.v1',
    version: '1',
    isSimulated: true,
    evidence: CapabilityEvidence(
      evidenceClass: EvidenceClass.none,
      adapterId: 'test.t117.import.v1',
    ),
    supportedFeatures: const <String>['fake-import'],
  );

  @override
  CapabilityDescriptor get descriptor => _descriptor;

  @override
  Future<ImportedSource> pickAndImport(ImportRequest request) {
    throw UnsupportedOperationException();
  }

  @override
  Future<SourceIntegrity> verifySource(String sourceId) {
    throw UnsupportedOperationException();
  }
}

final class _FakeRenderer implements viewer.PageViewRenderer {
  @override
  int get pageCount => 1;

  @override
  Widget buildPage(
    BuildContext context,
    int pageIndex, {
    required ValueChanged<viewer.PageViewLoadException> onFailure,
  }) {
    return const SizedBox.shrink();
  }

  @override
  Future<void> dispose() async {}
}
