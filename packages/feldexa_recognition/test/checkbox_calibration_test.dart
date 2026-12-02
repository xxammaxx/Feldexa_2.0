// T403 checkbox calibration: a drawn 4-6 pt option square on a table row is a
// checkbox even when its raster interior is narrower than 4 pt, while a
// thick-stroked printed glyph blob of the same nominal size is not.
//
// These tests are RED on the pre-calibration detector: the small square is
// rejected by the 4 pt interior gate, and the thick glyph square is promoted
// to checkbox. They are host tests; no OCR, renderer or emulator is involved.

@TestOn('vm')
library;

import 'dart:math' as math;

import 'package:feldexa_recognition/src/field_assembly.dart';
import 'package:feldexa_recognition/src/field_typing.dart';
import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const List<int> _white = <int>[255, 255, 255];
const List<int> _ocher = <int>[196, 157, 86];
const List<int> _ink = <int>[28, 28, 28];

FormFieldMask _mask(SyntheticFormPage page) {
  return FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: 0,
  );
}

FormFieldDetection _detect(SyntheticFormPage page) =>
    FormFieldDetector.detect(_mask(page));

/// Draws one table-like option row: two rules and three drawn option squares.
void _drawOptionRow(
  SyntheticFormPage page,
  double topPt, {
  double outerPt = 4.56,
}) {
  page.drawLinePt(50, topPt, 550, topPt, 1, _ink);
  page.drawLinePt(50, topPt + 30, 550, topPt + 30, 1, _ink);
  for (final double left in <double>[100, 180, 260]) {
    page.strokeRectPt(left, topPt + 10, outerPt, outerPt, 0.72, _ink);
  }
}

/// Two short parallel rules with a blank structural band between them. The
/// band is bounded by ink top and bottom only, so it must not become a
/// checkbox even when its bounding box is near-square.
void _drawOpenBand(SyntheticFormPage page, double gapPt) {
  page.drawLinePt(100, 100, 118, 100, 1, _ink);
  page.drawLinePt(100, 100 + gapPt, 118, 100 + gapPt, 1, _ink);
}

/// The single field covering the open band drawn by [_drawOpenBand].
FormFieldCandidate _bandField(FormFieldDetection detection) {
  return detection.fields.singleWhere(
    (FormFieldCandidate field) =>
        field.rect.x > 95 &&
        field.rect.x < 125 &&
        field.rect.y > 100 &&
        field.rect.y < 120,
  );
}

void main() {
  test('a 4.56 pt drawn option square on a table row is a checkbox', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _white,
    );
    _drawOptionRow(page, 100);

    final FormFieldDetection detection = _detect(page);
    final List<FormFieldCandidate> checkboxes = detection.checkboxes
        .where(
          (FormFieldCandidate field) =>
              field.rect.y > 105 &&
              field.rect.y < 120 &&
              field.rect.width >= 4 &&
              field.rect.width <= 6.5,
        )
        .toList();
    expect(
      checkboxes,
      hasLength(3),
      reason: 'every drawn 4-5.5 pt option square in the row is a checkbox',
    );
    for (final FormFieldCandidate box in checkboxes) {
      expect(box.rect.width, closeTo(4.56, 0.8));
      expect(box.rect.height, closeTo(4.56, 0.8));
      // The emitted rect must satisfy the model's 4 pt checkbox floor so the
      // assembly can offer the type; the raster interior alone is ~3.5 pt.
      expect(box.rect.width, greaterThanOrEqualTo(4));
      expect(box.rect.height, greaterThanOrEqualTo(4));
    }
  });

  test('the recovered option square is typed and assembled as checkbox', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _white,
    );
    _drawOptionRow(page, 100);
    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = FormFieldDetector.detect(mask);

    final FieldTypingResult typing = FieldTyping.assign(
      candidates: detection.fields,
      pageIndex: 0,
      pageWidthPt: page.pageWidthPt,
      pageHeightPt: page.pageHeightPt,
      observations: const <LabelObservation>[],
    );
    final List<Map<String, Object?>> suggestions = FieldAssembly.assemble(
      pageIndex: 0,
      candidates: detection.fields,
      typing: typing,
      ocrUsed: false,
      pageContrastLow: false,
    );
    final Iterable<Map<String, Object?>> optionSuggestions = suggestions.where((
      Map<String, Object?> suggestion,
    ) {
      final Map<String, Object?> rect =
          suggestion['rect']! as Map<String, Object?>;
      final double y = (rect['y']! as num).toDouble();
      final double width = (rect['width']! as num).toDouble();
      return y > 105 &&
          y < 120 &&
          width >= 4 &&
          width <= 6.5 &&
          suggestion['proposedType'] == 'checkbox';
    });
    expect(optionSuggestions, hasLength(3));
  });

  test('a thick-stroked printed glyph square is not a checkbox', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _white,
    )..strokeRectPt(300, 300, 9, 9, 3, _ink);

    final FormFieldDetection detection = _detect(page);
    expect(
      detection.checkboxes.where(
        (FormFieldCandidate field) =>
            field.rect.x > 295 &&
            field.rect.x < 306 &&
            field.rect.y > 295 &&
            field.rect.y < 306,
      ),
      isEmpty,
      reason: 'a 3 pt glyph stroke is printed text, not a drawn option box',
    );
  });

  test('an elongated framed cell stays text, not a checkbox', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _white,
    )..strokeRectPt(200, 300, 20, 12, 0.72, _ink);

    final FormFieldDetection detection = _detect(page);
    expect(detection.checkboxes, isEmpty);
    final Iterable<FormFieldCandidate> atCell = detection.fields.where(
      (FormFieldCandidate field) =>
          field.rect.x > 195 &&
          field.rect.x < 225 &&
          field.rect.y > 295 &&
          field.rect.y < 317,
    );
    expect(atCell, isNotEmpty);
    expect(atCell.single.kind, FormFieldKind.text);
  });

  test('a sub-4 pt interior is emitted as the nominal frame rect', () {
    // At 240 dpi the 4.8 pt square's raster interior is ~3.9 pt, which passes
    // the size gate only through the one-pixel slack and therefore used to
    // stay an unassemblable sub-4-pt checkbox.
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 240,
      background: _white,
    );
    _drawOptionRow(page, 100, outerPt: 4.8);
    final FormFieldDetection detection = _detect(page);

    final List<FormFieldCandidate> checkboxes = detection.checkboxes
        .where(
          (FormFieldCandidate field) =>
              field.rect.y > 105 &&
              field.rect.y < 120 &&
              field.rect.width >= 3 &&
              field.rect.width <= 6.5,
        )
        .toList();
    expect(checkboxes, hasLength(3));
    for (final FormFieldCandidate box in checkboxes) {
      expect(box.rect.width, greaterThanOrEqualTo(4));
      expect(box.rect.height, greaterThanOrEqualTo(4));
    }
  });

  test('the sub-4 pt interior survives typing and assembly at 240 dpi', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 240,
      background: _white,
    );
    _drawOptionRow(page, 100, outerPt: 4.8);
    final FormFieldMask mask = _mask(page);
    final FormFieldDetection detection = FormFieldDetector.detect(mask);
    final FieldTypingResult typing = FieldTyping.assign(
      candidates: detection.fields,
      pageIndex: 0,
      pageWidthPt: page.pageWidthPt,
      pageHeightPt: page.pageHeightPt,
      observations: const <LabelObservation>[],
    );
    final List<Map<String, Object?>> suggestions = FieldAssembly.assemble(
      pageIndex: 0,
      candidates: detection.fields,
      typing: typing,
      ocrUsed: false,
      pageContrastLow: false,
    );
    final Iterable<Map<String, Object?>> optionSuggestions = suggestions.where((
      Map<String, Object?> suggestion,
    ) {
      final Map<String, Object?> rect =
          suggestion['rect']! as Map<String, Object?>;
      final double y = (rect['y']! as num).toDouble();
      final double width = (rect['width']! as num).toDouble();
      return y > 105 &&
          y < 120 &&
          width >= 4 &&
          width <= 6.5 &&
          suggestion['proposedType'] == 'checkbox';
    });
    expect(optionSuggestions, hasLength(3));
  });

  test('a borderless photometric 10 x 11.6 pt square stays a checkbox', () {
    // Raster rounding puts this box at 1.148 on the 1/8 pt grid; it is the
    // documented 1.16-shape guard, and it must never become text.
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _ocher,
    )..fillRectPt(190, 148, 10, 11.6, _white);
    final List<FormFieldCandidate> checkboxes = _detect(page).checkboxes;

    expect(checkboxes, hasLength(1));
    expect(checkboxes.single.evidence, FormFieldCandidateEvidence.photometric);
  });

  test('a borderless photometric square above 1.15 stays a checkbox', () {
    // 10 x 11.75 pt renders at aspect 1.173, inside the 1.15-1.35 band that
    // the global open-frame bound must not touch.
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _ocher,
    )..fillRectPt(190, 148, 10, 11.75, _white);
    final List<FormFieldCandidate> checkboxes = _detect(page).checkboxes;

    expect(checkboxes, hasLength(1));
    final DisplayRect rect = checkboxes.single.rect;
    final double aspect =
        math.max(rect.width, rect.height) / math.min(rect.width, rect.height);
    expect(aspect, greaterThan(1.15));
    expect(aspect, lessThan(1.35));
  });

  test('a borderless photometric square at aspect 1.30 stays a checkbox', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _ocher,
    )..fillRectPt(190, 148, 10, 13, _white);
    final List<FormFieldCandidate> checkboxes = _detect(page).checkboxes;

    expect(checkboxes, hasLength(1));
    final DisplayRect rect = checkboxes.single.rect;
    expect(
      math.max(rect.width, rect.height) / math.min(rect.width, rect.height),
      closeTo(1.30, 0.03),
    );
  });

  test('an open structural band at aspect about 1.17 stays text', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _white,
    );
    _drawOpenBand(page, 17.45);
    final FormFieldCandidate band = _bandField(_detect(page));

    expect(band.kind, FormFieldKind.text);
    expect(band.rect.width / band.rect.height, greaterThan(1.15));
  });

  test('an open structural band below 1.15 stays a checkbox', () {
    final SyntheticFormPage page = SyntheticFormPage(
      dpi: 200,
      background: _white,
    );
    _drawOpenBand(page, 17.9);
    final FormFieldCandidate band = _bandField(_detect(page));

    expect(band.kind, FormFieldKind.checkbox);
    expect(band.rect.width / band.rect.height, lessThanOrEqualTo(1.15));
  });

  test('a closed thin frame with interior printed ink stays text', () {
    // The closed frame is real, but the white ring around the printed block
    // has fill < 0.9: it is a glyph interior, not a drawn option square.
    final SyntheticFormPage page =
        SyntheticFormPage(dpi: 300, background: _ocher)
          ..fillRectPt(100.2, 100.2, 11.6, 11.6, _white)
          ..strokeRectPt(100, 100, 12, 12, 0.72, _ink)
          ..fillRectPt(104.5, 104.5, 3.6, 3.6, _ink);
    final FormFieldDetection detection = _detect(page);
    final Iterable<FormFieldCandidate> atBox = detection.fields.where(
      (FormFieldCandidate field) =>
          field.rect.x > 95 &&
          field.rect.x < 115 &&
          field.rect.y > 95 &&
          field.rect.y < 115,
    );

    expect(atBox, isNotEmpty);
    expect(atBox.single.kind, FormFieldKind.text);
    expect(atBox.single.fillRatio, lessThan(0.9));
    expect(detection.checkboxes, isEmpty);
  });
}
