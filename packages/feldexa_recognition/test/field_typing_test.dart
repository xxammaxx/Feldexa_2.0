// #402 field typing and assembly tests over the frozen detector inventory.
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
import 'package:feldexa_recognition/src/text_mask.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;
const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];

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

SyntheticFormPage _page() => SyntheticFormPage(
  dpi: 150,
  background: _ocher,
  pageWidthPt: _pageWidthPt,
  pageHeightPt: _pageHeightPt,
);

SyntheticFormPage _textPage() => _page()..fillRectPt(100, 100, 200, 20, _white);

/// The real living-area value box on the qualification form, page 6: a
/// 79.25 x 30.5 pt text box beside the printed `m 2` unit.
SyntheticFormPage _areaFieldPage() =>
    _page()..fillRectPt(468.25, 207.75, 79.25, 30.5, _white);

SyntheticFormPage _twoTextPage() => _page()
  ..fillRectPt(100, 160, 120, 20, _white)
  ..fillRectPt(260, 160, 120, 20, _white);

/// Two vertical cells in one column under a shared table header.
SyntheticFormPage _tableColumnPage() => _page()
  ..fillRectPt(100, 100, 150, 20, _white)
  ..fillRectPt(100, 140, 150, 20, _white);

SyntheticFormPage _checkboxRowPage() => _page()
  ..fillRectPt(100, 220, 10, 10, _white)
  ..fillRectPt(220, 220, 10, 10, _white)
  ..fillRectPt(340, 220, 10, 10, _white);

/// One checkbox whose printed option label sits to its right.
SyntheticFormPage _singleCheckboxPage() =>
    _page()..fillRectPt(100, 220, 10, 10, _white);

/// Two adjacent checkboxes that one heading label spans.
SyntheticFormPage _checkboxPairPage() => _page()
  ..fillRectPt(100, 220, 10, 10, _white)
  ..fillRectPt(150, 220, 10, 10, _white);

/// Four single-line fields in one column, with 20 pt vertical gaps.
SyntheticFormPage _fourFieldPage() => _page()
  ..fillRectPt(300, 100, 150, 20, _white)
  ..fillRectPt(300, 140, 150, 20, _white)
  ..fillRectPt(300, 180, 150, 20, _white)
  ..fillRectPt(300, 240, 150, 20, _white);

/// Two single-line fields above one tall block.
SyntheticFormPage _dateBlockPage() => _page()
  ..fillRectPt(100, 100, 200, 20, _white)
  ..fillRectPt(100, 170, 200, 20, _white)
  ..fillRectPt(100, 240, 200, 80, _white);

/// The real page-2 birth block: the `Geburtsort` cell sits directly above the
/// `Geburtsdatum,` cell in the same table column, under the stacked header.
SyntheticFormPage _birthBlockPage() => _page()
  ..fillRectPt(170.625, 104.0, 84.25, 14.75, _white)
  ..fillRectPt(170.625, 119.5, 84.25, 22.375, _white);

SyntheticFormPage _tallPage() => _page()..fillRectPt(100, 100, 200, 80, _white);

DisplayRect _leftOf(
  DisplayRect field,
  String text, {
  double gapPt = 6,
  double heightPt = 10,
}) {
  final double width = math.max(20, 10 + text.length * 5.0);
  return DisplayRect(
    x: field.x - gapPt - width,
    y: field.y + (field.height - heightPt) / 2,
    width: width,
    height: heightPt,
  );
}

DisplayRect _belowOf(
  DisplayRect field,
  String text, {
  double gapPt = 8,
  double heightPt = 10,
}) {
  return DisplayRect(
    x: field.x + field.width * 0.2,
    y: field.y + field.height + gapPt,
    width: field.width * 0.6,
    height: heightPt,
  );
}

DisplayRect _rightOf(
  DisplayRect field,
  String text, {
  double gapPt = 6,
  double heightPt = 8,
}) {
  final double width = math.max(20, 10 + text.length * 5.0);
  return DisplayRect(
    x: field.x + field.width + gapPt,
    y: field.y + (field.height - heightPt) / 2,
    width: width,
    height: heightPt,
  );
}

DisplayRect _aboveOf(
  DisplayRect field,
  String text, {
  double gapPt = 8,
  double heightPt = 10,
}) {
  return DisplayRect(
    x: field.x + field.width * 0.2,
    y: field.y - gapPt - heightPt,
    width: field.width * 0.6,
    height: heightPt,
  );
}

LabelObservation _label(
  String text,
  DisplayRect rect, {
  double confidence = 0.95,
}) {
  return LabelObservation(text: text, rect: rect, ocrConfidence: confidence);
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

void main() {
  test('a left label on the field row is owned and typed by its keyword', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Betrag', _leftOf(fields.single.rect, 'Betrag')),
    ]);
    expect(result.fields.single.labelText, 'Betrag');
    expect(result.fields.single.proposedType, 'number');
    expect(result.fields.single.addedCues, contains('keyword_betrag'));
  });

  test('Miete matches only a standalone keyword, not Mieter/in', () {
    for (final (String text, String expected) in <(String, String)>[
      ('Hauptmieter(in)', 'text'),
      ('Untermieter(in)', 'text'),
      ('Miete', 'number'),
      ('Miete in Euro', 'number'),
    ]) {
      final List<FormFieldCandidate> fields = _fields(_textPage());
      final FieldAssignment assignment = _assign(fields, <LabelObservation>[
        _label(text, _leftOf(fields.single.rect, text)),
      ]).fields.single;
      expect(assignment.proposedType, expected, reason: text);
      expect(
        assignment.addedCues.contains('keyword_miete'),
        expected == 'number',
        reason: text,
      );
    }
  });

  test('Hoehe keeps its number claim on a value field', () {
    for (final String text in <String>['Hoehe', 'Betrag in Hoehe']) {
      final List<FormFieldCandidate> fields = _fields(_textPage());
      final FieldAssignment assignment = _assign(fields, <LabelObservation>[
        _label(text, _leftOf(fields.single.rect, text)),
      ]).fields.single;
      expect(assignment.proposedType, 'number', reason: text);
      expect(assignment.addedCues, contains('keyword_hoehe'), reason: text);
    }
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldAssignment above = _assign(fields, <LabelObservation>[
      _label(
        'Hoehe der (Brutto-)',
        _aboveOf(fields.single.rect, 'Hoehe der (Brutto-)'),
      ),
    ]).fields.single;
    expect(above.proposedType, 'number');
    expect(above.addedCues, contains('keyword_hoehe'));
  });

  test('the living-area instruction types number without a unit observation', () {
    final List<FormFieldCandidate> fields = _fields(_areaFieldPage());
    expect(fields, hasLength(1));
    final DisplayRect field = fields.single.rect;
    const String labelText =
        '(Falls Sie in Untermiete wohnen, geben Sie bitte nur die Quadratmeter '
        'der Räume an, die Sie gemietet haben.)';
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      // The printed instruction sits to the left of the value box on its row.
      // No `m 2` observation: the production text mask erases it before OCR.
      _label(
        labelText,
        DisplayRect(
          x: field.x - 406.33,
          y: field.y + 18.55,
          width: 393.7,
          height: 7.4,
        ),
      ),
    ]).fields.single;
    expect(assignment.labelText, labelText);
    expect(assignment.proposedType, 'number');
    expect(assignment.addedCues, contains('numeric_context'));
  });

  test('the text mask erases the in-field unit and the label types number', () {
    final SyntheticFormPage page = _areaFieldPage();
    // Approximate the real `m 2` glyph strokes inside the value box.
    page.drawLinePt(532.8, 218.2, 536.0, 218.2, 0.8, const <int>[0, 0, 0]);
    page.drawLinePt(539.6, 218.8, 542.0, 218.8, 0.8, const <int>[0, 0, 0]);
    final FormFieldMask mask = FormFieldMaskBuilder.build(
      rgba: page.rgba,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
      pageIndex: 0,
    );
    final FormFieldDetection detection = FormFieldDetector.detect(mask);
    expect(detection.fields, hasLength(1));
    final TextMaskResult textMask = TextMaskBuilder.build(
      rgba: page.rgba,
      mask: mask,
      fields: detection.fields,
    );
    final int unitX = page.pixelX(534.0);
    final int unitY = page.pixelY(218.2);
    final int rawOffset = (unitY * page.widthPx + unitX) * 4;
    expect(page.rgba[rawOffset], lessThan(64));
    // The field mask (detection input) still erases the in-field unit. The OCR
    // hand-off is a separate image (FEX-DE-10H).
    expect(textMask.luminanceAt(unitX, unitY), 255);

    final DisplayRect field = detection.fields.single.rect;
    const String labelText =
        '(Falls Sie in Untermiete wohnen, geben Sie bitte nur die Quadratmeter '
        'der Räume an, die Sie gemietet haben.)';
    final FieldAssignment assignment = _assign(
      detection.fields,
      <LabelObservation>[
        _label(
          labelText,
          DisplayRect(
            x: field.x - 406.33,
            y: field.y + 18.55,
            width: 393.7,
            height: 7.4,
          ),
        ),
      ],
    ).fields.single;
    expect(assignment.labelText, labelText);
    expect(assignment.proposedType, 'number');
    expect(assignment.addedCues, contains('numeric_context'));
  });

  test('a prose instruction keeps its number beside a neutral heading', () {
    final List<FormFieldCandidate> fields = _fields(_areaFieldPage());
    expect(fields, hasLength(1));
    final DisplayRect field = fields.single.rect;
    const String labelText =
        '(Falls Sie in Untermiete wohnen, geben Sie bitte nur die Quadratmeter '
        'der Räume an, die Sie gemietet haben.)';
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      // The real page-6 block: the instruction shares its row with the
      // neutral `Gesamtfläche des Wohnraums` heading. The heading is neutral
      // evidence above/left of the cell; it must not demote the measurement.
      _label(
        labelText,
        DisplayRect(
          x: field.x - 406.33,
          y: field.y + 18.55,
          width: 393.7,
          height: 7.4,
        ),
      ),
      _label(
        'Gesamtfläche des Wohnraums',
        DisplayRect(x: 61.92, y: 214.3, width: 146.0, height: 7.4),
      ),
    ]).fields.single;
    expect(assignment.labelText, labelText);
    expect(assignment.proposedType, 'number');
    expect(assignment.addedCues, contains('numeric_context'));
    // A prose instruction is not a `Miete` caption: no compound-head claim.
    expect(assignment.addedCues, isNot(contains('keyword_miete')));
  });

  test('a short measurement value label types number', () {
    for (final String text in <String>[
      'Quadratmeter',
      'qm',
      'Wohnfläche',
      'Wohnfläche:',
      'Fläche:',
      'Fläche in m²',
      'Gesamtfläche',
    ]) {
      final List<FormFieldCandidate> fields = _fields(_textPage());
      final FieldAssignment assignment = _assign(fields, <LabelObservation>[
        _label(text, _leftOf(fields.single.rect, text)),
      ]).fields.single;
      expect(assignment.proposedType, 'number', reason: text);
      expect(assignment.addedCues, contains('numeric_context'), reason: text);
      expect(
        assignment.addedCues.where((String cue) => cue.startsWith('keyword_')),
        isEmpty,
        reason: text,
      );
    }
  });

  test('a measurement word in a prose question is not numeric evidence', () {
    for (final String prose in <String>[
      'Wie viele Quadratmeter hat die Wohnung?',
      'Wie hoch ist die Wohnfläche',
    ]) {
      final List<FormFieldCandidate> fields = _fields(_textPage());
      final FieldAssignment assignment = _assign(fields, <LabelObservation>[
        _label(prose, _aboveOf(fields.single.rect, prose, heightPt: 12)),
      ]).fields.single;
      expect(assignment.labelText, prose, reason: prose);
      expect(assignment.proposedType, 'text', reason: prose);
      expect(
        assignment.addedCues,
        isNot(contains('numeric_context')),
        reason: prose,
      );
    }
  });

  test('a measurement label on a multiline block stays multiline', () {
    final List<FormFieldCandidate> fields = _fields(_tallPage());
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Wohnfläche', _leftOf(fields.single.rect, 'Wohnfläche')),
    ]).fields.single;
    expect(assignment.proposedType, 'multiline');
    expect(assignment.addedCues, isNot(contains('numeric_context')));
  });

  test('a checkbox option with a measurement unit stays checkbox', () {
    for (final String text in <String>['Wohnfläche in m²', 'Quadratmeter']) {
      final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
      final FieldAssignment assignment = _assign(fields, <LabelObservation>[
        _label(text, _rightOf(fields.single.rect, text)),
      ]).fields.single;
      expect(assignment.proposedType, 'checkbox', reason: text);
      expect(
        assignment.addedCues,
        isNot(contains('numeric_context')),
        reason: text,
      );
      expect(
        assignment.addedCues.where((String cue) => cue.startsWith('keyword_')),
        isEmpty,
        reason: text,
      );
    }
  });

  test('real keyword fields keep their type claims', () {
    for (final (String text, String expectedType, bool numeric)
        in <(String, String, bool)>[
          ('Miete', 'number', true),
          ('Hoehe', 'number', true),
          ('Unterschrift', 'signature', false),
          ('PLZ', 'text', true),
        ]) {
      final List<FormFieldCandidate> fields = _fields(_textPage());
      final FieldAssignment assignment = _assign(fields, <LabelObservation>[
        _label(text, _leftOf(fields.single.rect, text)),
      ]).fields.single;
      expect(assignment.proposedType, expectedType, reason: text);
      expect(
        assignment.addedCues,
        numeric
            ? contains('numeric_context')
            : isNot(contains('numeric_context')),
        reason: text,
      );
      expect(
        assignment.addedCues.where((String cue) => cue.startsWith('keyword_')),
        isNotEmpty,
        reason: text,
      );
    }
  });

  test('a checkbox option label adds no numeric or date keyword cues', () {
    for (final String text in <String>[
      'Hauptmieter(in)',
      'Untermieter(in)',
      'Miete',
      'Verletztengeld in Hoehe',
      'Geburtsdatum',
    ]) {
      final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
      final FieldAssignment assignment = _assign(fields, <LabelObservation>[
        _label(text, _rightOf(fields.single.rect, text)),
      ]).fields.single;
      expect(assignment.proposedType, 'checkbox', reason: text);
      expect(
        assignment.addedCues.where((String cue) => cue.startsWith('keyword_')),
        isEmpty,
        reason: text,
      );
      expect(
        assignment.addedCues,
        isNot(contains('numeric_context')),
        reason: text,
      );
      expect(
        assignment.addedCues,
        isNot(contains('date_context')),
        reason: text,
      );
    }
  });

  test('an above label in the field column is owned', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Unterschrift', _aboveOf(fields.single.rect, 'Unterschrift')),
    ]);
    expect(result.fields.single.labelText, 'Unterschrift');
    expect(result.fields.single.proposedType, 'signature');
  });

  test('a shared table header labels and types its column cells', () {
    final List<FormFieldCandidate> fields = List<FormFieldCandidate>.of(
      _fields(_tableColumnPage()),
    );
    expect(fields, hasLength(2));
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.y.compareTo(b.rect.y),
    );
    final FieldTypingResult typing = _assign(fields, <LabelObservation>[
      _label(
        'Geburtsdatum',
        DisplayRect(x: 100, y: 60, width: 150, height: 10),
      ),
    ]);
    for (final FieldAssignment assignment in typing.fields) {
      expect(assignment.labelText, 'Geburtsdatum');
      expect(assignment.proposedType, 'date');
      expect(assignment.addedCues, contains('keyword_geburtsdatum'));
    }
  });

  test('a shared table header types a Betrag column as number', () {
    final List<FormFieldCandidate> fields = _fields(_tableColumnPage());
    final FieldTypingResult typing = _assign(fields, <LabelObservation>[
      _label('Betrag', DisplayRect(x: 100, y: 60, width: 150, height: 10)),
    ]);
    for (final FieldAssignment assignment in typing.fields) {
      expect(assignment.labelText, 'Betrag');
      expect(assignment.proposedType, 'number');
    }
  });

  test('a column header may be far above a long table', () {
    final List<FormFieldCandidate> fields = List<FormFieldCandidate>.of(
      _fields(_fourFieldPage()),
    );
    final FieldTypingResult typing = _assign(fields, <LabelObservation>[
      _label(
        'Geburtsdatum',
        DisplayRect(x: 300, y: 20, width: 150, height: 10),
      ),
    ]);
    for (final FieldAssignment assignment in typing.fields) {
      expect(assignment.labelText, 'Geburtsdatum');
      expect(assignment.proposedType, 'date');
    }
  });

  test('a single cell under a far header stays unlabelled', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldTypingResult typing = _assign(fields, <LabelObservation>[
      _label(
        'Geburtsdatum',
        DisplayRect(x: 100, y: 20, width: 150, height: 10),
      ),
    ]);
    expect(typing.fields.single.labelText, isNull);
    expect(typing.fields.single.proposedType, isNull);
  });

  test('a full-width section title is not shared as a column header', () {
    final List<FormFieldCandidate> fields = List<FormFieldCandidate>.of(
      _fields(_tableColumnPage()),
    );
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.y.compareTo(b.rect.y),
    );
    final FieldTypingResult typing = _assign(fields, <LabelObservation>[
      _label('Geburtsdatum', DisplayRect(x: 40, y: 60, width: 400, height: 10)),
    ]);
    expect(typing.fields.last.labelText, isNull);
  });

  test('a cell with its own row label keeps it over a shared header', () {
    final List<FormFieldCandidate> fields = List<FormFieldCandidate>.of(
      _fields(_tableColumnPage()),
    );
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.y.compareTo(b.rect.y),
    );
    final FieldTypingResult typing = _assign(fields, <LabelObservation>[
      _label(
        'Geburtsdatum',
        DisplayRect(x: 100, y: 60, width: 150, height: 10),
      ),
      _label('Name', _leftOf(fields.last.rect, 'Name')),
    ]);
    expect(typing.fields.first.labelText, 'Geburtsdatum');
    expect(typing.fields.last.labelText, 'Name');
  });

  test('a signature field assembles the §2 signature_area cue', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldTypingResult typing = _assign(fields, <LabelObservation>[
      _label('Unterschrift', _aboveOf(fields.single.rect, 'Unterschrift')),
    ]);
    expect(typing.fields.single.proposedType, 'signature');
    final List<Map<String, Object?>> suggestions = FieldAssembly.assemble(
      pageIndex: 0,
      candidates: fields,
      typing: typing,
      ocrUsed: true,
      pageContrastLow: false,
    );
    final Map<String, Object?> evidence =
        suggestions.single['evidence']! as Map<String, Object?>;
    expect(evidence['cues'], contains('signature_area'));
    // Core's acceptance of a signature suggestion with this cue is pinned by
    // `packages/feldexa_core/test/field_test.dart` ("requires the signature cue
    // for a signature suggestion"); recognition must not depend on core.
  });

  test('a checkbox owns its right-hand label, not the left neighbour', () {
    final List<FormFieldCandidate> fields = List<FormFieldCandidate>.of(
      _fields(_checkboxRowPage()),
    );
    expect(fields, hasLength(3));
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.x.compareTo(b.rect.x),
    );
    final List<LabelObservation> labels = <LabelObservation>[
      _label('Zahlungsart', _leftOf(fields.first.rect, 'Zahlungsart')),
      for (int index = 0; index < fields.length; index++)
        _label(
          <String>['Barzahlung', 'Überweisung', 'Lastschrift'][index],
          _rightOf(fields[index].rect, 'Barzahlung'),
        ),
    ];
    final FieldTypingResult result = _assign(fields, labels);
    expect(
      result.fields.map((FieldAssignment a) => a.labelText).toList(),
      <String>['Barzahlung', 'Überweisung', 'Lastschrift'],
    );
    expect(
      result.fields.map((FieldAssignment a) => a.id).toList(),
      fields.map((FormFieldCandidate f) => f.id).toList(),
      reason: 'ids are the frozen inventory ids in input order',
    );
  });

  test('a tall neutral field is multiline by the §3.2 geometry rule', () {
    final List<FormFieldCandidate> fields = _fields(_tallPage());
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Bemerkung', _leftOf(fields.single.rect, 'Bemerkung')),
      _label('Zeile', DisplayRect(x: 10, y: 400, width: 40, height: 10)),
    ]);
    expect(result.fields.single.proposedType, 'multiline');
  });

  test('a short field stays text below the 24 pt multiline floor', () {
    final List<FormFieldCandidate> fields = _fields(
      _page()..fillRectPt(100, 100, 200, 22, _white),
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Bemerkung', _leftOf(fields.single.rect, 'Bemerkung')),
      _label('Zeile', DisplayRect(x: 10, y: 400, width: 40, height: 8)),
    ]);
    expect(result.fields.single.proposedType, 'text');
  });

  test('a very wide box stays text despite detector padding', () {
    final List<FormFieldCandidate> fields = _fields(
      _page()..fillRectPt(100, 100, 300, 24.1, _white),
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Bemerkung', _leftOf(fields.single.rect, 'Bemerkung')),
      _label('Zeile', DisplayRect(x: 10, y: 400, width: 40, height: 8)),
    ]);
    expect(result.fields.single.proposedType, 'text');
  });

  test('the owning label bounds the multiline reference', () {
    final List<FormFieldCandidate> fields = _fields(
      _page()..fillRectPt(100, 100, 200, 30, _white),
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        'Bemerkung',
        _leftOf(fields.single.rect, 'Bemerkung', heightPt: 14),
      ),
      _label('Zeile', DisplayRect(x: 10, y: 400, width: 40, height: 8)),
    ]);
    expect(result.fields.single.proposedType, 'text');
  });

  test('text inside a field is never shared as a table header', () {
    final List<FormFieldCandidate> fields = _fields(
      _page()
        ..fillRectPt(100, 100, 300, 80, _white)
        ..fillRectPt(100, 210, 300, 80, _white)
        ..fillRectPt(100, 320, 300, 80, _white),
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Betrag', DisplayRect(x: 120, y: 120, width: 60, height: 10)),
    ]);
    expect(
      result.fields.map((FieldAssignment field) => field.labelText),
      everyElement(isNot('Betrag')),
    );
    expect(
      result.fields.map((FieldAssignment field) => field.proposedType),
      everyElement(isNot('number')),
    );
  });

  test('a keyword class outranks the multiline geometry', () {
    final List<FormFieldCandidate> fields = _fields(_tallPage());
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Betrag', _leftOf(fields.single.rect, 'Betrag')),
      _label('Zeile', DisplayRect(x: 10, y: 400, width: 40, height: 10)),
    ]);
    expect(result.fields.single.proposedType, 'number');
  });

  test(
    'the own-label date mask types the field, a neighbouring mask does not',
    () {
      final SyntheticFormPage page = _page()
        ..fillRectPt(100, 100, 200, 20, _white)
        ..fillRectPt(100, 170, 200, 20, _white);
      final List<FormFieldCandidate> fields = List<FormFieldCandidate>.of(
        _fields(page),
      );
      fields.sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
      expect(fields, hasLength(2));
      final FieldTypingResult result = _assign(fields, <LabelObservation>[
        _label('Vorname', _leftOf(fields[0].rect, 'Vorname')),
        _label('Geburtsort', _leftOf(fields[1].rect, 'Geburtsort')),
        // The mask sits 21.25 pt below the first field and 20.1 pt above the
        // second: it is neither field's own-label block.
        _label(
          'TT.MM.JJJJ',
          DisplayRect(
            x: fields[0].rect.x + 20,
            y: fields[0].rect.y + 41.25,
            width: 60,
            height: 10,
          ),
        ),
      ]);
      expect(result.fields[0].proposedType, 'text');
      expect(result.fields[1].proposedType, 'text');
    },
  );

  test('a date mask on the field row types the field as date', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        'TT.MM.JJJJ',
        DisplayRect(
          x: fields.single.rect.x + 20,
          y: fields.single.rect.y + 5,
          width: 60,
          height: 10,
        ),
      ),
    ]);
    expect(result.fields.single.proposedType, 'date');
    expect(result.fields.single.addedCues, contains('date_context'));
  });

  test('an unlabelled checkbox keeps its geometry type', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxRowPage());
    final FieldTypingResult result = _assign(
      fields,
      const <LabelObservation>[],
    );
    for (final FieldAssignment assignment in result.fields) {
      expect(assignment.proposedType, 'checkbox');
      expect(assignment.labelText, isNull);
    }
  });

  test(
    'an unlabelled text field stays untyped in typing and defaults in assembly',
    () {
      final List<FormFieldCandidate> fields = _fields(_textPage());
      final FieldTypingResult typing = _assign(
        fields,
        const <LabelObservation>[],
      );
      expect(typing.fields.single.proposedType, isNull);
      final List<Map<String, Object?>> suggestions = FieldAssembly.assemble(
        pageIndex: 0,
        candidates: fields,
        typing: typing,
        ocrUsed: false,
        pageContrastLow: false,
      );
      expect(suggestions.single['proposedType'], 'text');
      expect(suggestions.single['labelText'], isNull);
      expect(suggestions.single['id'], 's_p0_0001');
    },
  );

  test('the assembly emits the §3.3 contrast it scored', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldTypingResult typing = _assign(fields, <LabelObservation>[
      _label('Betrag', _leftOf(fields.single.rect, 'Betrag')),
    ]);
    List<Map<String, Object?>> assemble({required bool pageContrastLow}) {
      return FieldAssembly.assemble(
        pageIndex: 0,
        candidates: fields,
        typing: typing,
        ocrUsed: true,
        pageContrastLow: pageContrastLow,
      );
    }

    final Map<String, Object?> normal = assemble(pageContrastLow: false).single;
    final Map<String, Object?> low = assemble(pageContrastLow: true).single;
    final Map<String, Object?> normalEvidence =
        normal['evidence']! as Map<String, Object?>;
    final Map<String, Object?> lowEvidence =
        low['evidence']! as Map<String, Object?>;
    expect(normalEvidence['contrast'], 'normal');
    expect(lowEvidence['contrast'], 'low');
    // The emitted evidence is the model input: the page contrast is the only
    // difference, so confidence must differ by exactly the §3.3 −0.20 term.
    expect(
      (normal['confidence']! as num).toDouble(),
      closeTo((low['confidence']! as num).toDouble() + 0.20, 1e-9),
    );
    expect(normalEvidence['cueAgreement'], lowEvidence['cueAgreement']);
  });

  test('value-fit admission drops a detected rect that cannot hold text', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 100, 120, 6.5, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    expect(fields, hasLength(1));
    final FieldTypingResult typing = _assign(
      fields,
      const <LabelObservation>[],
    );
    final List<Map<String, Object?>> suggestions = FieldAssembly.assemble(
      pageIndex: 0,
      candidates: fields,
      typing: typing,
      ocrUsed: false,
      pageContrastLow: false,
    );
    expect(suggestions, isEmpty);
  });

  test('typing is order-independent', () {
    final List<FormFieldCandidate> fields = _fields(_twoTextPage());
    final List<LabelObservation> labels = <LabelObservation>[
      _label('Vorname', _leftOf(fields.first.rect, 'Vorname')),
      _label('Nachname', _rightOf(fields.last.rect, 'Nachname')),
    ];
    final FieldTypingResult forward = _assign(fields, labels);
    final FieldTypingResult reversed = _assign(
      fields,
      labels.reversed.toList(),
    );
    expect(
      forward.fields.map((FieldAssignment a) => a.labelText).toList(),
      reversed.fields.map((FieldAssignment a) => a.labelText).toList(),
    );
  });

  test('an observation outside the page is a content-free error', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    expect(
      () => _assign(fields, <LabelObservation>[
        _label(
          'Geheim',
          DisplayRect(x: _pageWidthPt + 10, y: 10, width: 10, height: 10),
        ),
      ]),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError error) => error.toString(),
          'message',
          isNot(contains('Geheim')),
        ),
      ),
    );
  });

  test('an invalid label confidence is a content-free error', () {
    for (final double invalid in <double>[double.nan, 1.5, -0.1]) {
      try {
        LabelObservation(
          text: 'Geheim',
          rect: DisplayRect(x: 10, y: 10, width: 40, height: 8),
          ocrConfidence: invalid,
        );
        fail('expected an ArgumentError for $invalid');
      } on ArgumentError catch (error) {
        expect(error.toString(), isNot(contains('Geheim')));
      }
    }
  });

  test('a text field does not take a right-hand label', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Bemerkung', _rightOf(fields.single.rect, 'Bemerkung')),
    ]);
    expect(result.fields.single.labelText, isNull);
    expect(result.fields.single.proposedType, isNull);
    expect(result.untypedCount, 1);
  });

  test('a left label outranks above and below labels', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Vorname', _aboveOf(fields.single.rect, 'Vorname')),
      _label('Nachname', _belowOf(fields.single.rect, 'Nachname')),
      _label('Name', _leftOf(fields.single.rect, 'Name')),
    ]);
    final FieldAssignment assignment = result.fields.single;
    expect(assignment.labelText, 'Name');
    expect(assignment.labelPosition, FieldLabelPosition.left);
    expect(assignment.ambiguousLabel, isFalse);
  });

  test('an above label without column alignment is not assigned', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label(
        'Name',
        DisplayRect(x: 0, y: fields.single.rect.y - 30, width: 60, height: 10),
      ),
    ]).fields.single;
    expect(assignment.labelText, isNull);
    expect(assignment.ambiguousLabel, isFalse);
  });

  test('a below label is owned and above outranks below', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldAssignment below = _assign(fields, <LabelObservation>[
      _label('Unterschrift', _belowOf(fields.single.rect, 'Unterschrift')),
    ]).fields.single;
    expect(below.labelText, 'Unterschrift');
    expect(below.labelPosition, FieldLabelPosition.below);
    expect(below.proposedType, 'signature');
    expect(below.addedCues, contains('label_below'));

    final FieldAssignment both = _assign(fields, <LabelObservation>[
      _label('Betrag', _aboveOf(fields.single.rect, 'Betrag')),
      _label('Unterschrift', _belowOf(fields.single.rect, 'Unterschrift')),
    ]).fields.single;
    expect(both.labelPosition, FieldLabelPosition.above);
    expect(both.labelText, 'Betrag');
  });

  test('an inline bottom caption outranks a repeated prompt above', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final DisplayRect inline = DisplayRect(
      x: field.x + field.width * 0.2,
      y: field.y + field.height,
      width: field.width * 0.6,
      height: 10,
    );
    final DisplayRect repeatedAbove = DisplayRect(
      x: field.x + field.width * 0.2,
      y: field.y - 30,
      width: field.width * 0.6,
      height: 10,
    );
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Unterschrift', repeatedAbove),
      _label('Unterschrift', inline),
    ]).fields.single;
    expect(assignment.labelText, 'Unterschrift');
    expect(assignment.labelPosition, FieldLabelPosition.below);
    expect(assignment.proposedType, 'signature');
  });

  test('page prose below an inline signature prompt is not a conflict', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final DisplayRect inline = DisplayRect(
      x: field.x + field.width * 0.2,
      y: field.y + field.height,
      width: field.width * 0.6,
      height: 10,
    );
    final DisplayRect prose = DisplayRect(
      x: field.x,
      y: field.y + field.height + 30,
      width: field.width,
      height: 10,
    );
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Unterschrift', inline),
      _label('Die Fragen und Hinweise wurden übersetzt.', prose),
    ]).fields.single;
    expect(assignment.labelText, 'Unterschrift');
    expect(assignment.labelPosition, FieldLabelPosition.below);
    expect(assignment.proposedType, 'signature');
    expect(assignment.ambiguousLabel, isFalse);
  });

  test('a low-confidence label is not credible', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Name', _leftOf(fields.single.rect, 'Name'), confidence: 0.4),
    ]).fields.single;
    expect(assignment.labelText, isNull);
    expect(assignment.proposedType, isNull);
  });

  test('a bare date mask is evidence, not a label', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('TT.MM.JJJJ', _leftOf(fields.single.rect, 'TT.MM.JJJJ')),
    ]).fields.single;
    // Attaching the bare mask as a left label would add the alignment cue.
    expect(assignment.labelText, isNull);
    expect(assignment.labelPosition, isNull);
    expect(assignment.addedCues, isNot(contains('ocr_alignment_right')));
    // The mask is still the field's own row evidence (§3.2 step 4).
    expect(assignment.proposedType, 'date');
    expect(assignment.addedCues, contains('date_context'));
  });

  test('field content is never a label', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label(
        'Betrag',
        DisplayRect(
          x: field.x + field.width * 0.2,
          y: field.y - 1.5,
          width: field.width * 0.6,
          height: 3.4,
        ),
      ),
    ]).fields.single;
    expect(assignment.labelText, isNull);
    expect(assignment.proposedType, isNull);
  });

  test('a left label on the own row outranks a higher-scoring above label', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(300, 100, 150, 20, _white)
      ..fillRectPt(100, 130, 150, 20, _white);
    final List<FormFieldCandidate> fields =
        List<FormFieldCandidate>.of(_fields(page))..sort(
          (FormFieldCandidate a, FormFieldCandidate b) =>
              a.rect.y.compareTo(b.rect.y),
        );
    expect(fields, hasLength(2));
    final FormFieldCandidate ownRow = fields[0];
    final FormFieldCandidate lower = fields[1];
    final DisplayRect shared = DisplayRect(
      x: lower.rect.x,
      y: ownRow.rect.y + ownRow.rect.height / 2 - 4,
      width: ownRow.rect.x - 20 - lower.rect.x,
      height: 8,
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Name', shared),
    ]);
    expect(result.fields[0].labelText, 'Name');
    expect(result.fields[0].labelPosition, FieldLabelPosition.left);
    expect(result.fields[1].labelText, isNull);
  });

  test('equal same-position labels are flagged and confidence is halved', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect labelRect = _leftOf(fields.single.rect, 'Vorname');
    final FieldAssignment single = _assign(fields, <LabelObservation>[
      _label('Vorname', labelRect),
    ]).fields.single;
    final FieldAssignment duplicated = _assign(fields, <LabelObservation>[
      _label('Vorname', labelRect),
      _label('Vorname', labelRect),
    ]).fields.single;
    expect(duplicated.ambiguousLabel, isTrue);
    expect(duplicated.labelText, 'Vorname');
    expect(duplicated.proposedType, 'text');
    expect(
      duplicated.assignmentConfidence,
      lessThan(single.assignmentConfidence),
    );
    expect(
      duplicated.assignmentConfidence,
      closeTo(single.assignmentConfidence * 0.5, 1e-9),
    );
  });

  test('contradictory label semantics stay conservative text', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect first = _leftOf(fields.single.rect, 'Geburtsdatum');
    final DisplayRect second = _leftOf(fields.single.rect, 'Steuernummer');
    expect(first.width, second.width);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Geburtsdatum', first),
      _label('Steuernummer', second),
    ]);
    final FieldAssignment assignment = result.fields.single;
    expect(assignment.ambiguousLabel, isTrue);
    expect(assignment.proposedType, 'text');
    expect(result.ambiguousCount, 1);
  });

  test('a third contradictory label in the same position is flagged', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Betrag', _leftOf(fields.single.rect, 'Betrag')),
      _label('Summe', _leftOf(fields.single.rect, 'Summe', gapPt: 20)),
      _label('Datum', _leftOf(fields.single.rect, 'Datum', gapPt: 40)),
    ]).fields.single;
    // The top two labels are both `number`; only the third contradicts. A
    // top-2-only check would miss it.
    expect(assignment.labelText, 'Betrag');
    expect(assignment.ambiguousLabel, isTrue);
    expect(assignment.proposedType, 'text');
  });

  test('a lower-priority contradicting label does not flag ambiguity', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Betrag', _leftOf(fields.single.rect, 'Betrag')),
      _label('Summe', _leftOf(fields.single.rect, 'Summe', gapPt: 20)),
      _label('Datum', _aboveOf(fields.single.rect, 'Datum')),
    ]).fields.single;
    // Strict position priority owns the left labels; the heading above is not
    // a competitor (#402), so the row keeps `number`.
    expect(assignment.labelText, 'Betrag');
    expect(assignment.labelPosition, FieldLabelPosition.left);
    expect(assignment.ambiguousLabel, isFalse);
    expect(assignment.proposedType, 'number');
  });

  test('a date label owns its type over a neutral co-label above', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Geburtsdatum', _aboveOf(field, 'Geburtsdatum')),
      _label('Geburtsort', _aboveOf(field, 'Geburtsort', gapPt: 28)),
    ]).fields.single;
    expect(assignment.labelText, 'Geburtsdatum');
    expect(assignment.labelPosition, FieldLabelPosition.above);
    expect(assignment.proposedType, 'date');
    expect(assignment.addedCues, contains('keyword_geburtsdatum'));
  });

  test('a sibling field label does not demote the shared birth date', () {
    final List<FormFieldCandidate> fields = List<FormFieldCandidate>.of(
      _fields(_birthBlockPage()),
    );
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.y.compareTo(b.rect.y),
    );
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      // The real page-2 stacked header: the date label above the place label.
      _label(
        'Geburtsdatum,',
        DisplayRect(x: 175.58, y: 67.667, width: 53.025, height: 7.437),
      ),
      _label(
        'Geburtsort',
        DisplayRect(x: 175.58, y: 76.807, width: 37.844, height: 7.437),
      ),
    ]);
    // The printed `Geburtsdatum,` / `Geburtsort` stack is one caption block
    // for the shared date cells, but each cell types from its own anchor line:
    // the upper place cell keeps its neutral line and stays `text`, the lower
    // date cell displays the block and stays `date`. The block text alone must
    // not force one class.
    const String header = 'Geburtsdatum, Geburtsort';
    expect(result.fields[0].labelText, 'Geburtsort');
    expect(result.fields[0].proposedType, 'text');
    expect(result.fields[1].labelText, header);
    expect(result.fields[1].proposedType, 'date');
    expect(result.fields[1].addedCues, contains('keyword_geburtsdatum'));
    expect(result.fields[1].ambiguousLabel, isFalse);
  });

  test('date vs signature co-labels stay conservative text', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Geburtsdatum', _aboveOf(field, 'Geburtsdatum')),
      _label('Unterschrift', _aboveOf(field, 'Unterschrift', gapPt: 28)),
    ]).fields.single;
    expect(assignment.proposedType, 'text');
    expect(assignment.ambiguousLabel, isTrue);
  });

  test('date vs number co-labels stay conservative text', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Geburtsdatum', _aboveOf(field, 'Geburtsdatum')),
      _label('Betrag', _aboveOf(field, 'Betrag', gapPt: 28)),
    ]).fields.single;
    expect(assignment.proposedType, 'text');
    expect(assignment.ambiguousLabel, isTrue);
  });

  test('date vs guarded-text co-labels stay conservative text', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Geburtsdatum', _aboveOf(field, 'Geburtsdatum')),
      _label('Monat', _aboveOf(field, 'Monat', gapPt: 28)),
    ]).fields.single;
    expect(assignment.proposedType, 'text');
    expect(assignment.ambiguousLabel, isTrue);
  });

  test('one label is not shared by two text fields', () {
    final List<FormFieldCandidate> fields = _fields(_twoTextPage());
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        'Name',
        DisplayRect(
          x: 150,
          y: fields.first.rect.y - 8 - 10,
          width: 180,
          height: 10,
        ),
      ),
    ]);
    // Contract §2: a printed label belongs to exactly one field.
    expect(
      result.fields.where((FieldAssignment a) => a.labelText != null),
      hasLength(1),
    );
    expect(result.untypedCount, 1);
  });

  test(
    'aligned checkboxes share one heading label (contract §2 exception)',
    () {
      final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
      expect(fields, hasLength(2));
      final DisplayRect firstRect = fields.first.rect;
      final DisplayRect lastRect = fields.last.rect;
      final DisplayRect heading = DisplayRect(
        x: firstRect.x - 5,
        y: firstRect.y - 18,
        width: lastRect.x + lastRect.width - firstRect.x + 10,
        height: 10,
      );
      final FieldTypingResult result = _assign(fields, <LabelObservation>[
        _label('Ja', heading),
      ]);
      expect(result.fields, hasLength(2));
      for (final FieldAssignment assignment in result.fields) {
        expect(assignment.labelText, 'Ja', reason: assignment.id);
        expect(assignment.proposedType, 'checkbox', reason: assignment.id);
        expect(assignment.ambiguousLabel, isFalse, reason: assignment.id);
      }
    },
  );

  test('signature, number, numeric text and date guards', () {
    String typeFor(String label) {
      final List<FormFieldCandidate> fields = _fields(_textPage());
      return _assign(fields, <LabelObservation>[
        _label(label, _leftOf(fields.single.rect, label)),
      ]).fields.single.proposedType!;
    }

    expect(typeFor('Unterschrift'), 'signature');
    expect(typeFor('IBAN'), 'number');
    expect(typeFor('PLZ'), 'text');
    expect(typeFor('Datum'), 'date');
    // §3.2 guard: `Monat`/`Zeitraum`/`von`/`bis` never force a fake date.
    expect(typeFor('Monat Datum'), 'text');
  });

  test('a keyword class outranks the own date mask', () {
    FieldAssignment masked(String label) {
      final List<FormFieldCandidate> fields = _fields(_textPage());
      final DisplayRect field = fields.single.rect;
      final DisplayRect ownRowMask = DisplayRect(
        x: field.x + field.width + 6,
        y: field.y + (field.height - 8) / 2,
        width: 70,
        height: 8,
      );
      return _assign(fields, <LabelObservation>[
        _label(label, _leftOf(field, label)),
        _label('TT.MM.JJJJ', ownRowMask),
      ]).fields.single;
    }

    final FieldAssignment betrag = masked('Betrag');
    expect(betrag.proposedType, 'number');
    expect(betrag.addedCues, containsAll(<String>['keyword_betrag']));
    expect(betrag.addedCues, contains('date_context'));

    expect(masked('Unterschrift').proposedType, 'signature');
    final FieldAssignment plz = masked('PLZ');
    expect(plz.proposedType, 'text');
    expect(plz.addedCues, contains('date_context'));
    expect(masked('Datum').proposedType, 'date');
    expect(masked('Monat').proposedType, 'text');
  });

  test('a mask-only field is typed date with date_context', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final DisplayRect ownRow = DisplayRect(
      x: field.x + field.width + 6,
      y: field.y + (field.height - 8) / 2,
      width: 70,
      height: 8,
    );
    final FieldAssignment onRow = _assign(fields, <LabelObservation>[
      _label('TT.MM.JJJJ', ownRow),
    ]).fields.single;
    expect(onRow.proposedType, 'date');
    expect(onRow.labelText, isNull);
    expect(onRow.addedCues, contains('date_context'));

    final FieldAssignment above = _assign(fields, <LabelObservation>[
      _label('TT.MM.JJJJ', _aboveOf(field, 'TT.MM.JJJJ')),
    ]).fields.single;
    expect(above.proposedType, 'date');
    expect(above.labelText, isNull);
    expect(above.addedCues, contains('date_context'));

    final FieldAssignment none = _assign(
      fields,
      const <LabelObservation>[],
    ).fields.single;
    expect(none.proposedType, isNull);
    expect(none.addedCues, isEmpty);
  });

  test('a neighbouring date mask does not type another field', () {
    final List<FormFieldCandidate> fields = _fields(_fourFieldPage());
    expect(fields, hasLength(4));
    final List<FormFieldCandidate> sorted = List<FormFieldCandidate>.of(fields)
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    final DisplayRect middle = sorted[1].rect;
    final FieldTypingResult result = _assign(sorted, <LabelObservation>[
      _label('Vorname', _leftOf(sorted[0].rect, 'Vorname')),
      _label('Angabe', _leftOf(middle, 'Angabe')),
      _label('Geburtsort', _leftOf(sorted[2].rect, 'Geburtsort')),
      _label('Geburtsdatum', _leftOf(sorted[3].rect, 'Geburtsdatum')),
      _label(
        'TT.MM.JJJJ',
        DisplayRect(x: 210, y: middle.y + 6, width: 70, height: 8),
      ),
    ]);
    // #335: the mask types only the field on its own row band.
    expect(result.fields[0].proposedType, 'text', reason: 'Vorname');
    expect(result.fields[1].proposedType, 'date');
    expect(result.fields[1].addedCues, contains('date_context'));
    expect(result.fields[2].proposedType, 'text', reason: 'Geburtsort');
    expect(result.fields[3].proposedType, 'date');
  });

  test('the own-label date rule holds beside a tall block', () {
    final List<FormFieldCandidate> fields = _fields(_dateBlockPage());
    expect(fields, hasLength(3));
    final DisplayRect geburtsdatum = fields[1].rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Vorname', _leftOf(fields[0].rect, 'Vorname')),
      _label('Geburtsdatum', _leftOf(geburtsdatum, 'Geburtsdatum')),
      _label(
        'TT.MM.JJJJ',
        DisplayRect(
          x: geburtsdatum.x + geburtsdatum.width + 6,
          y: geburtsdatum.y + (geburtsdatum.height - 10) / 2,
          width: 70,
          height: 10,
        ),
      ),
    ]);
    expect(result.fields[0].proposedType, 'text');
    expect(result.fields[1].proposedType, 'date');
    expect(result.fields[1].addedCues, contains('date_context'));
    // The unlabelled tall block stays untyped (no hallucinated multiline).
    expect(result.fields[2].proposedType, isNull);
  });

  test('a mask inside the own label text types date', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label(
        'Datum TT.MM.JJJJ',
        _leftOf(fields.single.rect, 'Datum TT.MM.JJJJ'),
      ),
    ]).fields.single;
    expect(assignment.proposedType, 'date');
    expect(assignment.addedCues, contains('date_context'));
  });

  test('a mask on the own label line counts only over the field column', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final DisplayRect label = _aboveOf(field, 'Angabe');
    final FieldAssignment overColumn = _assign(fields, <LabelObservation>[
      _label('Angabe', label),
      _label(
        'TT.MM.JJJJ',
        DisplayRect(
          x: field.x + field.width * 0.7,
          y: label.y,
          width: 60,
          height: label.height,
        ),
      ),
    ]).fields.single;
    expect(overColumn.labelText, 'Angabe');
    expect(overColumn.proposedType, 'date');
    expect(overColumn.addedCues, contains('date_context'));

    final FieldAssignment beside = _assign(fields, <LabelObservation>[
      _label('Angabe', label),
      _label(
        'TT.MM.JJJJ',
        DisplayRect(x: 10, y: label.y, width: 60, height: label.height),
      ),
    ]).fields.single;
    expect(beside.labelText, 'Angabe');
    expect(beside.proposedType, 'text');
    expect(beside.addedCues, isNot(contains('date_context')));
  });

  test('a below-threshold mask does not type a field as date', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final FieldAssignment assignment = _assign(fields, <LabelObservation>[
      _label('Name', _leftOf(field, 'Name')),
      _label(
        'TT.MM.JJJJ',
        DisplayRect(
          x: field.x + field.width + 6,
          y: field.y + (field.height - 8) / 2,
          width: 70,
          height: 8,
        ),
        confidence: 0.4,
      ),
    ]).fields.single;
    expect(assignment.proposedType, 'text');
    expect(assignment.addedCues, isNot(contains('date_context')));
  });

  test('OCR observations never create, remove, move or merge fields', () {
    final List<FormFieldCandidate> fields = _fields(_twoTextPage());
    final List<String> ids = <String>[
      for (final FormFieldCandidate field in fields) field.id,
    ];
    final List<DisplayRect> rects = <DisplayRect>[
      for (final FormFieldCandidate field in fields) field.rect,
    ];
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Name', _leftOf(fields[0].rect, 'Name')),
      _label('Hinweis', DisplayRect(x: 50, y: 600, width: 90, height: 12)),
      _label('Fussnote', DisplayRect(x: 400, y: 700, width: 80, height: 12)),
    ]);
    expect(result.fields, hasLength(fields.length));
    expect(<String>[
      for (final FieldAssignment field in result.fields) field.id,
    ], ids);
    expect(<DisplayRect>[
      for (final FieldAssignment field in result.fields) field.rect,
    ], rects);
  });

  test('a fused checkbox glyph does not corrupt the option label', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    expect(fields, hasLength(1));
    final DisplayRect field = fields.single.rect;
    const Map<String, String> cases = <String, String>{
      'O ja': 'ja',
      'Oja': 'ja',
      'Onein': 'nein',
      '|nein': 'nein',
    };
    for (final MapEntry<String, String> entry in cases.entries) {
      final FieldTypingResult result = _assign(fields, <LabelObservation>[
        _label(entry.key, _rightOf(field, entry.key)),
      ]);
      expect(result.fields.single.labelText, entry.value, reason: entry.key);
      expect(result.fields.single.proposedType, 'checkbox');
    }
  });

  test('an acronym label keeps its first letter and number cue', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    const List<String> acronyms = <String>[
      'IBAN-Nummer',
      'ID-Nummer',
      'USt-IdNr.',
      'DIN-Norm',
    ];
    for (final String acronym in acronyms) {
      final FieldTypingResult result = _assign(fields, <LabelObservation>[
        _label(acronym, _leftOf(field, acronym)),
      ]);
      expect(result.fields.single.labelText, acronym, reason: acronym);
    }
    final FieldTypingResult iban = _assign(fields, <LabelObservation>[
      _label('IBAN-Nummer', _leftOf(field, 'IBAN-Nummer')),
    ]);
    expect(iban.fields.single.proposedType, 'number');
  });

  test('an unknown lowercase fusion is owned but never guessed', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    final DisplayRect field = fields.single.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Oneja', _rightOf(field, 'Oneja')),
    ]);
    expect(result.fields.single.labelText, 'Oneja');
    expect(result.fields.single.proposedType, 'checkbox');
  });

  test('assignment is deterministic and the observations are untouched', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final DisplayRect field = fields.single.rect;
    final List<LabelObservation> observations = <LabelObservation>[
      _label('Vorname', _leftOf(field, 'Vorname')),
      _label('Name', _aboveOf(field, 'Name')),
      _label('Betrag', _aboveOf(field, 'Betrag')),
    ];
    final List<DisplayRect> rectsBefore = <DisplayRect>[
      for (final LabelObservation observation in observations) observation.rect,
    ];
    List<Object?> projection(FieldTypingResult result) => <Object?>[
      for (final FieldAssignment assignment in result.fields)
        <Object?>[
          assignment.id,
          assignment.pageIndex,
          assignment.proposedType,
          assignment.labelText,
          assignment.labelPosition?.name,
          assignment.ambiguousLabel,
          assignment.assignmentConfidence,
          assignment.addedCues,
        ],
    ];

    final List<Object?> first = projection(_assign(fields, observations));
    expect(projection(_assign(fields, observations)), first);
    expect(projection(_assign(fields, observations.reversed.toList())), first);
    expect(<DisplayRect>[
      for (final LabelObservation observation in observations) observation.rect,
    ], rectsBefore);
    final FieldTypingResult result = _assign(fields, observations);
    expect(
      () => result.fields.add(result.fields.first),
      throwsUnsupportedError,
    );
  });
}
