// FEX-DE-10H: the OCR input must keep printed label ink inside a detected
// field. The production text mask paints every detected rectangle white, so a
// label the detector folded into a field (Wohngeld page 1: `Name` in
// f_p0_0009, `ja`/`nein` in f_p0_0032) reaches OCR as blank paper. The
// detector and the text mask stay unchanged; only the OCR hand-off changes.
//
// RED evidence: before the fix `toOcrInput()` returned the masked gray page and
// both inside-field ink counts were 0. GREEN: the hand-off returns the original
// rendered page and restores the printed ink while `grayBytes` (the detector
// mask) still white-outs the same rectangles.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/raster.dart' show PixelRect;
import 'package:feldexa_recognition/src/text_mask.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/package_root.dart';

const double _pageWidthPt = 595.32;
const double _pageHeightPt = 841.92;

/// Dark ink inside one pixel span of a gray8 image.
int _darkPixels(TextMaskOcrInput image, DisplayRect rect) {
  final PixelRect span = TextMaskBuilder.pixelRectForDisplayRect(
    rect: rect,
    widthPx: image.width,
    heightPx: image.height,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
  );
  final Uint8List bytes = image.bytes;
  int dark = 0;
  for (int y = span.top; y < span.bottom; y++) {
    final int row = y * image.bytesPerRow;
    for (int x = span.left; x < span.right; x++) {
      if (bytes[row + x] < 64) {
        dark++;
      }
    }
  }
  return dark;
}

/// Dark ink inside one pixel span of the built text mask.
int _maskDarkPixels(TextMaskResult mask, DisplayRect rect) {
  final PixelRect span = TextMaskBuilder.pixelRectForDisplayRect(
    rect: rect,
    widthPx: mask.widthPx,
    heightPx: mask.heightPx,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
  );
  int dark = 0;
  for (int y = span.top; y < span.bottom; y++) {
    for (int x = span.left; x < span.right; x++) {
      if (mask.luminanceAt(x, y) < 64) {
        dark++;
      }
    }
  }
  return dark;
}

Future<Uint8List> _loadPageRgba() async {
  final File file = File(
    '${packageRoot.path}/test/fixtures/t10h/wohngeld-p1.png',
  );
  final ui.Codec codec = await ui.instantiateImageCodec(file.readAsBytesSync());
  final ui.FrameInfo frame = await codec.getNextFrame();
  final ByteData? data = await frame.image.toByteData(
    format: ui.ImageByteFormat.rawRgba,
  );
  if (data == null) {
    throw StateError('could not decode ${file.path}');
  }
  expect(frame.image.width, 1654);
  expect(frame.image.height, 2339);
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

void main() {
  late Uint8List rgba;
  late FormFieldMask fieldMask;
  late FormFieldDetection detection;

  setUpAll(() async {
    rgba = await _loadPageRgba();
    fieldMask = FormFieldMaskBuilder.build(
      rgba: rgba,
      widthPx: 1654,
      heightPx: 2339,
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
      pageIndex: 0,
    );
    detection = FormFieldDetector.detect(fieldMask);
  });

  /// The two Wohngeld page-1 fields that swallowed printed labels.
  DisplayRect labelField(String id) => detection.fields
      .firstWhere((FormFieldCandidate field) => field.id == id)
      .rect;

  test('OCR input keeps inside-field label ink (Name, ja/nein)', () {
    final TextMaskResult mask = TextMaskBuilder.build(
      rgba: rgba,
      mask: fieldMask,
      fields: detection.fields,
    );
    final TextMaskOcrInput ocr = mask.toOcrInput();

    // The production hand-off must carry the printed ink of both swallowed
    // labels.
    expect(
      _darkPixels(ocr, labelField('f_p0_0009')),
      greaterThan(0),
      reason: 'the `Name` label must reach OCR as dark ink',
    );
    expect(
      _darkPixels(ocr, labelField('f_p0_0032')),
      greaterThan(0),
      reason: 'the `ja`/`nein` options must reach OCR as dark ink',
    );

    // The detector input is unchanged: the text mask still paints both fields
    // white. Only the OCR hand-off differs.
    expect(_maskDarkPixels(mask, labelField('f_p0_0009')), 0);
    expect(_maskDarkPixels(mask, labelField('f_p0_0032')), 0);
  });

  test('the legacy text-mask hand-off still erases the same ink (A/B flag)', () {
    final TextMaskResult legacy = TextMaskBuilder.build(
      rgba: rgba,
      mask: fieldMask,
      fields: detection.fields,
      config: const TextMaskConfig(ocrInputSource: OcrInputSource.textMask),
    );
    expect(legacy.ocrInputSource, OcrInputSource.textMask);
    expect(_darkPixels(legacy.toOcrInput(), labelField('f_p0_0009')), 0);
    expect(_darkPixels(legacy.toOcrInput(), labelField('f_p0_0032')), 0);

    // The flag selects the OCR image only; the element mask is byte-identical.
    final TextMaskResult original = TextMaskBuilder.build(
      rgba: rgba,
      mask: fieldMask,
      fields: detection.fields,
    );
    expect(original.ocrInputSource, OcrInputSource.originalPage);
    expect(original.grayBytes, legacy.grayBytes);
  });

  test('the OCR hand-off keeps the gray8 layout contract', () {
    final TextMaskResult mask = TextMaskBuilder.build(
      rgba: rgba,
      mask: fieldMask,
      fields: detection.fields,
    );
    final TextMaskOcrInput ocr = mask.toOcrInput();
    expect(ocr.width, mask.widthPx);
    expect(ocr.height, mask.heightPx);
    expect(ocr.bytesPerRow, mask.widthPx);
    expect(ocr.format, 'gray8');
    expect(ocr.bytes.length, mask.widthPx * mask.heightPx);
  });
}
