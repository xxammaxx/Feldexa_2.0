// T06 negative-space closure: the printed-content gate of a grid cell must be
// measured on the hole's content domain, not on its bounding-box rim.
//
// A drawn option square is a watertight thin frame only up to raster rounding:
// a 0.72 pt rule split across pixel rows leaves a sub-threshold anti-aliasing
// pixel inside the minimal hole box. The cell-content gate used the full
// bounding box, so one fringe pixel in a 14x14 px interior measured 1/196 =
// 0.51 % against the 0.5 % printed-content gate and an empty option square was
// dropped as a printed table cell. These tests paint that exact geometry: the
// square is RED on the pre-T06 mask (dropped, no checkbox) and GREEN once the
// gate ignores the one-pixel stroke fringe. The second test pins the gate that
// must not weaken: a grid cell with real printed content stays a printed cell.

@TestOn('vm')
library;

import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[28, 28, 28];

SyntheticFormPage _blankPage() =>
    SyntheticFormPage(dpi: 200, background: _white);

/// Sets a filled pixel rectangle in inclusive pixel coordinates.
void _fillPixels(
  SyntheticFormPage page,
  int left,
  int top,
  int right,
  int bottom,
) {
  for (int y = top; y <= bottom; y++) {
    for (int x = left; x <= right; x++) {
      page.setPixel(x, y, _ink);
    }
  }
}

FormFieldMask _mask(SyntheticFormPage page) => FormFieldMaskBuilder.build(
  rgba: page.rgba,
  widthPx: page.widthPx,
  heightPx: page.heightPx,
  pageWidthPt: page.pageWidthPt,
  pageHeightPt: page.pageHeightPt,
  pageIndex: 0,
);

/// Draws one enclosing table cell; the cell interior is one enclosed hole.
void _drawCell(
  SyntheticFormPage page, {
  required int left,
  required int top,
  required int right,
  required int bottom,
}) {
  _fillPixels(page, left, top, right, top + 1);
  _fillPixels(page, left, bottom - 1, right, bottom);
  _fillPixels(page, left, top, left + 1, bottom);
  _fillPixels(page, right - 1, top, right, bottom);
}

/// Draws a two-pixel frame whose interior is [left,top]..[right,bottom].
void _drawSquareFrame(
  SyntheticFormPage page, {
  required int left,
  required int top,
  required int right,
  required int bottom,
}) {
  _fillPixels(page, left - 2, top - 2, right + 2, top - 1);
  _fillPixels(page, left - 2, bottom + 1, right + 2, bottom + 2);
  _fillPixels(page, left - 2, top - 2, left - 1, bottom + 2);
  _fillPixels(page, right + 1, top - 2, right + 2, bottom + 2);
}

List<FormFieldCandidate> _fieldsAt(
  FormFieldDetection detection,
  double xPt,
  double yPt,
) {
  return detection.fields
      .where(
        (FormFieldCandidate field) =>
            field.rect.x <= xPt &&
            xPt <= field.rect.x + field.rect.width &&
            field.rect.y <= yPt &&
            yPt <= field.rect.y + field.rect.height,
      )
      .toList();
}

void main() {
  test('an empty option square with a stroke fringe pixel in its hole box '
      'stays a fillable checkbox', () {
    final SyntheticFormPage page = _blankPage();
    // One enclosing table cell: its interior is the surrounding hole.
    _drawCell(page, left: 460, top: 470, right: 561, bottom: 571);
    // The drawn option square: a 14x14 px interior at (500,500)..(513,513).
    _drawSquareFrame(page, left: 500, top: 500, right: 513, bottom: 513);
    // The raster fringe: the enclosing stroke's anti-aliasing pixel at the
    // hole box corner. It lies inside the 14x14 bounding box (196 px) but the
    // hole itself keeps 195 px, so the full-box gate reads 1/196 = 0.51 %.
    page.setPixel(513, 513, _ink);

    final FormFieldDetection detection = FormFieldDetector.detect(_mask(page));
    final List<FormFieldCandidate> checkboxes = detection.checkboxes
        .where(
          (FormFieldCandidate field) =>
              field.rect.x <= 506.5 / page.pixelsPerPtX &&
              field.rect.x + field.rect.width >= 506.5 / page.pixelsPerPtX &&
              field.rect.y <= 506.5 / page.pixelsPerPtY &&
              field.rect.y + field.rect.height >= 506.5 / page.pixelsPerPtY,
        )
        .toList();
    expect(
      checkboxes,
      hasLength(1),
      reason: 'the empty option square must not be dropped as a printed cell',
    );
    expect(checkboxes.single.rect.width, closeTo(5.04, 0.6));
    expect(checkboxes.single.rect.height, closeTo(5.04, 0.6));
  });

  test('a grid cell with printed content is still a printed table cell', () {
    final SyntheticFormPage page = _blankPage();
    // A 2x2 table so every cell has two neighbouring holes and is a grid cell.
    _drawCell(page, left: 460, top: 470, right: 561, bottom: 571);
    _drawCell(page, left: 460, top: 570, right: 561, bottom: 671);
    _drawCell(page, left: 560, top: 470, right: 661, bottom: 571);
    _drawCell(page, left: 560, top: 570, right: 661, bottom: 671);
    // A printed 12x12 block well inside the top-left cell: 144/9409 = 1.5 % of
    // its content domain, far above the 0.5 % printed-content gate.
    _fillPixels(page, 490, 500, 501, 511);

    final FormFieldDetection detection = FormFieldDetector.detect(_mask(page));
    expect(
      _fieldsAt(detection, 510 / page.pixelsPerPtX, 520 / page.pixelsPerPtY),
      isEmpty,
      reason: 'a grid cell carrying printed content is not a fillable field',
    );
  });

  test('the empty neighbour cell of a printed one is still fillable', () {
    final SyntheticFormPage page = _blankPage();
    _drawCell(page, left: 460, top: 470, right: 561, bottom: 571);
    _drawCell(page, left: 460, top: 570, right: 561, bottom: 671);
    _drawCell(page, left: 560, top: 470, right: 661, bottom: 571);
    _drawCell(page, left: 560, top: 570, right: 661, bottom: 671);
    _fillPixels(page, 490, 500, 501, 511);

    final FormFieldDetection detection = FormFieldDetector.detect(_mask(page));
    // The top-right cell interior spans pixels (562..659, 472..569).
    expect(
      _fieldsAt(detection, 610 / page.pixelsPerPtX, 520 / page.pixelsPerPtY),
      isNotEmpty,
      reason: 'an empty grid cell stays fillable',
    );
  });
}
