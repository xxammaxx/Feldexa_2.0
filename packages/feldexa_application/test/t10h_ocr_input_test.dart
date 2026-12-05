// FEX-DE-10H: production OCR-input regression on a real form page.
//
// The detector swallows printed labels on Wohngeld page 1 (`Name` in
// f_p0_0009, `ja`/`nein` in f_p0_0032). `AnalyzeDocument` used to hand OCR the
// whitened text mask, so those labels arrived blank. The product port keeps
// field detection on its mask and gives OCR the original rendered gray page.
//
// RED evidence: before the fix the two inside-field dark counts were 0.
// GREEN: both counts equal the dark counts of the rendered page itself.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:feldexa_application/src/recognition/analyze_document.dart';
import 'package:feldexa_application/src/recognition/raster_page_stage_runner.dart'
    show RecognitionExecution;
import 'package:feldexa_core/feldexa_core.dart';
import 'package:feldexa_ports/feldexa_ports.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/raster.dart' show PixelRect;
import 'package:feldexa_recognition/src/suggestion_schema.dart'
    show PageDisplaySize;
import 'package:feldexa_recognition/src/text_mask.dart' show TextMaskBuilder;
import 'package:flutter_test/flutter_test.dart';

import 'support/package_root.dart';

const double _pageWidthPt = 595.32;
const double _pageHeightPt = 841.92;
const int _rasterWidthPx = 1654;
const int _rasterHeightPx = 2339;
const String _sourceId = '11111111-1111-4111-8111-111111111111';
const String _analysisRunId = '22222222-2222-4222-8222-222222222222';

/// The two fields the Wohngeld page-1 detector folds printed labels into
/// (FEX-DE-10A inventory ids f_p0_0009 and f_p0_0032).
final DisplayRect _nameField = DisplayRect(
  x: 56.875,
  y: 338.0,
  width: 262.0,
  height: 41.75,
);
final DisplayRect _checkField = DisplayRect(
  x: 468.25,
  y: 550.75,
  width: 79.25,
  height: 17.25,
);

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

Future<Uint8List> _loadPageRgba() async {
  final File file = File(
    '${packageRoot.parent.path}/feldexa_recognition/test/fixtures/t10h/'
    'wohngeld-p1.png',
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
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

PixelRect _span(DisplayRect rect) => TextMaskBuilder.pixelRectForDisplayRect(
  rect: rect,
  widthPx: _rasterWidthPx,
  heightPx: _rasterHeightPx,
  pageWidthPt: _pageWidthPt,
  pageHeightPt: _pageHeightPt,
);

int _luminance601(int red, int green, int blue) =>
    (299 * red + 587 * green + 114 * blue + 500) ~/ 1000;

int _darkPixelsRgba(Uint8List rgba, DisplayRect rect) {
  final PixelRect span = _span(rect);
  int dark = 0;
  for (int y = span.top; y < span.bottom; y++) {
    for (int x = span.left; x < span.right; x++) {
      final int offset = (y * _rasterWidthPx + x) * 4;
      final int luminance = _luminance601(
        rgba[offset],
        rgba[offset + 1],
        rgba[offset + 2],
      );
      if (luminance < 64) {
        dark++;
      }
    }
  }
  return dark;
}

int _darkPixelsGray(RasterImage image, DisplayRect rect) {
  final PixelRect span = _span(rect);
  final Uint8List bytes = image.bytes;
  int dark = 0;
  for (int y = span.top; y < span.bottom; y++) {
    for (int x = span.left; x < span.right; x++) {
      if (bytes[y * image.bytesPerRow + x] < 64) {
        dark++;
      }
    }
  }
  return dark;
}

final class _FixtureRaster implements PageRasterPort {
  _FixtureRaster(this.rgba);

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
    final RasterImage image = RasterImage(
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
    return image;
  }

  @override
  Future<void> evict(String sourceId) async {}
}

final class _CapturingOcr implements OcrPort {
  final List<OcrRequest> requests = <OcrRequest>[];

  @override
  CapabilityDescriptor get descriptor => _ocrDescriptor;

  @override
  Future<List<OcrBlock>> recognize(OcrRequest request) async {
    requests.add(request);
    return const <OcrBlock>[];
  }

  @override
  Future<void> dispose() async {}
}

DocumentAnalysisRequest _request(PageRasterPort raster, OcrPort ocr) {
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
    rasterPort: raster,
    ocrPort: ocr,
  );
}

void main() {
  test(
    'the OCR hand-off keeps inside-field label ink (Name, ja/nein)',
    () async {
      final Uint8List rgba = await _loadPageRgba();
      final _FixtureRaster raster = _FixtureRaster(rgba);
      final _CapturingOcr ocr = _CapturingOcr();

      await AnalyzeDocument.run(
        _request(raster, ocr),
        execution: RecognitionExecution.inline,
      );

      final OcrRequest request = ocr.requests.single;
      expect(request.image.format, RasterFormat.gray8);
      expect(request.image.width, _rasterWidthPx);
      expect(request.image.height, _rasterHeightPx);
      expect(request.image.bytesPerRow, _rasterWidthPx);
      expect(request.image.bytes.length, _rasterWidthPx * _rasterHeightPx);
      expect(request.pageWidthPt, _pageWidthPt);
      expect(request.pageHeightPt, _pageHeightPt);

      // The rendered page really contains the label ink inside both fields.
      expect(_darkPixelsRgba(rgba, _nameField), greaterThan(0));
      expect(_darkPixelsRgba(rgba, _checkField), greaterThan(0));

      // The OCR image carries exactly that printed ink, not a blank field.
      expect(_darkPixelsGray(request.image, _nameField), greaterThan(0));
      expect(_darkPixelsGray(request.image, _checkField), greaterThan(0));
      expect(
        _darkPixelsGray(request.image, _nameField),
        _darkPixelsRgba(rgba, _nameField),
      );
      expect(
        _darkPixelsGray(request.image, _checkField),
        _darkPixelsRgba(rgba, _checkField),
      );
    },
  );
}
