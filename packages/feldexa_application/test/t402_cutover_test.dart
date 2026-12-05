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

import 'dart:async';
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
import 'package:feldexa_recognition/src/raster.dart' show RasterSize;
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

/// The same pixels as [rgba] with [padding] junk bytes after every row.
Uint8List _paddedRgba(Uint8List rgba, {int padding = 64}) {
  final int tightStride = _rasterWidthPx * 4;
  final int stride = tightStride + padding;
  final Uint8List padded = Uint8List(stride * _rasterHeightPx);
  for (int row = 0; row < _rasterHeightPx; row++) {
    final int target = row * stride;
    padded.setRange(target, target + tightStride, rgba, row * tightStride);
    padded.fillRange(target + tightStride, target + stride, 0x5A);
  }
  return padded;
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
  _FixtureRaster(
    this.renders, {
    this.failPages = const <int>{},
    this.onRendered,
    this.formatOverride,
    this.widthOverride,
    this.strideOverride,
    this.alphaOverride,
  });

  final Map<int, _Render> renders;
  final Set<int> failPages;

  /// Test hook fired after a page raster was produced; lets a test flip a
  /// page-cancellation token while the page work is already running.
  final void Function(int pageIndex)? onRendered;

  /// Optional wrong pixel layout for the rasterization-guard tests.
  final RasterFormat? formatOverride;

  /// Optional wrong raster width for the rasterization-guard tests.
  final int? widthOverride;

  /// Optional padded row stride for the row-padding strip test.
  final int? strideOverride;

  /// Optional non-opaque alpha byte for the post-render internal-fault test.
  final int? alphaOverride;
  final List<RasterRequest> requests = <RasterRequest>[];
  final List<RasterImage> renderedImages = <RasterImage>[];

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
    final int width = widthOverride ?? _rasterWidthPx;
    final RasterFormat format = formatOverride ?? RasterFormat.rgba8888;
    Uint8List bytes = render.rgba;
    if (alphaOverride != null && format == RasterFormat.rgba8888) {
      bytes = Uint8List.fromList(bytes);
      for (int offset = 3; offset < width * _rasterHeightPx * 4; offset += 4) {
        bytes[offset] = alphaOverride!;
      }
    }
    final RasterImage image = RasterImage(
      bytes: bytes,
      width: width,
      height: _rasterHeightPx,
      bytesPerRow: strideOverride ?? width * format.bytesPerPixel,
      format: format,
      evidence: CapabilityEvidence(
        evidenceClass: EvidenceClass.none,
        adapterId: 'test.raster.v1',
      ),
    );
    renderedImages.add(image);
    onRendered?.call(request.pageIndex);
    return image;
  }

  @override
  Future<void> evict(String sourceId) async {}
}

final class _FixtureOcr implements OcrPort {
  _FixtureOcr(
    this.blocksByPage, {
    this.failPages = const <int>{},
    this.onRecognized,
  });

  final Map<int, List<OcrBlock>> blocksByPage;
  final Set<int> failPages;

  /// Test hook fired while a page is inside the OCR step.
  final void Function(int pageIndex)? onRecognized;
  final List<OcrRequest> requests = <OcrRequest>[];

  @override
  CapabilityDescriptor get descriptor => _ocrDescriptor;

  @override
  Future<List<OcrBlock>> recognize(OcrRequest request) async {
    requests.add(request);
    if (failPages.contains(request.pageIndex)) {
      throw StateError('ocr failed');
    }
    final List<OcrBlock> blocks =
        blocksByPage[request.pageIndex] ?? const <OcrBlock>[];
    onRecognized?.call(request.pageIndex);
    return blocks;
  }

  @override
  Future<void> dispose() async {}
}

/// Blank opaque page raster at an explicit pixel size.
///
/// The fixture renders are portrait letter pages; the rotation test analyses a
/// rotated display geometry whose expected raster size is different.
final class _BlankRaster implements PageRasterPort {
  _BlankRaster({required this.width, required this.height});

  final int width;
  final int height;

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
    final int length = width * height * 4;
    return RasterImage(
      bytes: Uint8List(length)..fillRange(0, length, 255),
      width: width,
      height: height,
      bytesPerRow: width * 4,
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
      final Map<String, Map<String, Object?>> assignmentById =
          <String, Map<String, Object?>>{};
      for (final FieldSuggestionSet envelope in result.pages) {
        final List<Map<String, Object?>> suggestions = [
          for (final raw in envelope.suggestions) raw,
        ];
        final Map<String, Map<String, Object?>> assignment = _assign(
          suggestions,
          _groundTruth('sf-001', envelope.pageIndex),
        );
        assignmentById.addAll(assignment);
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
      final Map<String, String> typeLabel = assignmentById.map(
        (String key, Map<String, Object?> value) => MapEntry<String, String>(
          key,
          "${value['proposedType']}/${value['labelText']}",
        ),
      );
      print('sf-001 matched=$matched types=$matchedTypes');
      print('sf-001 assignment=$typeLabel');
      expect(matched, 23, reason: '23/23 geometry preserved');
      expect(
        matchedTypes.where((String? type) => type == 'checkbox').length,
        5,
        reason: '3 + 2 detected checkboxes keep their geometry type',
      );
      // The production typing on the monochrome fixture, pinned per field:
      // keyword/date/signature/multiline types and the owned labels. Without
      // this map a mask or text-mask change could silently drift every type.
      expect(typeLabel, <String, String>{
        'p0-familienname': 'text/Familienname',
        'p0-vorname': 'text/Vorname',
        'p0-geburtsdatum': 'date/Geburtsdatum',
        'p0-geburtsort': 'text/Geburtsort',
        'p0-staatsangehoerigkeit': 'text/Staatsangehörigkeit',
        'p0-strasse': 'text/Straße und Hausnummer',
        'p0-plz': 'text/Postleitzahl',
        'p0-ort': 'text/Ort',
        'p0-geschlecht-weiblich': 'checkbox/weiblich',
        'p0-geschlecht-maennlich': 'checkbox/männlich',
        'p0-geschlecht-divers': 'checkbox/divers',
        'p0-datum': 'date/Datum',
        'p0-unterschrift': 'signature/Unterschrift',
        'p1-grund': 'multiline/Begründung',
        'p1-betrag-1': 'text/Meldebescheinigung',
        'p1-betrag-2': 'text/Beglaubigung einer Kopie',
        'p1-betrag-3': 'text/Versand mit Rückumschlag',
        'p1-betrag-4': 'number/Summe',
        'p1-zahlung-bar': 'checkbox/Barzahlung',
        'p1-zahlung-ueberweisung': 'checkbox/Überweisung',
        'p1-ort': 'text/Ort',
        'p1-datum': 'date/Datum',
        'p1-unterschrift': 'signature/Unterschrift',
      });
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
      // The full assembled projection of the colour fixture: every type and
      // every owned label, so "11/11 types/labels" is pinned and not a claim.
      expect(summary, <String, String>{
        'p0-familienname': 'text/Familienname',
        'p0-vorname': 'text/Vorname',
        'p0-geburtsdatum': 'date/Geburtsdatum',
        'p0-geburtsort': 'text/Geburtsort',
        'p0-betrag': 'number/Betrag in €',
        'p0-zahlung-bar': 'checkbox/Barzahlung',
        'p0-zahlung-ueberweisung': 'checkbox/Überweisung',
        'p0-zahlung-lastschrift': 'checkbox/Lastschrift',
        'p0-unterschrift': 'signature/Unterschrift',
        'p1-bemerkung': 'multiline/Bemerkung',
        'p1-aktenzeichen': 'text/Aktenzeichen',
      });
    },
  );

  test(
    'OCR reads a derived gray image of the same render, never a second render',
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
      // The OCR image is derived from the same render, not the rendered
      // object, and it keeps the render's evidence label.
      expect(identical(request.image, raster.renderedImages.single), isFalse);
      expect(
        identical(
          request.image.evidence,
          raster.renderedImages.single.evidence,
        ),
        isTrue,
      );
      // P1: a derived image is never a key in an adapter-side identity map,
      // so the page display size must travel on the request.
      expect(request.pageWidthPt, _pageWidthPt);
      expect(request.pageHeightPt, _pageHeightPt);
    },
  );

  test('row padding is stripped before the mask and OCR', () async {
    final Uint8List padded = _paddedRgba(sf001[0]!.rgba);
    final _FixtureOcr ocr = _FixtureOcr(sf001Ocr);
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(
        raster: _FixtureRaster(<int, _Render>{
          0: _Render(padded),
        }, strideOverride: _rasterWidthPx * 4 + 64),
        ocr: ocr,
        pages: _pages(1),
      ),
    );
    final FieldSuggestionSet envelope = result.pages.single;
    expect(envelope.status, FieldSuggestionSet.statusComplete);
    expect(envelope.suggestions, isNotEmpty);
    final OcrRequest request = ocr.requests.single;
    expect(request.image.width, _rasterWidthPx);
    expect(request.image.bytesPerRow, _rasterWidthPx);
    expect(request.image.bytes.length, _rasterWidthPx * _rasterHeightPx);
  });

  test(
    'a padded render and a tight render produce the same envelope',
    () async {
      final DocumentAnalysisResult tight = await AnalyzeDocument.run(
        _request(
          raster: _FixtureRaster(<int, _Render>{0: sf001[0]!}),
          ocr: _FixtureOcr(sf001Ocr),
          pages: _pages(1),
        ),
      );
      final DocumentAnalysisResult padded = await AnalyzeDocument.run(
        _request(
          raster: _FixtureRaster(<int, _Render>{
            0: _Render(_paddedRgba(sf001[0]!.rgba)),
          }, strideOverride: _rasterWidthPx * 4 + 64),
          ocr: _FixtureOcr(sf001Ocr),
          pages: _pages(1),
        ),
      );
      expect(
        padded.pages.single.canonicalJson(),
        tight.pages.single.canonicalJson(),
        reason: 'row padding must not change one byte of the projection',
      );
    },
  );

  test('request validation rejects duplicate pages and invalid ids', () {
    expect(
      () => _request(
        raster: _FixtureRaster(<int, _Render>{0: sf001[0]!}),
        ocr: _FixtureOcr(const <int, List<OcrBlock>>{}),
        pages: <DocumentAnalysisPage>[_pages(1).single, _pages(1).single],
      ),
      throwsArgumentError,
    );
    expect(
      () => DocumentAnalysisRequest(
        sourceId: 'not-a-uuid',
        analysisRunId: _analysisRunId,
        pages: _pages(1),
        evidenceClass: 'simulated',
        rasterPort: _FixtureRaster(<int, _Render>{0: sf001[0]!}),
      ),
      throwsArgumentError,
    );
    expect(
      () => DocumentAnalysisRequest(
        sourceId: _sourceId,
        analysisRunId: 'not-a-uuid',
        pages: _pages(1),
        evidenceClass: 'simulated',
        rasterPort: _FixtureRaster(<int, _Render>{0: sf001[0]!}),
      ),
      throwsArgumentError,
    );
    expect(
      () => DocumentAnalysisRequest(
        sourceId: _sourceId,
        analysisRunId: _analysisRunId,
        pages: _pages(1),
        evidenceClass: 'device-plus',
        rasterPort: _FixtureRaster(<int, _Render>{0: sf001[0]!}),
      ),
      throwsArgumentError,
    );
  });

  test(
    'the caller page list and the request pages are never mutated',
    () async {
      final List<DocumentAnalysisPage> pages = <DocumentAnalysisPage>[
        _pages(2)[1],
        _pages(2)[0],
      ];
      final List<DocumentAnalysisPage> snapshot = List<DocumentAnalysisPage>.of(
        pages,
      );
      final DocumentAnalysisRequest request = _request(
        raster: _FixtureRaster(sf001),
        ocr: _FixtureOcr(sf001Ocr),
        pages: pages,
      );
      final DocumentAnalysisResult result = await AnalyzeDocument.run(request);
      expect(pages, orderedEquals(snapshot));
      expect(request.pages, orderedEquals(snapshot));
      expect(result.pages.map((FieldSuggestionSet set) => set.pageIndex), <int>[
        0,
        1,
      ], reason: 'shuffled input is analysed and returned in page order');
      expect(() => request.pages.add(snapshot.first), throwsUnsupportedError);
    },
  );

  test('cancellation excludes every page and never fails one', () async {
    final _FixtureRaster raster = _FixtureRaster(sf001);
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(raster: raster, ocr: _FixtureOcr(sf001Ocr), pages: _pages(2)),
      isCancelled: (int pageIndex) => true,
    );
    expect(result.cancelledPageIndexes, <int>[0, 1]);
    expect(result.pages, isEmpty);
    expect(result.timedOutPageIndexes, isEmpty);
    expect(result.isComplete, isFalse);
    expect(raster.requests, isEmpty, reason: 'no render for a cancelled page');
  });

  test('a token flipped during render cancels that page only', () async {
    bool cancelled = false;
    final _FixtureRaster raster = _FixtureRaster(
      sf001,
      onRendered: (int pageIndex) {
        if (pageIndex == 0) {
          cancelled = true;
        }
      },
    );
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(raster: raster, ocr: _FixtureOcr(sf001Ocr), pages: _pages(2)),
      isCancelled: (int pageIndex) => cancelled && pageIndex == 0,
    );
    expect(result.cancelledPageIndexes, <int>[0]);
    expect(result.pages.single.pageIndex, 1);
    expect(result.pages.single.status, FieldSuggestionSet.statusComplete);
  });

  test('a token flipped during OCR cancels the page before assembly', () async {
    bool cancelled = false;
    final _FixtureOcr ocr = _FixtureOcr(
      sf001Ocr,
      onRecognized: (int pageIndex) => cancelled = true,
    );
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(raster: _FixtureRaster(sf001), ocr: ocr, pages: _pages(1)),
      isCancelled: (int pageIndex) => cancelled,
    );
    expect(result.cancelledPageIndexes, <int>[0]);
    expect(result.pages, isEmpty);
  });

  test('a never-completing cancellation signal changes no page', () async {
    final Completer<void> signal = Completer<void>();
    final DocumentAnalysisResult plain = await AnalyzeDocument.run(
      _request(
        raster: _FixtureRaster(sf001),
        ocr: _FixtureOcr(sf001Ocr),
        pages: _pages(2),
      ),
    );
    final DocumentAnalysisResult watched = await AnalyzeDocument.run(
      _request(
        raster: _FixtureRaster(sf001),
        ocr: _FixtureOcr(sf001Ocr),
        pages: _pages(2),
      ),
      cancellation: signal.future,
    );
    expect(watched.cancelledPageIndexes, isEmpty);
    expect(watched.timedOutPageIndexes, isEmpty);
    for (int index = 0; index < plain.pages.length; index++) {
      expect(
        watched.pages[index].canonicalJson(),
        plain.pages[index].canonicalJson(),
      );
    }
  });

  test('an ambiguous page background is structure-uncertain', () async {
    // Competing background panels: the mask reports an ambiguous background,
    // so the page is uncertain with the structural reason even though a
    // candidate exists. This is the production path for `structure`.
    const int width = _rasterWidthPx;
    const int height = _rasterHeightPx;
    const double pageWidthPt = _pageWidthPt;
    final double scaleX = width / pageWidthPt;
    final double scaleY = height / _pageHeightPt;
    final Uint8List page = Uint8List(width * height * 4)
      ..fillRange(0, width * height * 4, 255);
    const List<List<int>> stripes = <List<int>>[
      <int>[200, 60, 60],
      <int>[60, 200, 60],
      <int>[60, 60, 200],
      <int>[200, 200, 60],
      <int>[60, 200, 200],
      <int>[200, 60, 200],
    ];
    for (int i = 0; i < 14; i++) {
      final int left = ((20 + i * 40) * scaleX).round();
      final int right = ((20 + i * 40 + 40) * scaleX).round();
      final int top = (20 * scaleY).round();
      final int bottom = (820 * scaleY).round();
      final List<int> colour = stripes[i % stripes.length];
      for (int y = top; y < bottom; y++) {
        for (int x = left; x < right; x++) {
          final int offset = (y * width + x) * 4;
          page[offset] = colour[0];
          page[offset + 1] = colour[1];
          page[offset + 2] = colour[2];
          page[offset + 3] = 255;
        }
      }
    }
    void paint(double xPt, double yPt, double wPt, double hPt, int value) {
      final int left = (xPt * scaleX).round();
      final int right = ((xPt + wPt) * scaleX).round();
      final int top = (yPt * scaleY).round();
      final int bottom = ((yPt + hPt) * scaleY).round();
      for (int y = top; y < bottom; y++) {
        for (int x = left; x < right; x++) {
          final int offset = (y * width + x) * 4;
          page[offset] = value;
          page[offset + 1] = value;
          page[offset + 2] = value;
          page[offset + 3] = 255;
        }
      }
    }

    paint(190, 148, 300, 18, 255);
    // The 1.5 pt border of the field.
    paint(190, 148, 300, 1.5, 30);
    paint(190, 164.5, 300, 1.5, 30);
    paint(190, 148, 1.5, 18, 30);
    paint(488.5, 148, 1.5, 18, 30);

    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(
        raster: _FixtureRaster(<int, _Render>{0: _Render(page)}),
        ocr: _FixtureOcr(const <int, List<OcrBlock>>{}),
        pages: _pages(1),
      ),
    );
    final FieldSuggestionSet envelope = result.pages.single;
    expect(envelope.status, FieldSuggestionSet.statusComplete);
    expect(envelope.suggestions, isNotEmpty);
    expect(envelope.pageUncertain, isTrue);
    expect(envelope.uncertaintyReason, 'structure');
  });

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
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(
        raster: _FixtureRaster(<int, _Render>{
          0: _Render(gray),
        }, formatOverride: RasterFormat.gray8),
        ocr: _FixtureOcr(const <int, List<OcrBlock>>{}),
        pages: _pages(1),
      ),
    );
    final FieldSuggestionSet envelope = result.pages.single;
    expect(envelope.status, FieldSuggestionSet.statusFailed);
    expect(envelope.failure!.category, PageAnalysisFailure.rasterization);
    expect(envelope.failure!.messageKey, 'PAGE-001');
    expect(envelope.suggestions, isEmpty);
  });

  test('a raster dimension mismatch is a rasterization failure', () async {
    final Uint8List rgba = Uint8List(_rasterWidthPx * _rasterHeightPx * 4);
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(
        raster: _FixtureRaster(<int, _Render>{
          0: _Render(rgba),
        }, widthOverride: _rasterWidthPx - 1),
        ocr: _FixtureOcr(const <int, List<OcrBlock>>{}),
        pages: _pages(1),
      ),
    );
    final FieldSuggestionSet envelope = result.pages.single;
    expect(envelope.status, FieldSuggestionSet.statusFailed);
    expect(envelope.failure!.category, PageAnalysisFailure.rasterization);
    expect(envelope.failure!.messageKey, 'PAGE-001');
    expect(envelope.failure!.suggestionCount, 0);
  });

  test('page geometry rotation reaches the analysis envelope', () async {
    final PageGeometry geometry = PageGeometry(
      mediaBox: Rect.fromLTWH(0, 0, 72, 144),
      rotation: 90,
    );
    final DocumentAnalysisPage page = DocumentAnalysisPage.fromGeometry(
      pageIndex: 0,
      geometry: geometry,
    );
    expect(page.pageSizePt.width, 144);
    expect(page.pageSizePt.height, 72);
    expect(page.rotation, 90);
    final RasterSize size = RasterSize.fromDisplaySize(
      widthPt: page.pageSizePt.width,
      heightPt: page.pageSizePt.height,
    );
    final DocumentAnalysisResult result = await AnalyzeDocument.run(
      _request(
        raster: _BlankRaster(width: size.widthPx, height: size.heightPx),
        ocr: _FixtureOcr(const <int, List<OcrBlock>>{}),
        pages: <DocumentAnalysisPage>[page],
      ),
    );
    final FieldSuggestionSet envelope = result.pages.single;
    expect(envelope.status, FieldSuggestionSet.statusComplete);
    expect(envelope.rotation, 90);
    expect(envelope.pageSizePt.width, 144);
    expect(envelope.pageSizePt.height, 72);
  });

  test(
    'a post-render pipeline fault maps to internal, not rasterization',
    () async {
      // The port returns an image that satisfies the rasterization guard
      // (rgba8888, exact display-derived dimensions) but violates the mask
      // builder's opaque-alpha precondition. The render therefore succeeds and
      // the fault surfaces after it, in the stage.
      final DocumentAnalysisResult result = await AnalyzeDocument.run(
        _request(
          raster: _FixtureRaster(sf001, alphaOverride: 254),
          ocr: _FixtureOcr(const <int, List<OcrBlock>>{}),
          pages: _pages(1),
        ),
      );
      final FieldSuggestionSet envelope = result.pages.single;
      expect(envelope.status, FieldSuggestionSet.statusFailed);
      expect(envelope.failure!.category, PageAnalysisFailure.internal);
      expect(envelope.failure!.messageKey, 'REC-002');
      expect(envelope.suggestions, isEmpty);
    },
  );

  test(
    'an OCR observation outside the page is rejected, not a failure',
    () async {
      final _FixtureRaster raster = _FixtureRaster(sf001);
      final DocumentAnalysisResult outsideResult = await AnalyzeDocument.run(
        _request(
          raster: raster,
          ocr: _FixtureOcr(<int, List<OcrBlock>>{
            0: <OcrBlock>[
              OcrBlock(
                rect: Rect.fromLTWH(_pageWidthPt, 10, 20, 10),
                text: 'Betrag',
                confidence: 0.9,
              ),
            ],
          }),
          pages: _pages(1),
        ),
      );
      final FieldSuggestionSet outside = outsideResult.pages.single;
      expect(outside.status, FieldSuggestionSet.statusComplete);
      expect(outside.suggestions, isNotEmpty);
      for (final Map<String, Object?> raw in outside.suggestions) {
        expect(_evidenceOf(raw)['ocrUsed'], isFalse);
      }

      // The same observation moved inside the page is accepted, so the
      // difference is the bounds check, not an unrelated OCR failure.
      final DocumentAnalysisResult insideResult = await AnalyzeDocument.run(
        _request(
          raster: _FixtureRaster(sf001),
          ocr: _FixtureOcr(<int, List<OcrBlock>>{
            0: <OcrBlock>[
              OcrBlock(
                rect: Rect.fromLTWH(10, 10, 20, 10),
                text: 'Betrag',
                confidence: 0.9,
              ),
            ],
          }),
          pages: _pages(1),
        ),
      );
      final FieldSuggestionSet inside = insideResult.pages.single;
      expect(inside.status, FieldSuggestionSet.statusComplete);
      expect(
        inside.suggestions.any(
          (Map<String, Object?> raw) => _evidenceOf(raw)['ocrUsed'] == true,
        ),
        isTrue,
      );
    },
  );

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
    // The white page carries zero mask contrast, so the page-level §3.3
    // penalty applies even though a candidate exists. Gating this on
    // `reason != fieldCandidatesFound` would report `normal` here.
    expect(_evidenceOf(envelope.suggestions.single)['contrast'], 'low');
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
      final List<String> roots = <String>[
        for (final String package in <String>[
          'feldexa_core',
          'feldexa_ports',
          'feldexa_recognition',
          'feldexa_export',
          'feldexa_application',
          'feldexa_adapters_android',
          'feldexa_adapters_simulated',
          'feldexa_ui',
          'feldexa_testkit',
        ])
          '${_repositoryRoot.path}/packages/$package/lib',
        // The app composition is production source too: a legacy import there
        // would be reachable at runtime even when the packages are clean.
        '${_repositoryRoot.path}/apps/feldexa_app/lib',
      ];
      final List<File> sources = <File>[
        for (final String root in roots)
          ...Directory(root)
              .listSync(recursive: true)
              .whereType<File>()
              .where((File file) => file.path.endsWith('.dart')),
      ];
      expect(sources, isNotEmpty);
      final RegExp forbidden = RegExp(
        r'(_buildDrafts|TypeInference|FieldInventoryBuilder|'
        r'ColorFieldInventory|StructureComparison|PhotometricQuality|'
        r'GeometryDetector\.detect|ColorPathOptions|ColorPathComposition|'
        r'ColorTextMask|ColorFieldTyping|ColorTypingPlan|'
        r'ExactDuplicateCollapser|replacedExisting|uncomposedSuggestions|'
        r'type_inference\.dart|field_inventory\.dart|color_path\.dart|'
        r'color_field_typing\.dart|color_text_mask\.dart|'
        r'color_field_inventory\.dart|structure_comparison\.dart|'
        r'photometric_quality\.dart|geometry_metrics\.dart|'
        r't389_ab_core\.dart)',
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
