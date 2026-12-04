// Shared T028 test support.
//
// Test-only helpers load the committed SIMULATED fixture catalogue through the
// canonical T011 loader and compose the six adapters over one backend. Nothing
// here claims EMULATOR or DEVICE evidence.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:feldexa_adapters_simulated/feldexa_adapters_simulated.dart';
import 'package:feldexa_core/feldexa_core.dart';
import 'package:feldexa_export/feldexa_export.dart';
import 'package:feldexa_ports/feldexa_ports.dart';
import 'package:feldexa_testkit/feldexa_testkit.dart' show sha256Hex;
import 'package:feldexa_testkit/io.dart';

/// The committed fixture catalogue plus the adapter world used by a test.
final class SimulatedTestWorld {
  SimulatedTestWorld._({
    required this.catalog,
    required this.backend,
    required this.importAdapter,
    required this.rasterAdapter,
    required this.ocrAdapter,
    required this.storeAdapter,
    required this.exportAdapter,
    required this.deliveryAdapter,
  });

  /// Loads the canonical fixtures and creates one backend.
  static Future<SimulatedTestWorld> create({int? maxTotalBytes}) async {
    final SimulatedFixtureCatalog catalog = await loadCatalog();
    final SimulatedBackend backend = SimulatedBackend(
      maxTotalBytes: maxTotalBytes,
    );
    return SimulatedTestWorld._(
      catalog: catalog,
      backend: backend,
      importAdapter: SimulatedDocumentImportAdapter(
        backend: backend,
        catalog: catalog,
      ),
      rasterAdapter: SimulatedPageRasterAdapter(backend: backend),
      ocrAdapter: SimulatedOcrAdapter(backend: backend, catalog: catalog),
      storeAdapter: SimulatedSecureStoreAdapter(backend: backend),
      exportAdapter: SimulatedPdfExportAdapter(backend: backend),
      deliveryAdapter: SimulatedDeliveryAdapter(backend: backend),
    );
  }

  /// Parsed fixture catalogue.
  final SimulatedFixtureCatalog catalog;

  /// Shared deterministic state.
  final SimulatedBackend backend;

  /// Fixture-backed import adapter.
  final SimulatedDocumentImportAdapter importAdapter;

  /// Deterministic raster adapter.
  final SimulatedPageRasterAdapter rasterAdapter;

  /// Pre-authored OCR adapter.
  final SimulatedOcrAdapter ocrAdapter;

  /// In-memory store adapter.
  final SimulatedSecureStoreAdapter storeAdapter;

  /// Preview export adapter.
  final SimulatedPdfExportAdapter exportAdapter;

  /// Simulated delivery adapter.
  final SimulatedDeliveryAdapter deliveryAdapter;

  /// Imports [fixtureId] and returns the verified result.
  Future<ImportedSource> importFixture(String fixtureId) async {
    importAdapter.picker.enqueueFixture(fixtureId);
    return importAdapter.pickAndImport(ImportRequest());
  }

  /// Creates a source reference for an imported fixture.
  SourceFileRef sourceRefFor(ImportedSource imported) {
    return SourceFileRef(
      id: imported.sourceId,
      sha256: imported.sha256,
      sizeBytes: imported.sizeBytes,
      pageCount: imported.pageCount,
      originalName: imported.displayName,
      importedAt: backend.context.nowUtc(),
    );
  }

  /// Builds a create request with the approved identity and initial revision.
  CreateDocumentRequest documentRequest({
    required String title,
    required SourceFileRef source,
    required RevisionContent content,
    String? documentId,
  }) {
    final String id = documentId ?? backend.context.newId();
    final String revisionId = backend.context.newId();
    final Uint8List bytes = Uint8List.fromList(
      canonicalJsonBytes(content.toJson()),
    );
    return CreateDocumentRequest(
      documentId: id,
      title: title,
      source: source,
      initialRevision: Revision(
        id: revisionId,
        documentId: id,
        kind: RevisionKind.explicit,
        createdAt: backend.context.nowUtc(),
        plaintextSha256: sha256Hex(bytes),
        content: content,
      ),
    );
  }

  /// Creates the document aggregate for [imported] with its initial revision.
  Future<({String documentId, String revisionId})> createSavedDocument(
    ImportedSource imported, {
    String title = 'Simulierte Meldebescheinigung',
  }) async {
    final SourceFileRef source = sourceRefFor(imported);
    final StoredMeta created = await storeAdapter.createDocument(
      documentRequest(
        title: title,
        source: source,
        content: simpleRevisionContent(imported),
        documentId: imported.documentId,
      ),
    );
    return (documentId: created.id, revisionId: created.latestRevisionId!);
  }

  /// A minimal valid revision snapshot matching the imported page geometry.
  RevisionContent simpleRevisionContent(ImportedSource imported) {
    return RevisionContent(
      pages: <Page>[
        for (int index = 0; index < imported.pageCount; index++)
          Page(index: index, geometry: imported.pages[index]),
      ],
      fieldOrder: const <String>[],
    );
  }

  /// Builds a one-page export plan against a saved document revision.
  ExportPlan buildExportPlan({
    required ImportedSource imported,
    required String documentId,
    required String revisionId,
    required List<ExportOp> ops,
    String? sourceSha256,
  }) {
    return ExportPlan(
      documentId: documentId,
      revisionId: revisionId,
      sourceSha256: sourceSha256 ?? imported.sha256,
      pageCount: 1,
      evidenceClass: 'simulated',
      font: ExportFont(
        family: 'NotoSans',
        regularAsset: 'assets/fonts/NotoSans-Regular.ttf',
        boldAsset: 'assets/fonts/NotoSans-Bold.ttf',
        metricsVersion: 'noto-sans-2.013-v1',
      ),
      pages: <ExportPage>[
        ExportPage(index: 0, geometry: imported.pages.first, ops: ops),
      ],
      info: ExportPlanInfo(emptyFieldCount: 0, unresolvedSuggestionCount: 0),
    );
  }
}

/// Loads and parses the committed SIMULATED fixture catalogue.
Future<SimulatedFixtureCatalog> loadCatalog() async {
  final _FixtureInputs inputs = await _loadInputs();
  return SimulatedFixtureCatalog.parse(
    catalogJson: inputs.catalogJson,
    pdfBytesById: inputs.pdfBytes,
    expectedOcrById: inputs.expectedOcr,
  );
}

/// Loads the committed catalogue with one word box injected into the first
/// OCR line of `sf-001`.
///
/// Proves the additive word geometry reaches the OCR adapter through the
/// fixture path; the committed fixture files stay untouched.
Future<SimulatedFixtureCatalog> loadCatalogWithInjectedWord() async {
  final _FixtureInputs inputs = await _loadInputs();
  // The loader hands out unmodifiable maps; copy before injecting the word.
  final Map<String, Map<String, Object?>> expectedOcr =
      <String, Map<String, Object?>>{};
  for (final MapEntry<String, Map<String, Object?>> entry
      in inputs.expectedOcr.entries) {
    expectedOcr[entry.key] =
        jsonDecode(jsonEncode(entry.value)) as Map<String, Object?>;
  }
  final Map<String, Object?> document = expectedOcr['sf-001']!;
  final Map<String, Object?> page =
      (document['pages']! as List<Object?>)[0]! as Map<String, Object?>;
  final Map<String, Object?> block =
      (page['blocks']! as List<Object?>)[0]! as Map<String, Object?>;
  final Map<String, Object?> line =
      (block['lines']! as List<Object?>)[0]! as Map<String, Object?>;
  line['words'] = <Object?>[
    <String, Object?>{
      'rect': line['rect'],
      'text': 'MUSTERSTADT',
      'confidence': 0.9,
    },
  ];
  return SimulatedFixtureCatalog.parse(
    catalogJson: inputs.catalogJson,
    pdfBytesById: inputs.pdfBytes,
    expectedOcrById: expectedOcr,
  );
}

final class _FixtureInputs {
  const _FixtureInputs({
    required this.catalogJson,
    required this.pdfBytes,
    required this.expectedOcr,
  });

  final String catalogJson;
  final Map<String, Uint8List> pdfBytes;
  final Map<String, Map<String, Object?>> expectedOcr;
}

Future<_FixtureInputs> _loadInputs() async {
  final FixtureCheckout checkout = FixtureCheckout.locate();
  final loader = await checkout.openLoader();
  final Map<String, Uint8List> pdfBytes = <String, Uint8List>{};
  final Map<String, Map<String, Object?>> expectedOcr =
      <String, Map<String, Object?>>{};
  for (final descriptor in loader.catalog.fixtures) {
    pdfBytes[descriptor.id] = (await loader.load(descriptor.id)).bytes;
    if (descriptor.expectedOcr != null) {
      expectedOcr[descriptor.id] = await loader.loadExpectedOcr(descriptor.id);
    }
  }
  final String catalogJson = await File(
    '${checkout.canonicalDevDirectory}/catalog.json',
  ).readAsString();
  return _FixtureInputs(
    catalogJson: catalogJson,
    pdfBytes: pdfBytes,
    expectedOcr: expectedOcr,
  );
}

/// Loads the bundled Noto Sans Regular bytes for an export preview test.
Future<Uint8List> loadNotoSansRegular() async {
  final FixtureCheckout checkout = FixtureCheckout.locate();
  return File(
    '${checkout.rootDirectory}/apps/feldexa_app/assets/fonts/'
    'NotoSans-Regular.ttf',
  ).readAsBytes();
}
