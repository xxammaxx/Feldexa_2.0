// T403 host tests: a printed signature cell is an input field.
//
// Real forms print the signature prompt ("Unterschrift ...") inside the
// bottom edge of the cell. The blank band above that one caption line is the
// writing area; the caption itself is the field's own inline label and types
// the field as `signature` through the normal keyword lexicon. The rule is
// geometry-only: one caption line at the bottom, a dominant blank band above,
// no OCR and no positional field id.
@TestOn('vm')
library;

import 'package:feldexa_recognition/src/field_typing.dart';
import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const List<int> _white = <int>[255, 255, 255];
const List<int> _ink = <int>[28, 28, 28];

/// A 2x2 grid with 235 x 58 pt cells; the top-right cell is the signature one.
SyntheticFormPage _gridPage() {
  final SyntheticFormPage page = SyntheticFormPage(dpi: 150, background: _white)
    ..strokeRectPt(100, 200, 470, 118, 2, _ink);
  page
    ..drawLinePt(335, 200, 335, 318, 2, _ink)
    ..drawLinePt(100, 259, 570, 259, 2, _ink);
  return page;
}

/// A printed caption line: glyph-shaped ink strokes with word-sized gaps.
void _caption(
  SyntheticFormPage page,
  double leftPt,
  double topPt,
  double widthPt,
  double heightPt,
) {
  const int glyphs = 24;
  const double gapPt = 1;
  final double glyphWidthPt = (widthPt - gapPt * (glyphs - 1)) / glyphs;
  for (int glyph = 0; glyph < glyphs; glyph++) {
    page.fillRectPt(
      leftPt + glyph * (glyphWidthPt + gapPt),
      topPt,
      glyphWidthPt,
      heightPt,
      _ink,
    );
  }
}

FormFieldDetection _detect(SyntheticFormPage page) {
  final FormFieldMask mask = FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: 0,
  );
  return FormFieldDetector.detect(mask);
}

FormFieldCandidate _topRightCell(FormFieldDetection detection) {
  return detection.fields.singleWhere(
    (FormFieldCandidate field) =>
        field.rect.x > 330 && field.rect.y < 210 && field.rect.width > 200,
  );
}

void main() {
  test('a bottom-captioned signature cell keeps its blank signing band', () {
    final SyntheticFormPage page = _gridPage();
    _caption(page, 345, 246, 150, 7);

    final FormFieldDetection detection = _detect(page);
    expect(detection.fields, hasLength(4));
    final FormFieldCandidate cell = _topRightCell(detection);

    // The candidate is the blank band above the one caption line, not the
    // printed cell. The caption stays outside the field for the normal
    // below-label typing path.
    expect(cell.rect.height, lessThan(50));
    expect(cell.rect.height, greaterThan(30));
    expect(cell.inkFraction, 0);
    expect(cell.kind, FormFieldKind.text);
  });

  test('the inline signature prompt owns and types the cell', () {
    final SyntheticFormPage page = _gridPage();
    _caption(page, 345, 246, 150, 7);
    final FormFieldDetection detection = _detect(page);
    final FormFieldCandidate cell = _topRightCell(detection);

    final FieldTypingResult typing = FieldTyping.assign(
      candidates: detection.fields,
      pageIndex: 0,
      pageWidthPt: page.pageWidthPt,
      pageHeightPt: page.pageHeightPt,
      observations: <LabelObservation>[
        LabelObservation(
          text: 'Unterschrift der Antragstellerin/des Antragstellers',
          rect: DisplayRect(x: 345, y: 246, width: 150, height: 7),
          ocrConfidence: 0.95,
        ),
      ],
    );
    final FieldAssignment assignment = typing.fields.singleWhere(
      (FieldAssignment field) => field.id == cell.id,
    );
    expect(assignment.labelText, contains('Unterschrift'));
    expect(assignment.labelPosition, FieldLabelPosition.below);
    expect(assignment.proposedType, 'signature');
  });

  test('a two-line caption is not a signature cell', () {
    final SyntheticFormPage page = _gridPage();
    _caption(page, 345, 243, 150, 5);
    _caption(page, 345, 252, 150, 5);

    final FormFieldDetection detection = _detect(page);

    // The three empty cells stay; the printed two-line cell is content.
    expect(detection.fields, hasLength(3));
    expect(
      detection.fields.any(
        (FormFieldCandidate field) => field.rect.x > 330 && field.rect.y < 210,
      ),
      isFalse,
    );
  });

  test('a caption in the cell middle is not a signature cell', () {
    final SyntheticFormPage page = _gridPage();
    _caption(page, 345, 222, 150, 7);

    final FormFieldDetection detection = _detect(page);

    expect(detection.fields, hasLength(3));
    expect(
      detection.fields.any(
        (FormFieldCandidate field) => field.rect.x > 330 && field.rect.y < 210,
      ),
      isFalse,
    );
  });
}
