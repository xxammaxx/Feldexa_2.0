// Caption stacks with an OCR-inflated line and a wrapped help sentence.
//
// ML Kit can return one line box inflated across a neighbouring printed row,
// while its word boxes are inflated too. Such a box used to break a stacked
// column header into two caption blocks: the taller box failed the caption
// line-height ratio, started its own chain, and the nearer fragment became the
// shared column header. A unit line below the header (`- in Euro -`) was also
// never usable as the shared header even though it is the printed unit of the
// column. These tests pin the three structural rules on a synthetic column.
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

SyntheticFormPage _page(List<double> rowTops) {
  final SyntheticFormPage page = SyntheticFormPage(
    dpi: 150,
    background: _ocher,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
  );
  for (final double top in rowTops) {
    page.fillRectPt(100, top, 160, 20, _white);
  }
  return page;
}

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
  double confidence = 0.95,
}) => LabelObservation(
  text: text,
  rect: rect,
  ocrConfidence: confidence,
  words: words,
);

DisplayRect _rect(double x, double y, double width, double height) =>
    DisplayRect(x: x, y: y, width: width, height: height);

/// The printed header stack of the synthetic column, with the inflated line
/// box exactly as the production ML Kit run delivered it (line h=14.4 pt,
/// word boxes 13.0/10.4 pt tall).
List<LabelObservation> _header({bool help = false, bool unit = false}) {
  final List<LabelObservation> lines = <LabelObservation>[
    _line('Höhe der (Brutto-)', _rect(100, 150, 160, 6.84)),
    _line('Einnahmen bzw.', _rect(100, 158, 160, 5.76)),
    _line(
      'rpositiven Ein-',
      _rect(110, 164, 160, 14.4),
      words: <LabelWord>[
        LabelWord(text: 'rpositiven', rect: _rect(110, 165.5, 38, 12.96)),
        LabelWord(text: 'Ein-', rect: _rect(154, 164, 9, 10.44)),
      ],
    ),
    _line('der', _rect(100, 168, 160, 5.76)),
    _line('künfte', _rect(100, 176, 23, 5.76)),
    _line('(erhöhte Werbungs-', _rect(100, 187, 160, 10.08)),
    _line('kosten und Kinder-', _rect(100, 196, 160, 9.36)),
    _line('betreuungskosten', _rect(100, 206, 160, 7.56)),
  ];
  if (help) {
    lines.addAll(<LabelObservation>[
      _line('ggf. bitte auf geson-', _rect(100, 214, 160, 9.36)),
      _line('dertem Blatt)', _rect(100, 224, 160, 8.28)),
    ]);
  }
  if (unit) {
    lines.add(_line('- in Euro -', _rect(120, 245, 60, 7.2)));
  }
  return lines;
}

void main() {
  test('an inflated line box does not split a column header', () {
    final List<FormFieldCandidate> fields = _fields(
      _page(<double>[250, 280, 310]),
    );
    final FieldTypingResult result = _assign(fields, _header());
    expect(result.fields, hasLength(3));
    for (final FieldAssignment field in result.fields) {
      expect(field.labelText, isNotNull);
      expect(field.labelText, contains('Höhe der (Brutto-)'));
      expect(field.labelText, contains('Einnahmen bzw.'));
      expect(field.labelText, contains('betreuungskosten'));
    }
  });

  test(
    'an abbreviation period keeps the whole header before a help sentence',
    () {
      final List<FormFieldCandidate> fields = _fields(
        _page(<double>[250, 280, 310]),
      );
      final FieldTypingResult result = _assign(fields, _header(help: true));
      for (final FieldAssignment field in result.fields) {
        expect(field.labelText, isNotNull);
        expect(field.labelText, contains('Höhe der (Brutto-)'));
        expect(field.labelText, contains('Einnahmen bzw.'));
        expect(field.labelText, contains('betreuungskosten'));
        expect(field.labelText, isNot(contains('ggf. bitte auf geson-')));
      }
    },
  );

  test('a unit annotation is not a caption of a clean header', () {
    final List<FormFieldCandidate> fields = _fields(
      _page(<double>[260, 290, 320]),
    );
    final List<LabelObservation> observations = <LabelObservation>[
      _line('Höhe der (Brutto-)', _rect(100, 150, 160, 7.2)),
      _line('Einnahmen bzw.', _rect(100, 158, 160, 7.2)),
      _line('der positiven Ein-', _rect(100, 166, 160, 7.2)),
      _line('künfte', _rect(100, 174, 23, 7.2)),
      _line('(erhöhte Werbungs-', _rect(100, 187, 160, 7.2)),
      _line('- in Euro -', _rect(120, 245, 60, 7.2)),
    ];
    final FieldTypingResult result = _assign(fields, observations);
    for (final FieldAssignment field in result.fields) {
      expect(field.labelText, isNot('- in Euro -'));
      expect(field.labelText, contains('Höhe der (Brutto-)'));
    }
  });

  test('a rotated vertical line is not a normalised caption box', () {
    final List<LabelObservation> observations = <LabelObservation>[
      _line('Fülltext eins', _rect(50, 400, 60, 8)),
      _line('Fülltext zwei', _rect(50, 410, 60, 8)),
      _line('Fülltext drei', _rect(50, 420, 60, 8)),
      _line('Stand: Januar 2023', _rect(40, 60, 11.88, 57.59)),
    ];
    final List<Map<String, Object?>> blocks = FieldTyping.debugCaptionBlocks(
      observations,
    );
    final Map<String, Object?> stampBlock = blocks.firstWhere(
      (Map<String, Object?> block) =>
          (block['texts']! as List<Object?>).contains('Stand: Januar 2023'),
    );
    final Map<String, Object?> stampLine =
        (stampBlock['lines']! as List<Object?>)
            .cast<Map<String, Object?>>()
            .firstWhere(
              (Map<String, Object?> line) =>
                  line['text'] == 'Stand: Januar 2023',
            );
    final Map<String, Object?> flow =
        stampLine['flowRect']! as Map<String, Object?>;
    expect(flow['height'], 57.59);
  });

  test('a repaired header yields to the intact unit line', () {
    final List<FormFieldCandidate> fields = _fields(
      _page(<double>[260, 290, 320]),
    );
    final List<LabelObservation> observations = <LabelObservation>[
      ..._header(help: true, unit: true),
      // Body lines measure the page's own type scale so the inflated line is
      // recognised as an OCR merge (the production page has 133 body lines).
      _line('Fülltext eins', _rect(50, 400, 60, 7.2)),
      _line('Fülltext zwei', _rect(50, 410, 60, 7.2)),
      _line('Fülltext drei', _rect(50, 420, 60, 7.2)),
    ];
    final FieldTypingResult result = _assign(fields, observations);
    for (final FieldAssignment field in result.fields) {
      expect(field.labelText, '- in Euro -');
    }
  });
}
