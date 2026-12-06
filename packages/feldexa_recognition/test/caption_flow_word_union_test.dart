// Caption flow with ML Kit word geometry.
//
// ML Kit can return one line box inflated across a neighbouring row while its
// word boxes stay normal. The inflated height used to break a stacked table
// header into fragments. A short abbreviation period (`bzw.`) also used to
// terminate the caption even when a lowercase continuation followed.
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

LabelObservation _line(
  String text,
  DisplayRect rect, {
  Iterable<LabelWord> words = const <LabelWord>[],
}) =>
    LabelObservation(text: text, rect: rect, ocrConfidence: 0.95, words: words);

void main() {
  test('an inflated merged line does not split a stacked header', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 200, 200, 20, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _line(
        'Höhe der (Brutto-)',
        DisplayRect(x: 100, y: 160, width: 160, height: 8),
      ),
      _line(
        'Einnahmen bzw.',
        DisplayRect(x: 100, y: 168, width: 160, height: 8),
      ),
      _line(
        'der positiven Ein-',
        DisplayRect(x: 100, y: 176, width: 160, height: 20),
        words: <LabelWord>[
          LabelWord(
            text: 'der positiven',
            rect: DisplayRect(x: 100, y: 180, width: 80, height: 8),
          ),
          LabelWord(
            text: 'Ein-',
            rect: DisplayRect(x: 185, y: 180, width: 20, height: 8),
          ),
        ],
      ),
      _line('- in Euro -', DisplayRect(x: 100, y: 191, width: 160, height: 8)),
    ]);
    final String? label = result.fields.single.labelText;
    expect(label, isNotNull);
    expect(label, contains('Höhe der (Brutto-)'));
    expect(label, contains('Einnahmen bzw.'));
    expect(label, contains('der positiven Ein-'));
    expect(label, contains('- in Euro -'));
  });

  test('a bracket-dash continuation keeps the closing bracket', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 200, 200, 20, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _line(
        'Höhe der (Brutto-)',
        DisplayRect(x: 100, y: 160, width: 160, height: 8),
      ),
      _line(
        'einnahmen der',
        DisplayRect(x: 100, y: 168, width: 160, height: 8),
      ),
    ]);
    final String? label = result.fields.single.labelText;
    expect(label, contains('(Brutto-) einnahmen der'));
    expect(label, isNot(contains('(Brutto-einnahmen')));
  });

  test('a sentence period still terminates the caption', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 200, 200, 20, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _line(
        'Bitte beachten Sie dies.',
        DisplayRect(x: 100, y: 160, width: 160, height: 8),
      ),
      _line('unterhalb', DisplayRect(x: 100, y: 168, width: 160, height: 8)),
    ]);
    final String? label = result.fields.single.labelText;
    expect(label, isNotNull);
    expect(label, isNot(contains('Bitte beachten Sie dies.')));
  });
}
