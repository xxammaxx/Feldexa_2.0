// FEX-DE-03 deterministic writing-line / layout-group tests.
//
// Each case builds a real synthetic raster and runs the production
// FormFieldMaskBuilder -> FormFieldDetector -> FieldTyping.assign path. The
// cases pin the general norms of this slice and its regression guards:
//  * a same-row left caption keeps the historical bounded-by-config reach, so
//    a far table caption is not dropped when near captions dominate the page
//    (independent-review P1 regression);
//  * a help/instruction continuation line yields to the shared column header,
//    while a wrapped noun phrase, a stand-alone lowercase caption and a
//    two-token wrapped caption keep their own nearer line;
//  * a long single-baseline last option is never clipped.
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
  return List<FormFieldCandidate>.of(FormFieldDetector.detect(mask).fields);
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

LabelObservation _label(String text, DisplayRect rect) {
  return LabelObservation(text: text, rect: rect, ocrConfidence: 0.95);
}

DisplayRect _rect(double x, double y, double width, double height) {
  return DisplayRect(x: x, y: y, width: width, height: height);
}

void main() {
  test('a far table caption keeps its label when near captions dominate', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(420, 120, 84, 18, _white)
      ..fillRectPt(420, 200, 84, 18, _white);
    for (int row = 0; row < 8; row++) {
      page.fillRectPt(320, 300 + row * 22, 84, 18, _white);
    }
    final List<FormFieldCandidate> fields = _fields(page)
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(10));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      // Two far table captions: 240 pt from their value cells.
      _label('Zeile eins', _rect(120, 124, 60, 8)),
      _label('Zeile zwei', _rect(120, 204, 60, 8)),
      // Eight ordinary near captions: 20 pt from their value cells. Their
      // median must not veto the far captions (review P1).
      for (int row = 0; row < 8; row++)
        _label('Feld $row', _rect(270, 305 + row * 22, 30, 8)),
    ]);
    final List<String?> labels = <String?>[
      for (final FieldAssignment assignment in result.fields)
        assignment.labelText,
    ];
    expect(labels.where((String? text) => text == 'Zeile eins'), hasLength(1));
    expect(labels.where((String? text) => text == 'Zeile zwei'), hasLength(1));
    for (int row = 0; row < 8; row++) {
      expect(labels, contains('Feld $row'));
    }
  });

  test('a sparse measured page keeps two far table captions', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(420, 120, 84, 18, _white)
      ..fillRectPt(420, 200, 84, 18, _white);
    final List<FormFieldCandidate> fields = _fields(page)
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Zeile eins', _rect(120, 124, 60, 8)),
      _label('Zeile zwei', _rect(120, 204, 60, 8)),
      // Three filler body lines measure the typography; fewer than three
      // caption gaps must not turn the historical reach into a short floor.
      _label('Fülltext eins', _rect(50, 400, 60, 8)),
      _label('Fülltext zwei', _rect(50, 420, 60, 8)),
      _label('Fülltext drei', _rect(50, 440, 60, 8)),
    ]);
    expect(
      result.fields.map((FieldAssignment field) => field.labelText),
      <String?>['Zeile eins', 'Zeile zwei'],
    );
  });

  test('a help continuation line yields to the shared column header', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(290.875, 249.75, 84.125, 28.5, _white)
      ..fillRectPt(290.875, 279, 84.125, 28, _white);
    final List<FormFieldCandidate> fields = _fields(page)
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Höhe der (Brutto-)', _rect(295.85, 121.93, 68.94, 7.43)),
      _label('Einnahmen bzw.', _rect(295.85, 131.17, 62.71, 7.43)),
      // The production ML Kit run splits this printed line into a separate
      // `der` and a line box inflated across both rows (h=14.4 pt). The
      // fixture keeps that segmentation so the test guards the same artefact.
      _label('der', _rect(295.85, 140.38, 11.16, 5.76)),
      _label('rpositiven Ein-', _rect(306.66, 136.42, 56.15, 14.4)),
      _label('künfte', _rect(295.85, 149.53, 24.03, 7.43)),
      _label('(erhöhte Werbungs-', _rect(295.85, 160.93, 71.34, 7.43)),
      _label('kosten und Kinder-', _rect(295.85, 170.05, 67.26, 7.43)),
      _label('betreuungskosten', _rect(295.85, 179.29, 63.68, 7.43)),
      _label('ggf. bitte auf geson-', _rect(295.85, 188.41, 70.86, 7.43)),
      _label('dertem Blatt)', _rect(295.85, 197.65, 45.85, 7.43)),
    ]);
    // The heading stack before the help sentence stays one shared column
    // header. It starts at the top line and keeps the following printed
    // caption lines; the wrapped help sentence itself is never a header.
    for (final FieldAssignment assignment in result.fields) {
      expect(
        assignment.labelText,
        contains('Höhe der (Brutto-)'),
        reason: assignment.id,
      );
      expect(assignment.labelText, contains('Einnahmen bzw.'));
      expect(assignment.labelText, contains('betreuungskosten'));
      expect(assignment.labelText, isNot(contains('ggf. bitte auf geson-')));
    }
  });

  test('a two-token wrapped caption is one shared block', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 250, 84, 28, _white)
      ..fillRectPt(100, 300, 84, 28, _white);
    final List<FormFieldCandidate> fields = _fields(page)
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Betrag', _rect(100, 150, 40, 8)),
      // A wrapped caption (two-token head), not an instruction sentence.
      _label('monatliche Bei-', _rect(100, 190, 60, 8)),
      _label('träge', _rect(100, 200, 30, 8)),
    ]);
    final List<String?> labels = <String?>[
      for (final FieldAssignment assignment in result.fields)
        assignment.labelText,
    ];
    // The nearer wrapped caption is one deterministic caption block; it is
    // the shared header for both cells and is never reduced to its last line.
    expect(labels, <String?>['monatliche Beiträge', 'monatliche Beiträge']);
  });

  test('a wrapped noun phrase keeps its own continuation line', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 230, 84, 28, _white)
      ..fillRectPt(100, 280, 84, 28, _white);
    final List<FormFieldCandidate> fields = _fields(page)
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Monatlicher Be-', _rect(100, 120, 84, 8)),
      _label('Verwandt-', _rect(100, 150, 60, 8)),
      _label('schaftsverhältnis', _rect(100, 160, 70, 8)),
    ]);
    expect(result.fields.first.labelText, 'Verwandtschaftsverhältnis');
  });

  test('a single-token lowercase prefix is not a help sentence', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 250, 84, 28, _white)
      ..fillRectPt(100, 300, 84, 28, _white);
    final List<FormFieldCandidate> fields = _fields(page)
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Höhe der', _rect(100, 120, 60, 8)),
      _label('antragstellen-', _rect(100, 180, 60, 8)),
      _label('den Person', _rect(100, 190, 50, 8)),
    ]);
    expect(result.fields.first.labelText, 'antragstellenden Person');
  });

  test('a long single-baseline last option is never clipped', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(60, 220, 10, 10, _white)
      ..fillRectPt(130, 220, 10, 10, _white)
      ..fillRectPt(200, 220, 10, 10, _white)
      ..fillRectPt(270, 220, 10, 10, _white);
    final List<FormFieldCandidate> fields = _fields(page)
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.x.compareTo(b.rect.x),
      );
    expect(fields, hasLength(4));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        'Student/in oder Auszubildende/r mit sehr langem Zusatz',
        _rect(285, 219, 260, 8),
      ),
      _label('Sonstiger Text', _rect(50, 100, 60, 8)),
      _label('Weiterer Text', _rect(50, 400, 60, 8)),
    ]);
    final FieldAssignment last = result.fields.firstWhere(
      (FieldAssignment assignment) => assignment.rect.x == fields.last.rect.x,
    );
    expect(
      last.labelText,
      'Student/in oder Auszubildende/r mit sehr langem Zusatz',
    );
  });
}
