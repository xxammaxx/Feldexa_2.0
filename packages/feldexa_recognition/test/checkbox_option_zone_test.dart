// T13 checkbox option-zone (inner label / writable area) tests.
@TestOn('vm')
library;

import 'dart:math' as math;

import 'package:feldexa_recognition/src/field_typing.dart';
import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/label_observation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;
const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];

SyntheticFormPage _page() => SyntheticFormPage(
  dpi: 150,
  background: _ocher,
  pageWidthPt: _pageWidthPt,
  pageHeightPt: _pageHeightPt,
);

SyntheticFormPage _singleCheckboxPage() =>
    _page()..fillRectPt(100, 220, 10, 10, _white);

SyntheticFormPage _checkboxPairPage() => _page()
  ..fillRectPt(100, 220, 10, 10, _white)
  ..fillRectPt(150, 220, 10, 10, _white);

/// The real page-6 Ja/Nein squares: both option words are one fused OCR line
/// whose first word centre is estimated 1.1 pt left of the first square's
/// right edge.
SyntheticFormPage _pageSixPairPage() => _page()
  ..fillRectPt(100, 220, 8.625, 8.25, _white)
  ..fillRectPt(135.625, 220, 8.625, 8.25, _white);

List<FormFieldCandidate> _fields(SyntheticFormPage page) {
  final FormFieldMask mask = FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    pageIndex: 0,
  );
  return List<FormFieldCandidate>.of(FormFieldDetector.detect(mask).fields)
    ..sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.x.compareTo(b.rect.x),
    );
}

FieldTypingResult _assign(
  List<FormFieldCandidate> candidates,
  List<LabelObservation> observations,
) {
  return FieldTyping.assign(
    candidates: candidates,
    pageIndex: 0,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    observations: observations,
  );
}

/// A row line that starts at the field's own printed square, as ML Kit
/// returns when the square glyph is fused into the option line.
DisplayRect _fusedRowLine(
  DisplayRect field,
  String text, {
  double width = 40,
  double startOffsetPt = -2,
  double heightPt = 8,
}) {
  return DisplayRect(
    x: field.x + startOffsetPt,
    y: field.y + (field.height - heightPt) / 2,
    width: width,
    height: heightPt,
  );
}

DisplayRect _aboveOf(DisplayRect field, String text) {
  return DisplayRect(
    x: field.x,
    y: field.y - 18,
    width: math.max(20, text.length * 4.0),
    height: 8,
  );
}

void main() {
  test('a fused option line keeps only the option outside the square', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    final DisplayRect field = fields.single.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'O ja',
        rect: _fusedRowLine(field, 'O ja'),
        ocrConfidence: 0.95,
      ),
    ]);
    // On the base commit the line starts left of the square's right edge, so
    // the right-label rule does not fire and the checkbox stays unlabelled.
    expect(result.fields.single.labelText, 'ja');
    expect(result.fields.single.labelPosition, FieldLabelPosition.right);
  });

  test('one fused row line gives each checkbox its own option', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'ja nein',
        rect: _fusedRowLine(fields.first.rect, 'ja nein', width: 100),
        ocrConfidence: 0.95,
      ),
    ]);
    expect(
      result.fields.map((FieldAssignment field) => field.labelText).toList(),
      <String>['ja', 'nein'],
    );
    for (final FieldAssignment field in result.fields) {
      expect(field.labelPosition, FieldLabelPosition.right, reason: field.id);
      expect(field.proposedType, 'checkbox', reason: field.id);
    }
  });

  test('the next square bounds the option zone', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
    expect(fields, hasLength(2));
    final DisplayRect first = fields.first.rect;
    final DisplayRect second = fields.last.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'Art',
        rect: _aboveOf(first, 'Art'),
        ocrConfidence: 0.95,
      ),
      // The next option's line starts at the next square, not at this one.
      LabelObservation(
        text: 'nein',
        rect: DisplayRect(x: second.x, y: second.y, width: 30, height: 8),
        ocrConfidence: 0.95,
      ),
    ]);
    // The line at the next square is that square's option, not the first
    // checkbox's right label; the first keeps its own header.
    expect(result.fields.first.labelText, 'Art');
    expect(result.fields.last.labelText, 'nein');
    expect(result.fields.last.labelPosition, FieldLabelPosition.right);
  });

  test('a zone-edge word estimate keeps its own option', () {
    final List<FormFieldCandidate> fields = _fields(_pageSixPairPage());
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'ja nein',
        rect: DisplayRect(
          x: fields.first.rect.x - 1.75,
          y: fields.first.rect.y,
          width: 65,
          height: 8,
        ),
        ocrConfidence: 0.95,
      ),
    ]);
    // The first word centre estimates 1.1 pt left of the first square's right
    // edge; the half-character tolerance still assigns `ja` to it and `nein`
    // to the second square. Without the tolerance both stay unlabelled.
    expect(
      result.fields.map((FieldAssignment field) => field.labelText).toList(),
      <String>['ja', 'nein'],
    );
  });

  test('a short fused line mostly inside the square is the option', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    final DisplayRect field = fields.single.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'Oja',
        rect: DisplayRect(
          x: field.x,
          y: field.y + 1,
          width: 14,
          height: field.height - 2,
        ),
        ocrConfidence: 0.95,
      ),
    ]);
    // More than half of this line lies inside the square, so the generic
    // "text inside a field is content" filter would drop it on the base;
    // the part right of the square is the option label.
    expect(result.fields.single.labelText, 'ja');
    expect(result.fields.single.labelPosition, FieldLabelPosition.right);
  });

  test('a checkbox does not adopt a caption below its square', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    final DisplayRect field = fields.single.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'Betrag in Euro',
        rect: DisplayRect(
          x: field.x,
          y: field.y + field.height + 8,
          width: field.width * 2,
          height: 8,
        ),
        ocrConfidence: 0.95,
      ),
    ]);
    // The caption belongs to the field below the option row, not to the
    // checkbox; the checkbox keeps its geometry type.
    expect(result.fields.single.labelText, isNull);
    expect(result.fields.single.proposedType, 'checkbox');
  });

  test('a line fully inside the square is still field content', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    final DisplayRect field = fields.single.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'x',
        rect: DisplayRect(x: field.x + 1, y: field.y + 1, width: 5, height: 5),
        ocrConfidence: 0.95,
      ),
    ]);
    expect(result.fields.single.labelText, isNull);
    expect(result.fields.single.proposedType, 'checkbox');
  });

  test('a multi-word option stays whole inside its zone', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    final DisplayRect field = fields.single.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'getrennt lebend',
        rect: _fusedRowLine(field, 'getrennt lebend', width: 80),
        ocrConfidence: 0.95,
      ),
    ]);
    expect(result.fields.single.labelText, 'getrennt lebend');
    expect(result.fields.single.labelPosition, FieldLabelPosition.right);
  });
}
