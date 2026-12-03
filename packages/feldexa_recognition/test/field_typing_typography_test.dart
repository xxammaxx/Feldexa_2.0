// T02 typographic calibration behavioural tests (field typing).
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
  return List<FormFieldCandidate>.of(FormFieldDetector.detect(mask).fields)
    ..sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.y.compareTo(b.rect.y),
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

/// Three well-separated body lines that establish the page's 8 pt line height
/// without becoming labels of the measured field.
List<LabelObservation> _bodyScale() {
  return <LabelObservation>[
    for (int index = 0; index < 3; index++)
      LabelObservation(
        text: 'Textzeile $index',
        rect: DisplayRect(x: 500, y: 600 + index * 12.0, width: 60, height: 8),
        ocrConfidence: 0.95,
      ),
  ];
}

void main() {
  test('a wrapped caption continuation joins the owned label', () {
    final List<FormFieldCandidate> fields = _fields(
      _page()..fillRectPt(100, 220, 10, 10, _white),
    );
    final FormFieldCandidate field = fields.single;
    final double x = field.rect.x + field.rect.width + 4;
    final double y = field.rect.y + 2;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      ..._bodyScale(),
      LabelObservation(
        text: 'Kosten für Heizung',
        rect: DisplayRect(x: x, y: y, width: 72, height: 8),
        ocrConfidence: 0.95,
      ),
      LabelObservation(
        text: 'und Warmwasser',
        rect: DisplayRect(x: x, y: y + 8, width: 64, height: 8),
        ocrConfidence: 0.95,
      ),
    ]);
    expect(result.fields.single.labelText, 'Kosten für Heizung und Warmwasser');
    expect(result.fields.single.labelPosition, FieldLabelPosition.right);
  });

  test('a title line above the body scale is not a caption', () {
    final List<FormFieldCandidate> fields = _fields(
      _page()..fillRectPt(100, 220, 80, 15, _white),
    );
    final FormFieldCandidate field = fields.single;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      ..._bodyScale(),
      LabelObservation(
        text: 'Überschrift',
        rect: DisplayRect(
          x: field.rect.x,
          y: field.rect.y - 40,
          width: 100,
          height: 30,
        ),
        ocrConfidence: 0.95,
      ),
    ]);
    expect(result.fields.single.labelText, isNull);
  });

  test('a label beyond the typographic same-row reach is not owned', () {
    final List<FormFieldCandidate> fields = _fields(
      _page()..fillRectPt(500, 220, 60, 15, _white),
    );
    final FormFieldCandidate field = fields.single;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      ..._bodyScale(),
      LabelObservation(
        text: 'Betrag',
        rect: DisplayRect(x: 10, y: field.rect.y + 2, width: 60, height: 8),
        ocrConfidence: 0.95,
      ),
    ]);
    expect(result.fields.single.labelText, isNull);
  });
}
