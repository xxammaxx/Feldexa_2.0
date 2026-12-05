// FEX-DE-TEXTMISSING - a writing stack shares the caption printed above it.
//
// A question printed once above several blank writing rows (a multi-row answer
// area) is owned by the top row only. The rows below are the same logical
// field, so they must carry the same printed caption. The rule is structural:
// identical x-band and width, a near-zero row gap, similar row height, the
// caption owned by the top row, a nearby single caption line, and no other
// caption printed in the band between the caption and a row.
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

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;
const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];
const String _caption =
    'An wen? (Name, Vorname der kindergeldberechtigten Person)';

SyntheticFormPage _page() => SyntheticFormPage(
  dpi: 150,
  background: _ocher,
  pageWidthPt: _pageWidthPt,
  pageHeightPt: _pageHeightPt,
);

List<FormFieldCandidate> _fields(SyntheticFormPage page) {
  final FormFieldMask mask = FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    pageIndex: 0,
  );
  return FormFieldDetector.detect(mask).fields;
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

LabelObservation _label(String text, DisplayRect rect) =>
    LabelObservation(text: text, rect: rect, ocrConfidence: 0.95);

DisplayRect _aboveOf(
  DisplayRect field,
  String text, {
  double gapPt = 8,
  double heightPt = 8,
}) {
  return DisplayRect(
    x: field.x + field.width * 0.2,
    y: field.y - gapPt - heightPt,
    width: field.width * 0.6,
    height: heightPt,
  );
}

void main() {
  test('contiguous writing rows share the caption owned by the top row', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(170.625, 120, 84.25, 22.375, _white)
      ..fillRectPt(170.625, 143.375, 84.25, 22.375, _white)
      ..fillRectPt(170.625, 167, 84.25, 22.375, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    expect(fields.length, 3);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(_caption, _aboveOf(fields.first.rect, _caption)),
    ]);
    for (final FieldAssignment field in result.fields) {
      expect(field.labelText, _caption);
      expect(field.proposedType, 'text');
    }
  });

  test('a caption further than one writing row above is not shared', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(170.625, 120, 84.25, 22.375, _white)
      ..fillRectPt(170.625, 143.375, 84.25, 22.375, _white)
      ..fillRectPt(170.625, 167, 84.25, 22.375, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    expect(fields.length, 3);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(_caption, _aboveOf(fields.first.rect, _caption, gapPt: 50)),
    ]);
    expect(result.fields[0].labelText, _caption);
    expect(result.fields[1].labelText, isNull);
    expect(result.fields[2].labelText, isNull);
  });

  test('a differently sized row below the stack is not a continuation', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(170.625, 120, 84.25, 22.375, _white)
      ..fillRectPt(170.625, 143.375, 84.25, 22.375, _white)
      ..fillRectPt(150, 167, 125, 40, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    expect(fields.length, 3);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(_caption, _aboveOf(fields.first.rect, _caption)),
    ]);
    expect(result.fields[0].labelText, _caption);
    expect(result.fields[1].labelText, _caption);
    expect(result.fields[2].labelText, isNull);
  });
}
