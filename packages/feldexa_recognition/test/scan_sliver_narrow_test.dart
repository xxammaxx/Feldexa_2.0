// FEX-DE-SCAN-NARROW: the retained scan-quality rule and the real-form
// regression it must not reintroduce.
//
// These are synthetic host tests. They pin two behaviors:
//
//  * a slightly rotated enclosing frame still yields its field because thin,
//    border-adjacent frame slivers are not counted as interior ink, and
//  * a small printed fragment (the 8-12 pt extra-candidate class observed on
//    the Wohngeld fixture) keeps its full ink measurement and is not emitted.
//
// They are not real-scan evidence; the real Wohngeld run is the acceptance
// gate for the parent task.

@TestOn('vm')
library;

import 'dart:math' as math;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const List<int> _ink = <int>[28, 28, 28];
const List<int> _paper = <int>[250, 250, 250];
const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;

FormFieldMask _mask(SyntheticFormPage page) => FormFieldMaskBuilder.build(
  rgba: page.rgba,
  widthPx: page.widthPx,
  heightPx: page.heightPx,
  pageWidthPt: page.pageWidthPt,
  pageHeightPt: page.pageHeightPt,
  pageIndex: 0,
);

List<FormFieldCandidate> _detected(SyntheticFormPage page) =>
    FormFieldDetector.detect(_mask(page)).fields;

DisplayRect _rect(double x, double y, double width, double height) =>
    DisplayRect(x: x, y: y, width: width, height: height);

double _iou(DisplayRect a, DisplayRect b) {
  final double left = math.max(a.x, b.x);
  final double top = math.max(a.y, b.y);
  final double right = math.min(a.x + a.width, b.x + b.width);
  final double bottom = math.min(a.y + a.height, b.y + b.height);
  if (right <= left || bottom <= top) {
    return 0;
  }
  final double intersection = (right - left) * (bottom - top);
  final double union = a.width * a.height + b.width * b.height - intersection;
  return union > 0 ? intersection / union : 0;
}

/// The five declared fields of the coloured rotation scene: four text fields
/// (one framed) and one checkbox, each with a printed label run on its left.
final List<DisplayRect> _rotationFields = <DisplayRect>[
  DisplayRect(x: 200, y: 120, width: 300, height: 18),
  DisplayRect(x: 200, y: 176, width: 300, height: 18),
  DisplayRect(x: 200, y: 232, width: 120, height: 18),
  DisplayRect(x: 200, y: 290, width: 300, height: 60),
  DisplayRect(x: 200, y: 380, width: 12, height: 12),
];

SyntheticFormPage _rotationScene(int dpi) {
  final SyntheticFormPage page = SyntheticFormPage(
    dpi: dpi,
    background: _ocher,
  );
  for (final DisplayRect field in _rotationFields) {
    for (int i = 0; i < 6; i++) {
      page.fillRectPt(60 + i * 10, field.y + 5, 8, 8, _ink);
    }
  }
  for (final DisplayRect field in _rotationFields) {
    page.fillRectPt(field.x, field.y, field.width, field.height, _white);
  }
  page.strokeRectPt(200, 176, 300, 18, 1.2, _ink);
  return page;
}

/// Rotates one page about its centre with the same inverse-mapped bilinear
/// sampling the production renderer's upright output approximates. The page
/// geometry is unchanged; the detector reports axis-aligned envelopes.
SyntheticFormPage _rotate(SyntheticFormPage source, double degrees) {
  final double radians = degrees * math.pi / 180;
  final double c = math.cos(radians);
  final double s = math.sin(radians);
  final double aspect = source.pageWidthPt / source.pageHeightPt;
  final SyntheticFormPage dest = SyntheticFormPage(
    dpi: source.dpi,
    background: _paper,
    pageWidthPt: source.pageWidthPt,
    pageHeightPt: source.pageHeightPt,
  );
  final int width = source.widthPx;
  final int height = source.heightPx;
  for (int y = 0; y < height; y++) {
    final double py = (y + 0.5) / height;
    for (int x = 0; x < width; x++) {
      final double px = (x + 0.5) / width;
      final double dx = px - 0.5;
      final double dy = py - 0.5;
      final double ix = 0.5 + dx * c + dy * s / aspect;
      final double iy = 0.5 - dx * s * aspect + dy * c;
      if (ix < 0 || iy < 0 || ix >= 1 || iy >= 1) {
        continue;
      }
      final double sx = ix * width - 0.5;
      final double sy = iy * height - 0.5;
      final int x0 = sx.floor().clamp(0, width - 1);
      final int y0 = sy.floor().clamp(0, height - 1);
      final int x1 = (x0 + 1).clamp(0, width - 1);
      final int y1 = (y0 + 1).clamp(0, height - 1);
      final double fx = (sx - x0).clamp(0.0, 1.0);
      final double fy = (sy - y0).clamp(0.0, 1.0);
      final int offset = (y * width + x) * 4;
      for (int channel = 0; channel < 3; channel++) {
        final double top =
            source.rgba[(y0 * width + x0) * 4 + channel] * (1 - fx) +
            source.rgba[(y0 * width + x1) * 4 + channel] * fx;
        final double bottom =
            source.rgba[(y1 * width + x0) * 4 + channel] * (1 - fx) +
            source.rgba[(y1 * width + x1) * 4 + channel] * fx;
        dest.rgba[offset + channel] = (top * (1 - fy) + bottom * fy)
            .round()
            .clamp(0, 255);
      }
      dest.rgba[offset + 3] = 255;
    }
  }
  return dest;
}

/// The axis-aligned envelope of [rect] after the same rotation, in points.
DisplayRect _transformedEnvelope(DisplayRect rect, double degrees) {
  final double radians = degrees * math.pi / 180;
  final double c = math.cos(radians);
  final double s = math.sin(radians);
  final double aspect = _pageWidthPt / _pageHeightPt;
  final double centerX = _pageWidthPt / 2;
  final double centerY = _pageHeightPt / 2;
  double minX = double.infinity;
  double minY = double.infinity;
  double maxX = double.negativeInfinity;
  double maxY = double.negativeInfinity;
  for (final double px in <double>[rect.x, rect.x + rect.width]) {
    for (final double py in <double>[rect.y, rect.y + rect.height]) {
      final double dx = (px - centerX) / _pageWidthPt;
      final double dy = (py - centerY) / _pageHeightPt;
      final double nx = 0.5 + dx * c - dy * s / aspect;
      final double ny = 0.5 + dx * s * aspect + dy * c;
      final double x = nx * _pageWidthPt;
      final double y = ny * _pageHeightPt;
      minX = math.min(minX, x);
      minY = math.min(minY, y);
      maxX = math.max(maxX, x);
      maxY = math.max(maxY, y);
    }
  }
  return _rect(minX, minY, maxX - minX, maxY - minY);
}

/// A 300 x 100 pt frame crossed by five solid printed bars that are
/// 4-connected to the left stroke. The bars are printed content, not frame
/// material, so the sliver rule must not discount them into an empty field.
SyntheticFormPage _printedBarsTouchingFrame(int dpi) {
  final SyntheticFormPage page = SyntheticFormPage(
    dpi: dpi,
    background: _paper,
  );
  page.strokeRectPt(200, 200, 300, 100, 1.2, _ink);
  for (final double y in <double>[210, 230, 250, 270, 290]) {
    page.fillRectPt(201, y, 149, 6, _ink);
  }
  return page;
}

/// A small white field on a coloured form background with four thin printed
/// strokes that touch its left edge. This is the tiny printed-fragment class:
/// the strokes are border-connected and thin, so a size-independent sliver
/// rule discounts them and turns the fragment into a candidate. The candidate
/// is too small to be a real fillable field.
SyntheticFormPage _tinyPrintedFragment(int dpi, {int strokes = 4}) {
  final SyntheticFormPage page = SyntheticFormPage(
    dpi: dpi,
    background: _ocher,
  );
  page.fillRectPt(30, 30, 8, 12, _white);
  for (int i = 0; i < strokes; i++) {
    final double y = 30 + (i + 1) * 12 / (strokes + 1);
    page.drawLinePt(30, y, 34, y, 1.0, _ink);
  }
  return page;
}

/// Draws one 300 pt rule and cuts an exact pixel-wide dropout at its centre.
SyntheticFormPage _centredDropout(int dpi, int gapPx) {
  final SyntheticFormPage page = SyntheticFormPage(
    dpi: dpi,
    background: _paper,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
  );
  page.drawLinePt(200, 138, 500, 138, 1.2, _ink);
  final int gapLeft = page.pixelX(350) - gapPx ~/ 2;
  final int lineTop = page.pixelY(138) - 2;
  for (int y = lineTop; y < lineTop + 5; y++) {
    for (int x = gapLeft; x < gapLeft + gapPx; x++) {
      page.setPixel(x, y, _paper);
    }
  }
  return page;
}

void main() {
  test('+1 degree rotation keeps every field separable', () {
    final List<FormFieldCandidate> detected = _detected(
      _rotate(_rotationScene(200), 1),
    );
    expect(detected, hasLength(_rotationFields.length));
    for (final DisplayRect field in _rotationFields) {
      final DisplayRect envelope = _transformedEnvelope(field, 1);
      final double best = detected
          .map((FormFieldCandidate candidate) => _iou(candidate.rect, envelope))
          .reduce(math.max);
      expect(best, greaterThanOrEqualTo(0.5), reason: 'field $field');
    }
  });

  test('+3 degree rotation keeps every field separable', () {
    final List<FormFieldCandidate> detected = _detected(
      _rotate(_rotationScene(200), 3),
    );
    expect(detected, hasLength(_rotationFields.length));
    for (final DisplayRect field in _rotationFields) {
      final DisplayRect envelope = _transformedEnvelope(field, 3);
      final double best = detected
          .map((FormFieldCandidate candidate) => _iou(candidate.rect, envelope))
          .reduce(math.max);
      expect(best, greaterThanOrEqualTo(0.5), reason: 'field $field');
    }
  });

  test('printed bars touching a frame are not a new field', () {
    for (final int dpi in <int>[150, 200, 300]) {
      final List<FormFieldCandidate> detected = _detected(
        _printedBarsTouchingFrame(dpi),
      );
      expect(detected, isEmpty, reason: '$dpi dpi: solid printed bars');
    }
  });

  test('tiny printed fragments inside a small field are not candidates', () {
    for (final int dpi in <int>[150, 200, 300]) {
      final DisplayRect fragment = _rect(30, 30, 8, 12);
      final List<FormFieldCandidate> detected = _detected(
        _tinyPrintedFragment(dpi),
      );
      final bool invented = detected.any(
        (FormFieldCandidate candidate) => _iou(candidate.rect, fragment) > 0.1,
      );
      expect(invented, isFalse, reason: '$dpi dpi: tiny printed fragment');
    }
  });

  test('1-2 px centre dropout keeps the underline field', () {
    for (final int gapPx in <int>[1, 2]) {
      final List<FormFieldCandidate> detected = _detected(
        _centredDropout(200, gapPx),
      );
      expect(detected, hasLength(1), reason: '$gapPx px centre dropout');
    }
  });

  test(
    '3-4 px centre dropout stays two fragments at the narrow 2 px bridge',
    () {
      for (final int gapPx in <int>[3, 4]) {
        final List<FormFieldCandidate> detected = _detected(
          _centredDropout(200, gapPx),
        );
        expect(
          detected,
          hasLength(2),
          reason: '$gapPx px: outside the retained 2 px bridge',
        );
      }
    },
  );
}
