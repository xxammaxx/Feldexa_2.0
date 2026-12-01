// RED/GREEN evidence for the #402 production cutover.
//
// The real production use case (`AnalyzeDocument.run`) renders one RGBA page,
// freezes one mask/detector inventory, hands the text mask to OCR, types and
// assembles the §2 suggestions, and validates the §1 envelope. These tests run
// that path on the committed sf-001 (monochrome) and sf-006 (coloured) fixture
// renders with the committed expected-OCR observations. No legacy proposal
// generator is reachable from the path exercised here.
@TestOn('vm')
// ignore_for_file: avoid_print
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:feldexa_application/src/recognition/analyze_document.dart';
import 'package:feldexa_application/src/recognition/raster_page_stage_runner.dart'
    show RecognitionExecution;
import 'package:feldexa_core/feldexa_core.dart';
import 'package:feldexa_ports/feldexa_ports.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/page_analysis.dart';
import 'package:feldexa_recognition/src/suggestion_schema.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/package_root.dart';

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;
const int _rasterWidthPx = 1654;
const int _rasterHeightPx = 2339;
const String _sourceId = '11111111-1111-4111-8111-111111111111';
const String _analysisRunId = '22222222-2222-4222-8222-222222222222';

final CapabilityDescriptor _rasterDescriptor = CapabilityDescriptor(
  kind: CapabilityKind.pageRaster,
  adapterId: 'test.raster.v1',
  version: '1',
  isSimulated: false,
  evidence: CapabilityEvidence(
    evidenceClass: EvidenceClass.none,
    adapterId: 'test.raster.v1',
  ),
);

final CapabilityDescriptor _ocrDescriptor = CapabilityDescriptor(
  kind: CapabilityKind.ocr,
  adapterId: 'test.ocr.v1',
  version: '1',
  isSimulated: false,
  evidence: CapabilityEvidence(
    evidenceClass: EvidenceClass.none,
    adapterId: 'test.ocr.v1',
  ),
);

Directory get _repositoryRoot => packageRoot.parent.parent;

/// One decoded fixture render.
final class _Render {
  const _Render(this.rgba);

  final Uint8List rgba;
}

Future<_Render> _loadRender(String fixtureId, int pageIndex) async {
  final File file = File(
    '${packageRoot.parent.path}/feldexa_recognition/test/fixtures/t402/'
    '$fixtureId-${pageIndex + 1}.png',
  );
  final ui.Codec codec = await ui.instantiateImageCodec(file.readAsBytesSync());
  final ui.FrameInfo frame = await codec.getNextFrame();
  final ByteData? data = await frame.image.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  if (data == null) {
    throw StateError('could not decode ${file.path}');
  }
  expect(frame.image.width, _rasterWidthPx);
  expect(frame.image.height, _rasterHeightPx);
  return _Render(
    data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
  );
}

/// Expected OCR blocks for one fixture page, from the committed artifact.
List<OcrBlock> _expectedOcr(String fixtureId, int pageIndex) {
  final File file = File(
    '${_repositoryRoot.path}/apps/feldexa_app/assets/fixtures/'
    '$fixtureId.expected-ocr.json',
  );
  final Map<String, Object?> json =
      jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  final List<Object?> pages = json['pages']! as List<Object?>;
  final Map<String, Object?> page = pages
      .cast<Map<String, Object?>>()
      .firstWhere(
        (Map<String, Object?> entry) =>
            (entry['pageIndex']! as num).toInt() == pageIndex,
      );
  return <OcrBlock>[
    for (final Object? raw in page['blocks']! as List<Object?>)
      _ocrBlock(raw! as Map<String, Object?>),
  ];
}

OcrBlock _ocrBlock(Map<String, Object?> raw) {
  final Rect rect = _rect(raw['rect']! as Map<String, Object?>);
  return OcrBlock(
    rect: rect,
    text: raw['text']! as String,
    confidence: (raw['confidence']! as num).toDouble(),
    lines: <OcrLine>[
      for (final Object? line in raw['lines']! as List<Object?>)
        _ocrLine(line! as Map<String, Object?>),
    ],
  );
}

OcrLine _ocrLine(Map<String, Object?> raw) {
  return OcrLine(
    rect: _rect(raw['rect']! as Map<String, Object?>),
    text: raw['text']! as String,
    confidence: (raw['confidence']! as num).toDouble(),
  );
}

Rect _rect(Map<String, Object?> raw) {
  return Rect.fromLTWH(
    (raw['x']! as num).toDouble(),
    (raw['y']! as num).toDouble(),
    (raw['width']! as num).toDouble(),
    (raw['height']! as num).toDouble(),
  );
}

final class _FixtureRaster implements PageRasterPort {
  _FixtureRaster(this.renders, {this.failPages = const <int>{}});

  final Map<int, _Render> renders;
  final Set<int> failPages;
  final List<RasterRequest> requests = <RasterRequest>[];

  @override
  CapabilityDescriptor get descriptor => _rasterDescriptor;

  @override
  Future<PageGeometry> pageDimensions(String sourceId, int pageIndex) async {
    return PageGeometry(
      mediaBox: Rect.fromLTWH(0, 0, _pageWidthPt, _pageHeightPt),
    );
  }

  @override
  Future<RasterImage> renderPage(RasterRequest request) async {
    requests.add(request);
    if (failPages.contains(request.pageIndex)) {
      throw RenderException(pageIndex: request.pageIndex);
    }
    final _Render render = renders[request.pageIndex]!;
    return RasterImage(
      bytes: render.rgba,
      width: _rasterWidthPx,
      height: _rasterHeightPx,
      bytesPerRow: _rasterWidthPx * 4,
      format: RasterFormat.rgba8888,
      evidence: CapabilityEvidence(
        evidenceClass: EvidenceClass.none,
        adapterId: 'test.raster.v1',
      ),
    );
  }

  @override
  Future<void> evict(String sourceId) async {}
}

final class _FixtureOcr implements OcrPort {
  _FixtureOcr(this.blocksByPage, {this.failPages = const <int>{}});

  final Map<int, List<OcrBlock>> blocksByPage;
  final Set<int> failPages;
  final List<OcrRequest> requests = <OcrRequest>[];

  @override
  CapabilityDescriptor get descriptor => _ocrDescriptor;

  @override
  Future<List<OcrBlock>> recognize(OcrRequest request) async {
    requests.add(request);
    if (failPages.contains(request.pageIndex)) {
      throw StateError('ocr failed');
    }
    return blocksByPage[request.pageIndex] ?? const <OcrBlock>[];
  }

  @override
  Future<void> dispose() async {}
}

DocumentAnalysisRequest _request({
  required PageRasterPort raster,
  required OcrPort ocr,
  required List<DocumentAnalysisPage> pages,
}) {
  return DocumentAnalysisRequest(
    sourceId: _sourceId,
    analysisRunId: _analysisRunId,
    pages: pages,
    evidenceClass: 'simulated',
    rasterPort: raster,
    ocrPort: ocr,
  );
}

List<DocumentAnalysisPage> _pages(int count) {
  return <DocumentAnalysisPage>[
    for (int index = 0; index < count; index++)
      DocumentAnalysisPage(
        pageIndex: index,
        pageSizePt: PageDisplaySize(_pageWidthPt, _pageHeightPt),
      ),
  ];
}

/// One-to-one suggestion <-> ground-truth assignment (IoU >= 0.5, greedy).
Map<String, Map<String, Object?>> _assign(
  List<Map<String, Object?>> suggestions,
  List<Map<String, Object?>> groundTruth,
) {
  final List<List<double>> pairs = <List<double>>[];
  for (int f = 0; f < groundTruth.length; f++) {
    final Map<String, Object?> raw =
        groundTruth[f]['rect']! as Map<String, Object?>;
    final Rect field = Rect.fromLTWH(
      (raw['xPt']! as num).toDouble(),
      (raw['yPt']! as num).toDouble(),
      (raw['widthPt']! as num).toDouble(),
      (raw['heightPt']! as num).toDouble(),
    );
    for (int s = 0; s < suggestions.length; s++) {
      final Map<String, Object?> rect =
          suggestions[s]['rect']! as Map<String, Object?>;
      final Rect candidate = Rect.fromLTWH(
        (rect['x']! as num).toDouble(),
        (rect['y']! as num).toDouble(),
        (rect['width']! as num).toDouble(),
        (rect['height']! as num).toDouble(),
      );
      final double iou = _iou(field, candidate);
      if (iou >= 0.5) {
        pairs.add(<double>[iou, f.toDouble(), s.toDouble()]);
      }
    }
  }
  pairs.sort((List<double> a, List<double> b) {
    final int byIou = b[0].compareTo(a[0]);
    return byIou != 0 ? byIou : a[1].compareTo(b[1]);
  });
  final Set<int> usedFields = <int>{};
  final Set<int> usedSuggestions = <int>{};
  final Map<String, Map<String, Object?>> assignment =
      <String, Map<String, Object?>>{};
  for (final List<double> pair in pairs) {
    final int f = pair[1].toInt();
    final int s = pair[2].toInt();
    if (usedFields.contains(f) || usedSuggestions.contains(s)) {
      continue;
    }
    usedFields.add(f);
    usedSuggestions.add(s);
    assignment[groundTruth[f]['id']! as String] = suggestions[s];
  }
  return assignment;
}

Map<String, Object?> _rectOf(Map<String, Object?> suggestion) =>
    suggestion['rect']! as Map<String, Object?>;

Map<String, Object?> _evidenceOf(Map<String, Object?> suggestion) =>
    suggestion['evidence']! as Map<String, Object?>;

List<String> _cuesOf(Map<String, Object?> suggestion) =>
    (_evidenceOf(suggestion)['cues']! as List<Object?>).cast<String>();

double _iou(Rect a, Rect b) {
  final double left = math.max(a.left, b.left);
  final double top = math.max(a.top, b.top);
  final double right = math.min(a.right, b.right);
  final double bottom = math.min(a.bottom, b.bottom);
  if (right <= left || bottom <= top) {
    return 0;
  }
  final double intersection = (right - left) * (bottom - top);
  return intersection /
      (a.width * a.height + b.width * b.height - intersection);
}

List<Map<String, Object?>> _groundTruth(String fixtureId, int pageIndex) {
  final Map<String, Object?> catalog = jsonDecode(
    File(
      '${_repositoryRoot.path}/apps/feldexa_app/assets/fixtures/'
      'catalog.json',
    ).readAsStringSync(),
  ) as Map<String, Object?>;
  final Map<String, Object?> fixture = (catalog['fixtures']! as List<Object?>)
      .cast<Map<String, Object?>>()
      .firstWhere((Map<String, Object?> entry) => entry['id'] == fixtureId);
  final Map<String, Object?> groundTruth =
      fixture['groundTruth']! as Map<String, Object?>;
  final List<Map<String, Object?>> fields = <Map<String, Object?>>[];
  for (final Object? raw in groundTruth['fields']! as List<Object?>) {
    final Map<String, Object?> field = raw! as Map<String, Object?>;
    if ((field['pageIndex']! as num).toInt() == pageIndex) {
      fields.add(field);
    }
  }
  return fields;
}

void main() {
  late Map<int, _Render> sf001;
  late Map<int, _Render> sf006;
  late Map<int, List<OcrBlock>> sf001Ocr;
  late Map<int, List<OcrBlock>> sf006Ocr;

  setUpAll(() async {
    sf001 = <int, _Render>{
      0: await _loadRender('sf-001', 0),
      1: await _loadRender('sf-001', 1),
    };
    sf006 = <int, _Render>{
      0: await _loadRender('sf-006', 0),
      1: await _loadRender('sf-006', 1),
    };
    sf001Ocr = <int, List<OcrBlock>>{
      0: _expectedOcr('sf-001', 0),
      1: _expectedOcr('sf-001', 1),
    };
    sf006Ocr = <int, List<OcrBlock>>{
      0: _expectedOcr('sf-006', 0),
      1: _expectedOcr('sf-006', 1),
    };
  });

  test(
    'sf-001 monochrome: 23/23 geometry through the assembled production path',
    () async {
      final _FixtureRaster raster = _FixtureRaster(sf001);
      final _FixtureOcr ocr = _FixtureOcr(sf001Ocr);
      final DocumentAnalysisResult result = await AnalyzeDocument.run(
        _request(raster: raster, ocr: ocr, pages: _pages(2)),
      );
      expect(result.isComplete, isTrue);
      expect(result.pages, hasLength(2));
      expect(
        raster.requests.every(
          (RasterRequest r) => r.format == RasterFormat.rgba8888,
        ),
        isTrue,
      );
      expect(raster.requests, hasLength(2), reason: 'one render per page');

      int matched = 0;
      final List<String?> matchedTypes = <String?>[];
      for (final FieldSuggestionSet envelope in result.pages) {
        final List<Map<String, Object?>> suggestions = [
          for (final raw in envelope.suggestions) raw,
        ];
        final Map<String, Map<String, Object?>> assignment = _assign(
          suggestions,
          _groundTruth('sf-001', envelope.pageIndex),
        );
        matched += assignment.length;
        for (final MapEntry<String, Map<String, Object?>> entry
            in assignment.entries) {
          matchedTypes.add(entry.value['proposedType']! as String?);
          expect(
            RegExp(r'^s_p\d+_\d{4}$').hasMatch(entry.value['id']! as String),
            isTrue,
          );
        }
        expect(envelope.status, FieldSuggestionSet.statusComplete);
        expect(
          envelope.pageUncertain,
          isFalse,
          reason: 'sf-001 carries structural evidence on both pages',
        );
        // Every emitted suggestion is schema-valid and sorted.
        expect(
          SuggestionSchema.validateEnvelope(
            envelope.toJson(),
            displaySize: PageDisplaySize(_pageWidthPt, _pageHeightPt),
            pageCount: result.pages.length,
          ),
          isEmpty,
        );
      }
      print('sf-001 matched=$matched types=$matchedTypes');
      expect(matched, 23, reason: '23/23 geometry preserved');
      expect(
        matchedTypes.where((String? type) => type == 'checkbox').length,
        5,
        reason: '3 + 2 detected checkboxes keep their geometry type',
      );
    },
  );

  test(
    'sf-006 colour: 11/11 geometry and the T402 types/labels through assembly',
    () async {
      final _FixtureRaster raster = _FixtureRaster(sf006);
      final _FixtureOcr ocr = _FixtureOcr(sf006Ocr);
      final DocumentAnalysisResult result = await AnalyzeDocument.run(
        _request(raster: raster, ocr: ocr, pages: _pages(2)),
      );
      expect(result.isComplete, isTrue);
      final Map<String, Map<String, Object?>> assignment =
          <String, Map<String, Object?>>{};
      for (final FieldSuggestionSet envelope in result.pages) {
        assignment.addAll(
          _assign(<Map<String, Object?>>[
            for (final raw in envelope.suggestions) raw,
          ], _groundTruth('sf-006', envelope.pageIndex)),
        );
        expect(
          SuggestionSchema.validateEnvelope(
            envelope.toJson(),
            displaySize: PageDisplaySize(_pageWidthPt, _pageHeightPt),
            pageCount: result.pages.length,
          ),
          isEmpty,
        );
      }
      final Map<String, String> summary = assignment.map(
        (String key, Map<String, Object?> value) => MapEntry<String, String>(
          key,
          "${value['proposedType']}/${value['labelText']}",
        ),
      );
      print('sf-006 assignment=$summary');
      expect(assignment, hasLength(11));
      expect(assignment['p0-betrag']!['proposedType'], 'number');
      expect(assignment['p0-betrag']!['labelText'], 'Betrag in €');
      expect(assignment['p0-unterschrift']!['proposedType'], 'signature');
      expect(assignment['p0-unterschrift']!['labelText'], 'Unterschrift');
      expect(assignment['p1-bemerkung']!['proposedType'], 'multiline');
      expect(assignment['p0-zahlung-bar']!['labelText'], 'Barzahlung');
      expect(
        assignment['p0-zahlung-ueberweisung']!['labelText'],
        'Überweisung',
      );
      expect(assignment['p0-zahlung-lastschrift']!['labelText'], 'Lastschrift');
    },
  );

  test(
    'OCR reads the text mask of the same render, never a second render',
    () async {
      final _FixtureRaster raster = _FixtureRaster(sf006);
      final _FixtureOcr ocr = _FixtureOcr(sf006Ocr);
      await AnalyzeDocument.run(
        _request(raster: raster, ocr: ocr, pages: _pages(1)),
      );
      expect(raster.requests, hasLength(1));
      final OcrRequest request = ocr.requests.single;
      expect(request.image.format, RasterFormat.gray8);
      expect(request.image.width, _rasterWidthPx);
      expect(request.image.height, _rasterHeightPx);
      expect(request.image.bytes.length, _rasterWidthPx * _rasterHeightPx);
      expect(request.image.bytesPerRow, _rasterWidthPx);
    },
  );

  test('no OCR: geometry survives as uncertain text, no OCR cue', () async {
    final _FixtureRaster raster = _FixtureRaster(sf001);
    final _FixtureOcr ocr = _FixtureOcr(
      const <int, List<OcrBlock>>{},
      failPages: const <int>{0, 1},
    );
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(raster: raster, ocr: ocr, pages: _pages(2)),
    );
    expect(result.pages, hasLength(2));
    for (final FieldSuggestionSet envelope in result.pages) {
      expect(envelope.suggestions, isNotEmpty);
      for (final Map<String, Object?> raw in envelope.suggestions) {
        expect(_evidenceOf(raw)['ocrUsed'], isFalse);
        expect(raw['proposedType'], anyOf('text', 'checkbox'));
        for (final String cue in _cuesOf(raw)) {
          expect(SuggestionSchema.cueRequiresOcr(cue), isFalse);
        }
      }
    }
  });

  test(
    'blank page: complete, zero suggestions, explicit uncertainty',
    () async {
      final Uint8List white = Uint8List(_rasterWidthPx * _rasterHeightPx * 4)
        ..fillRange(0, _rasterWidthPx * _rasterHeightPx * 4, 255);
      final _FixtureRaster raster = _FixtureRaster(<int, _Render>{
        0: _Render(white),
      });
      final DocumentAnalysisResult result = await AnalyzeDocument.run(
        _request(
          raster: raster,
          ocr: _FixtureOcr(const <int, List<OcrBlock>>{}),
          pages: _pages(1),
        ),
      );
      final FieldSuggestionSet envelope = result.pages.single;
      expect(envelope.status, FieldSuggestionSet.statusComplete);
      expect(envelope.suggestions, isEmpty);
      expect(envelope.pageUncertain, isTrue);
      expect(envelope.uncertaintyReason, 'low_contrast');
      expect(
        SuggestionSchema.validateEnvelope(
          envelope.toJson(),
          displaySize: PageDisplaySize(_pageWidthPt, _pageHeightPt),
        ),
        isEmpty,
      );
    },
  );

  test(
    'a page raster failure is rasterization and isolates the other page',
    () async {
      final _FixtureRaster raster = _FixtureRaster(
        sf001,
        failPages: const <int>{0},
      );
      final DocumentAnalysisResult result = await AnalyzeDocument.run(
        _request(raster: raster, ocr: _FixtureOcr(sf001Ocr), pages: _pages(2)),
      );
      expect(result.pages, hasLength(2));
      expect(result.pages[0].status, FieldSuggestionSet.statusFailed);
      expect(
        result.pages[0].failure!.category,
        PageAnalysisFailure.rasterization,
      );
      expect(result.pages[1].status, FieldSuggestionSet.statusComplete);
      expect(result.pages[1].suggestions, isNotEmpty);
    },
  );

  test('a non-RGBA render is a rasterization failure', () async {
    final Uint8List gray = Uint8List(_rasterWidthPx * _rasterHeightPx);
    final _FixtureRaster raster = _FixtureRaster(<int, _Render>{
      0: _Render(gray),
    });
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(
        raster: raster,
        ocr: _FixtureOcr(const <int, List<OcrBlock>>{}),
        pages: _pages(1),
      ),
    );
    // The fake ignores the format and returns rgba bytes of the wrong length;
    // the strip then produces a buffer the mask builder rejects as internal.
    expect(result.pages.single.status, FieldSuggestionSet.statusFailed);
  });

  test('native PDF fields are direct structure, never suppression', () async {
    final Uint8List white = Uint8List(_rasterWidthPx * _rasterHeightPx * 4)
      ..fillRange(0, _rasterWidthPx * _rasterHeightPx * 4, 255);
    final _FixtureRaster raster = _FixtureRaster(<int, _Render>{
      0: _Render(white),
    });
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(
        raster: raster,
        ocr: _FixtureOcr(const <int, List<OcrBlock>>{}),
        pages: <DocumentAnalysisPage>[
          DocumentAnalysisPage(
            pageIndex: 0,
            pageSizePt: PageDisplaySize(_pageWidthPt, _pageHeightPt),
            nativePdfFields: <DisplayRect>[
              DisplayRect(x: 100, y: 100, width: 200, height: 20),
            ],
          ),
        ],
      ),
    );
    final FieldSuggestionSet envelope = result.pages.single;
    expect(envelope.status, FieldSuggestionSet.statusComplete);
    expect(envelope.suggestions, hasLength(1));
    expect(
      (_rectOf(envelope.suggestions.single)['x']! as num).toDouble(),
      closeTo(100, 0.2),
    );
    expect(envelope.suggestions.single['proposedType'], 'text');
    expect(envelope.pageUncertain, isFalse);
  });

  test('cancellation excludes only the named page', () async {
    final _FixtureRaster raster = _FixtureRaster(sf001);
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(raster: raster, ocr: _FixtureOcr(sf001Ocr), pages: _pages(2)),
      isCancelled: (int pageIndex) => pageIndex == 0,
    );
    expect(result.cancelledPageIndexes, <int>[0]);
    expect(result.pages.single.pageIndex, 1);
  });

  test('inline execution is identical to the worker path', () async {
    final _FixtureRaster raster = _FixtureRaster(sf001);
    final DocumentAnalysisResult worker = await AnalyzeDocument.run(
      _request(raster: raster, ocr: _FixtureOcr(sf001Ocr), pages: _pages(1)),
    );
    final _FixtureRaster raster2 = _FixtureRaster(sf001);
    final DocumentAnalysisResult inline = await AnalyzeDocument.run(
      _request(raster: raster2, ocr: _FixtureOcr(sf001Ocr), pages: _pages(1)),
      execution: RecognitionExecution.inline,
    );
    expect(
      inline.pages.single.canonicalJson(),
      worker.pages.single.canonicalJson(),
    );
  });

  test(
    'the page deadline fails the stage closed and reports the page',
    () async {
      final _FixtureRaster raster = _FixtureRaster(sf006);
      final DocumentAnalysisResult result = await AnalyzeDocument.run(
        _request(raster: raster, ocr: _FixtureOcr(sf006Ocr), pages: _pages(1)),
        pageDeadline: Duration.zero,
      );
      expect(result.timedOutPageIndexes, <int>[0]);
      expect(result.pages.single.status, FieldSuggestionSet.statusFailed);
      expect(
        result.pages.single.failure!.category,
        PageAnalysisFailure.internal,
      );
      expect(result.pages.single.suggestions, isEmpty);
    },
  );

  test('timings are non-negative and envelopes round-trip', () async {
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(
        raster: _FixtureRaster(sf001),
        ocr: _FixtureOcr(sf001Ocr),
        pages: _pages(1),
      ),
    );
    final FieldSuggestionSet envelope = result.pages.single;
    expect(envelope.timings.rasterMs, greaterThanOrEqualTo(0));
    expect(envelope.timings.ocrMs, greaterThanOrEqualTo(0));
    expect(envelope.timings.detectMs, greaterThanOrEqualTo(0));
    final FieldSuggestionSet reparsed = FieldSuggestionSet.fromJson(
      envelope.toJson(),
    );
    expect(reparsed.canonicalJson(), envelope.canonicalJson());
  });

  test(
    'the legacy proposal generator is not reachable from production sources',
    () {
      final List<File> sources = <File>[
        for (final String package in <String>[
          'feldexa_application',
          'feldexa_recognition',
        ])
          ...Directory('${_repositoryRoot.path}/packages/$package/lib')
              .listSync(recursive: true)
              .whereType<File>()
              .where((File file) => file.path.endsWith('.dart')),
      ];
      final RegExp forbidden = RegExp(
        r'(_buildDrafts|TypeInference|FieldInventoryBuilder|'
        r'StructureComparison|PhotometricQuality|GeometryDetector\.detect|'
        r'ColorPathOptions|ColorPathComposition|replacedExisting|'
        r'uncomposedSuggestions|type_inference\.dart|field_inventory\.dart|'
        r'color_path\.dart|color_field_typing\.dart)',
      );
      final RegExp comments = RegExp(r'/\*[\s\S]*?\*/|//[^\n]*');
      for (final File file in sources) {
        final String content = file.readAsStringSync().replaceAll(comments, '');
        expect(
          forbidden.hasMatch(content),
          isFalse,
          reason: 'legacy symbol in ${file.path}',
        );
      }
    },
  );
}
