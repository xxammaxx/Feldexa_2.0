// Regression for the T402 cutover OCR seam (production path).
//
// The production pipeline hands OCR the *derived* text mask, which no raster
// adapter ever rendered. The Android `OcrPort` must therefore take the source
// page display size from the request; an adapter-side identity map cannot know
// this image. This test runs the real use case (`AnalyzeDocument.run`) with the
// real `AndroidOcrClient` over a mocked channel and fails if the page size does
// not reach the channel (the client used to throw `UnsupportedOperationException`
// and the pipeline silently degraded to geometry-only).
@TestOn('vm')
library;

import 'dart:async';

import 'package:feldexa_adapters_android/feldexa_adapters_android.dart';
import 'package:feldexa_application/src/recognition/analyze_document.dart';
import 'package:feldexa_core/feldexa_core.dart';
import 'package:feldexa_ports/feldexa_ports.dart';
import 'package:feldexa_recognition/src/page_analysis.dart';
import 'package:feldexa_recognition/src/suggestion_schema.dart'
    show PageDisplaySize;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;
const int _rasterWidthPx = 1654;
const int _rasterHeightPx = 2339;
const String _sourceId = '11111111-1111-4111-8111-111111111111';
const String _analysisRunId = '22222222-2222-4222-8222-222222222222';
const String _operationId = '123e4567-e89b-42d3-a456-426614174003';

/// One opaque white page with a black 300 x 30 pt field box at (100, 300).
Uint8List _boxedPage() {
  final Uint8List rgba = Uint8List(_rasterWidthPx * _rasterHeightPx * 4)
    ..fillRange(0, _rasterWidthPx * _rasterHeightPx * 4, 255);
  const double scale = 200 / 72;
  void fillRect(double xPt, double yPt, double widthPt, double heightPt) {
    final int left = (xPt * scale).round();
    final int top = (yPt * scale).round();
    final int right = (xPt * scale + widthPt * scale).round();
    final int bottom = (yPt * scale + heightPt * scale).round();
    for (int y = top; y < bottom; y++) {
      for (int x = left; x < right; x++) {
        final int offset = (y * _rasterWidthPx + x) * 4;
        rgba[offset] = 0;
        rgba[offset + 1] = 0;
        rgba[offset + 2] = 0;
      }
    }
  }

  fillRect(100, 300, 300, 1);
  fillRect(100, 329, 300, 1);
  fillRect(100, 300, 1, 30);
  fillRect(399, 300, 1, 30);
  return rgba;
}

final class _FakeRaster implements PageRasterPort {
  _FakeRaster(this.rgba);

  final Uint8List rgba;
  final List<RasterRequest> requests = <RasterRequest>[];

  @override
  CapabilityDescriptor get descriptor => CapabilityDescriptor(
    kind: CapabilityKind.pageRaster,
    adapterId: 'test.raster.v1',
    version: '1',
    isSimulated: false,
    evidence: CapabilityEvidence(
      evidenceClass: EvidenceClass.none,
      adapterId: 'test.raster.v1',
    ),
  );

  @override
  Future<PageGeometry> pageDimensions(String sourceId, int pageIndex) async {
    return PageGeometry(
      mediaBox: Rect.fromLTWH(0, 0, _pageWidthPt, _pageHeightPt),
    );
  }

  @override
  Future<RasterImage> renderPage(RasterRequest request) async {
    requests.add(request);
    return RasterImage(
      bytes: rgba,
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MethodChannel channel;
  late List<MethodCall> calls;
  late StreamController<Object?> results;

  setUp(() {
    calls = <MethodCall>[];
    results = StreamController<Object?>();
    channel = const MethodChannel('de.feldexa/platform');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call);
          return <String, Object?>{
            'schemaVersion': 1,
            'ok': true,
            'data': <String, Object?>{'operationId': _operationId},
          };
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await results.close();
  });

  test(
    'the real Android OCR client keeps OCR active on the derived text mask',
    () async {
      final AndroidOperationClient operations = AndroidOperationClient(
        channel: channel,
        results: results.stream,
      );
      final AndroidOcrClient ocr = AndroidOcrClient(operations: operations);
      final _FakeRaster raster = _FakeRaster(_boxedPage());
      final Future<DocumentAnalysisResult> analysis = AnalyzeDocument.run(
        DocumentAnalysisRequest(
          sourceId: _sourceId,
          analysisRunId: _analysisRunId,
          pages: <DocumentAnalysisPage>[
            DocumentAnalysisPage(
              pageIndex: 0,
              pageSizePt: PageDisplaySize(_pageWidthPt, _pageHeightPt),
            ),
          ],
          evidenceClass: 'emulator',
          rasterPort: raster,
          ocrPort: ocr,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      results.add(<String, Object?>{
        'schemaVersion': 1,
        'event': 'operation.result',
        'operationId': _operationId,
        'ok': true,
        'data': <String, Object?>{
          'blocks': <Object?>[
            <String, Object?>{
              'text': 'Betrag',
              'rect': <String, Object?>{
                'x': 40.0,
                'y': 305.0,
                'width': 50.0,
                'height': 10.0,
              },
              'confidence': 0.95,
              'lines': <Object?>[
                <String, Object?>{
                  'text': 'Betrag',
                  'rect': <String, Object?>{
                    'x': 40.0,
                    'y': 305.0,
                    'width': 50.0,
                    'height': 10.0,
                  },
                  'confidence': 0.95,
                },
              ],
            },
          ],
        },
      });
      final DocumentAnalysisResult result = await analysis;

      // The channel call carried the page display size of the derived mask.
      final MethodCall call = calls.singleWhere(
        (MethodCall call) => call.method == 'ocr.recognize',
      );
      final Map<Object?, Object?> payload =
          call.arguments as Map<Object?, Object?>;
      expect(payload['format'], 'gray8');
      expect(payload['imageWidth'], _rasterWidthPx);
      expect(payload['imageHeight'], _rasterHeightPx);
      expect(payload['pageWidthPt'], _pageWidthPt);
      expect(payload['pageHeightPt'], _pageHeightPt);

      // OCR actually contributed: no geometry-only fallback.
      final FieldSuggestionSet envelope = result.pages.single;
      expect(envelope.status, FieldSuggestionSet.statusComplete);
      expect(envelope.suggestions, isNotEmpty);
      final Map<String, Object?> suggestion = envelope.suggestions.single;
      final Map<String, Object?> evidence =
          suggestion['evidence']! as Map<String, Object?>;
      expect(evidence['ocrUsed'], isTrue);
      expect(suggestion['labelText'], 'Betrag');
      expect(suggestion['proposedType'], 'number');
      expect(raster.requests, hasLength(1));
      await operations.dispose();
    },
  );
}
