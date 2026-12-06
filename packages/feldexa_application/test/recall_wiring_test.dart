// The reconstruct phase is wired between OCR and assembly.
@TestOn('vm')
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:feldexa_application/src/recognition/analyze_document.dart';
import 'package:feldexa_application/src/recognition/raster_page_stage.dart';
import 'package:feldexa_application/src/recognition/raster_page_stage_runner.dart'
    show RecognitionExecution;
import 'package:feldexa_core/feldexa_core.dart';
import 'package:feldexa_ports/feldexa_ports.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:feldexa_recognition/src/page_analysis.dart';
import 'package:feldexa_recognition/src/suggestion_schema.dart';
import 'package:feldexa_recognition/src/raster.dart' show RasterSize;
import 'package:flutter_test/flutter_test.dart';

const double _pageWidthPt = 300;
const double _pageHeightPt = 200;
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

final RasterSize _size = RasterSize.fromDisplaySize(
  widthPt: _pageWidthPt,
  heightPt: _pageHeightPt,
);

Uint8List _syntheticPage() {
  final int width = _size.widthPx;
  final int height = _size.heightPx;
  final Uint8List rgba = Uint8List(width * height * 4)
    ..fillRange(0, width * height * 4, 255);
  final double scaleX = width / _pageWidthPt;
  final double scaleY = height / _pageHeightPt;
  int px(double value, double scale) => (value * scale).round();
  void black(DisplayRect rect) {
    final int left = px(rect.x, scaleX);
    final int top = px(rect.y, scaleY);
    final int right = px(rect.x + rect.width, scaleX);
    final int bottom = px(rect.y + rect.height, scaleY);
    for (int y = math.max(0, top); y < math.min(height, bottom); y++) {
      for (int x = math.max(0, left); x < math.min(width, right); x++) {
        final int offset = (y * width + x) * 4;
        rgba[offset] = 0;
        rgba[offset + 1] = 0;
        rgba[offset + 2] = 0;
      }
    }
  }

  const double stroke = 0.72;
  final DisplayRect cell = DisplayRect(x: 50, y: 40, width: 200, height: 40);
  black(DisplayRect(x: cell.x, y: cell.y, width: cell.width, height: stroke));
  black(
    DisplayRect(
      x: cell.x,
      y: cell.y + cell.height - stroke,
      width: cell.width,
      height: stroke,
    ),
  );
  black(DisplayRect(x: cell.x, y: cell.y, width: stroke, height: cell.height));
  black(
    DisplayRect(
      x: cell.x + cell.width - stroke,
      y: cell.y,
      width: stroke,
      height: cell.height,
    ),
  );
  // Printed caption: many short glyph runs per row, the layout that makes the
  // production large-field text filter reject the whole cell (a solid bar
  // would remain a plausible field).
  for (int row = 0; row < 3; row++) {
    final double y = 44 + row * 1.5;
    for (double x = 58; x < 238; x += 2.2) {
      black(DisplayRect(x: x, y: y, width: 1, height: 0.36));
    }
  }
  // A second, ordinary framed cell the detector does keep; the reconstruction
  // must append after it, never replace it.
  final DisplayRect small = DisplayRect(x: 50, y: 120, width: 80, height: 20);
  black(
    DisplayRect(x: small.x, y: small.y, width: small.width, height: stroke),
  );
  black(
    DisplayRect(
      x: small.x,
      y: small.y + small.height - stroke,
      width: small.width,
      height: stroke,
    ),
  );
  black(
    DisplayRect(x: small.x, y: small.y, width: stroke, height: small.height),
  );
  black(
    DisplayRect(
      x: small.x + small.width - stroke,
      y: small.y,
      width: stroke,
      height: small.height,
    ),
  );
  return rgba;
}

final class _SyntheticRaster implements PageRasterPort {
  _SyntheticRaster(this.rgba);

  final Uint8List rgba;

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
    return RasterImage(
      bytes: rgba,
      width: _size.widthPx,
      height: _size.heightPx,
      bytesPerRow: _size.widthPx * 4,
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

final class _SyntheticOcr implements OcrPort {
  @override
  CapabilityDescriptor get descriptor => _ocrDescriptor;

  @override
  Future<List<OcrBlock>> recognize(OcrRequest request) async {
    return <OcrBlock>[
      OcrBlock(
        rect: Rect.fromLTWH(58, 41, 80, 8),
        text: 'Name',
        confidence: 0.95,
        lines: <OcrLine>[
          OcrLine(
            rect: Rect.fromLTWH(58, 41, 80, 7),
            text: 'Name',
            confidence: 0.95,
          ),
        ],
      ),
    ];
  }

  @override
  Future<void> dispose() async {}
}

DocumentAnalysisRequest _request(Uint8List rgba) {
  return DocumentAnalysisRequest(
    sourceId: _sourceId,
    analysisRunId: _analysisRunId,
    pages: <DocumentAnalysisPage>[
      DocumentAnalysisPage(
        pageIndex: 0,
        pageSizePt: PageDisplaySize(_pageWidthPt, _pageHeightPt),
      ),
    ],
    evidenceClass: 'simulated',
    rasterPort: _SyntheticRaster(rgba),
    ocrPort: _SyntheticOcr(),
  );
}

void main() {
  test(
    'reconstruct phase appends only, after OCR and before assembly',
    () async {
      final Uint8List rgba = _syntheticPage();
      final RasterPageStageOutcome debugDetect = runRasterPageStage(
        RasterPageStageTask.detect(
          pageIndex: 0,
          rgba: rgba,
          width: _size.widthPx,
          height: _size.heightPx,
          pageWidthPt: _pageWidthPt,
          pageHeightPt: _pageHeightPt,
        ),
      );
      expect(debugDetect.detection!.fields, hasLength(1));
      final RasterPageStageOutcome debugReconstruct = runRasterPageStage(
        RasterPageStageTask.reconstruct(
          pageIndex: 0,
          pageWidthPt: _pageWidthPt,
          pageHeightPt: _pageHeightPt,
          rgba: rgba,
          width: _size.widthPx,
          height: _size.heightPx,
          candidates: debugDetect.detection!.fields,
          labels: <LabelObservation>[
            LabelObservation(
              text: 'Name',
              rect: DisplayRect(x: 58, y: 41, width: 80, height: 7),
              ocrConfidence: 0.95,
            ),
          ],
          ocrUsed: true,
          pageContrastLow: false,
        ),
      );
      expect(debugReconstruct.reconstruction!.evidence.accepted, 1);
      expect(
        debugReconstruct.reconstruction!.reconstructed.single.id,
        'r_p0_0001',
      );
      final DocumentAnalysisResult baseline = await AnalyzeDocument.run(
        _request(rgba),
        execution: RecognitionExecution.inline,
      );
      final DocumentAnalysisResult withRecall = await AnalyzeDocument.run(
        _request(rgba),
        execution: RecognitionExecution.inline,
        recallReconstruction: true,
      );
      expect(baseline.pages.single.status, FieldSuggestionSet.statusComplete);
      expect(withRecall.pages.single.status, FieldSuggestionSet.statusComplete);
      final List<Map<String, Object?>> before =
          baseline.pages.single.suggestions;
      final List<Map<String, Object?>> after =
          withRecall.pages.single.suggestions;
      expect(before, hasLength(1));
      expect(after, hasLength(2));
      final Map<String, Object?> baselineItem = before.single;
      final List<Map<String, Object?>> kept = after
          .where(
            (Map<String, Object?> item) =>
                item['rect'].toString() == baselineItem['rect'].toString(),
          )
          .toList();
      expect(kept, hasLength(1), reason: 'the detector field is preserved');
      expect(kept.single['proposedType'], baselineItem['proposedType']);
      // Typing is re-run on the amended inventory, so label ownership is
      // evidence, not identity; the physical field rect and type must not move.
      final List<Map<String, Object?>> added = after
          .where(
            (Map<String, Object?> item) =>
                item['rect'].toString() != baselineItem['rect'].toString(),
          )
          .toList();
      expect(added, hasLength(1));
      expect(added.single['rect'], <String, Object?>{
        'x': 53.0,
        'y': 47.5,
        'width': 194.0,
        'height': 29.5,
      });
    },
  );

  test('the reconstruct phase returns the frozen inventory on no OCR', () {
    final Uint8List rgba = _syntheticPage();
    final RasterPageStageOutcome detected = runRasterPageStage(
      RasterPageStageTask.detect(
        pageIndex: 0,
        rgba: rgba,
        width: _size.widthPx,
        height: _size.heightPx,
        pageWidthPt: _pageWidthPt,
        pageHeightPt: _pageHeightPt,
      ),
    );
    final RasterPageStageOutcome reconstructed = runRasterPageStage(
      RasterPageStageTask.reconstruct(
        pageIndex: 0,
        pageWidthPt: _pageWidthPt,
        pageHeightPt: _pageHeightPt,
        rgba: rgba,
        width: _size.widthPx,
        height: _size.heightPx,
        candidates: detected.detection!.fields,
        labels: const <LabelObservation>[],
        ocrUsed: false,
        pageContrastLow: false,
      ),
    );
    expect(reconstructed.isFailed, isFalse);
    expect(reconstructed.reconstruction!.reconstructed, isEmpty);
    expect(
      reconstructed.reconstruction!.candidates.length,
      detected.detection!.fields.length,
    );
  });
}
