// FEX-DE-04 norm-based label assignment tests.
//
// Each test builds a real synthetic raster and runs the production
// FormFieldMaskBuilder -> FormFieldDetector -> FieldTyping.assign path. The
// cases pin the generic norms added by this slice:
//  * a caption contains a letter (a bare section number/glyph is not a label);
//  * the writable option zone ends at the next printed square *or* the next
//    detected field on the row;
//  * a checkbox option word cannot cross a column boundary as a left caption;
//  * a right label whose centre lies beyond the next writable area belongs to
//    that area;
//  * Unicode spaces separate fused option words;
//  * a checkbox glyph fused to an option noun is field ink;
//  * a wide group heading is not an individual field caption.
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

SyntheticFormPage _checkboxPairPage() => _page()
  ..fillRectPt(100, 220, 10, 10, _white)
  ..fillRectPt(150, 220, 10, 10, _white);

SyntheticFormPage _textFieldPage() =>
    _page()..fillRectPt(100, 220, 120, 20, _white);

SyntheticFormPage _checkboxThenTextFieldPage() => _page()
  ..fillRectPt(100, 220, 10, 10, _white)
  ..fillRectPt(150, 220, 120, 20, _white);

SyntheticFormPage _twoTextFieldsPage() => _page()
  ..fillRectPt(100, 220, 120, 20, _white)
  ..fillRectPt(300, 220, 120, 20, _white);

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

DisplayRect _aboveOf(DisplayRect field, String text, {double gapPt = 18}) {
  return DisplayRect(
    x: field.x,
    y: field.y - gapPt,
    width: math.max(20, text.length * 4.0),
    height: 8,
  );
}

DisplayRect _fusedRowLine(
  DisplayRect field,
  String text, {
  double width = 100,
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

void main() {
  test('a no-break space separates fused checkbox options', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('ja\u00A0nein', _fusedRowLine(fields.first.rect, 'ja\u00A0nein')),
    ]);
    expect(
      result.fields.map((FieldAssignment a) => a.labelText).toList(),
      <String>['ja', 'nein'],
    );
    for (final FieldAssignment field in result.fields) {
      expect(field.labelPosition, FieldLabelPosition.right, reason: field.id);
    }
  });

  test('a clean multi-option line is clipped to its own option', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
    expect(fields, hasLength(2));
    final DisplayRect first = fields.first.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      // ML Kit returned one clean line for two printed options, starting
      // right of the first square. The first option's word is inside its
      // zone; the second option's word is beyond the next square.
      _label(
        'ledig verheiratet',
        DisplayRect(x: first.x + first.width, y: first.y, width: 82, height: 8),
      ),
    ]);
    expect(result.fields.first.labelText, 'ledig');
    expect(result.fields.first.labelPosition, FieldLabelPosition.right);
  });

  test('the last option zone ends at the next detected field', () {
    final List<FormFieldCandidate> candidates = _fields(
      _checkboxThenTextFieldPage(),
    );
    final FieldTypingResult result = _assign(candidates, <LabelObservation>[
      _label(
        'Auszubildende/r Derzeit',
        _fusedRowLine(
          candidates.first.rect,
          'Auszubildende/r Derzeit',
          width: 90,
        ),
      ),
    ]);
    final FieldAssignment checkbox = result.fields.first;
    // The next field at x=150 is the next writable area; the words printed
    // after it name that cell and never join this option.
    expect(checkbox.labelText, 'Auszubildende/r');
    expect(checkbox.labelPosition, FieldLabelPosition.right);
  });

  test('an option word does not cross a column boundary as a left label', () {
    final List<FormFieldCandidate> candidates = _fields(
      _checkboxThenTextFieldPage(),
    );
    expect(candidates, hasLength(2));
    candidates.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.x.compareTo(b.rect.x),
    );
    final DisplayRect checkbox = candidates.first.rect;
    final DisplayRect textField = candidates.last.rect;
    final FieldTypingResult result = _assign(candidates, <LabelObservation>[
      // A word printed between the square and the text field is the square's
      // option, not the text field's left caption.
      _label(
        'divers',
        DisplayRect(
          x: checkbox.x + checkbox.width + 4,
          y: checkbox.y,
          width: 22,
          height: 8,
        ),
      ),
    ]);
    final FieldAssignment textAssignment = result.fields.last;
    expect(textAssignment.rect.x, textField.x);
    expect(textAssignment.labelText, isNull);
  });

  test('a right label centred beyond the next square is the next option', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
    expect(fields, hasLength(2));
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.x.compareTo(b.rect.x),
    );
    final DisplayRect first = fields.first.rect;
    final DisplayRect second = fields.last.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Art', _aboveOf(first, 'Art')),
      // The next option's OCR line starts a few points before the square.
      // Its centre is at/after the square and belongs to that option.
      _label(
        'ja',
        DisplayRect(
          x: second.x - 5,
          y: first.y + (first.height - 8) / 2,
          width: 10,
          height: 8,
        ),
      ),
    ]);
    expect(result.fields.first.labelText, 'Art');
    expect(result.fields.first.labelPosition, FieldLabelPosition.above);
  });

  test('a bare section number is not a field caption', () {
    final List<FormFieldCandidate> fields = _fields(_textFieldPage());
    expect(fields, hasLength(1));
    final DisplayRect field = fields.single.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('11', _aboveOf(field, '11', gapPt: 12)),
      _label(
        'Haben Sie weitere Einkünfte?',
        _aboveOf(field, 'Haben Sie weitere Einkünfte?', gapPt: 30),
      ),
    ]);
    final FieldAssignment assignment = result.fields.single;
    expect(assignment.labelText, 'Haben Sie weitere Einkünfte?');
    expect(assignment.labelPosition, FieldLabelPosition.above);
  });

  test('a numeric-only line alone leaves the field unlabelled', () {
    final List<FormFieldCandidate> fields = _fields(_textFieldPage());
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('21', _aboveOf(fields.single.rect, '21')),
    ]);
    expect(result.fields.single.labelText, isNull);
    expect(result.fields.single.proposedType, isNull);
  });

  test('a fused uppercase option glyph is field ink', () {
    // A single checkbox makes the detector inventory a checkbox-only page.
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 220, 10, 10, _white);
    final List<FormFieldCandidate> checkboxes = _fields(page);
    expect(checkboxes, hasLength(1));
    final DisplayRect square = checkboxes.single.rect;
    final FieldTypingResult result = _assign(checkboxes, <LabelObservation>[
      _label(
        'OImmobilien, Grundbesitz (auch im Ausland)',
        _fusedRowLine(
          square,
          'OImmobilien, Grundbesitz (auch im Ausland)',
          width: 140,
        ),
      ),
    ]);
    expect(
      result.fields.single.labelText,
      'Immobilien, Grundbesitz (auch im Ausland)',
    );
    expect(result.fields.single.labelPosition, FieldLabelPosition.right);
  });

  test('a protected option word keeps its first character', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 220, 10, 10, _white);
    final List<FormFieldCandidate> checkboxes = _fields(page);
    final DisplayRect square = checkboxes.single.rect;
    final FieldTypingResult result = _assign(checkboxes, <LabelObservation>[
      _label('Ort', _fusedRowLine(square, 'Ort', width: 20)),
    ]);
    expect(result.fields.single.labelText, 'Ort');
  });

  test('a wide group heading is not an individual field label', () {
    final List<FormFieldCandidate> fields = _fields(_twoTextFieldsPage());
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        'Weitere Haushaltsmitglieder',
        DisplayRect(x: 50, y: 190, width: 400, height: 10),
      ),
    ]);
    for (final FieldAssignment assignment in result.fields) {
      expect(assignment.labelText, isNull, reason: assignment.id);
    }
  });

  test('clean clipped options keep a glyph first letter', () {
    for (final String word in <String>[
      'Immobilien',
      'Divers',
      'Unter',
      'Ohne',
      'Nichteheliche',
    ]) {
      final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
      expect(fields, hasLength(2));
      final DisplayRect first = fields.first.rect;
      final FieldTypingResult result = _assign(fields, <LabelObservation>[
        _label(
          '$word ja',
          DisplayRect(
            x: first.x + first.width,
            y: first.y,
            width: 82,
            height: 8,
          ),
        ),
      ]);
      expect(result.fields.first.labelText, word, reason: word);
    }
  });

  test('a checkbox keeps its option over a same-row text field', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 220, 10, 10, _white)
      ..fillRectPt(150, 220, 10, 10, _white)
      ..fillRectPt(300, 220, 120, 20, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.x.compareTo(b.rect.x),
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        'ja nein',
        DisplayRect(
          x: fields.first.rect.x - 2,
          y: fields.first.rect.y,
          width: 80,
          height: 8,
        ),
      ),
    ]);
    expect(result.fields[1].labelText, 'nein');
    expect(result.fields[1].labelPosition, FieldLabelPosition.right);
  });

  test('a multiline writing block shares its checkbox option caption', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 220, 10, 10, _white)
      ..fillRectPt(350, 210, 120, 40, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.x.compareTo(b.rect.x),
    );
    const String caption =
        'für einen anderen Wohnraum (bitte Anschrift angeben)';
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(caption, DisplayRect(x: 112, y: 222, width: 230, height: 8)),
    ]);
    expect(result.fields[0].labelText, caption);
    expect(result.fields[1].labelText, caption);
  });

  test('a wide heading over a narrow isolated field is not a caption', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 220, 8, 23, _white)
      ..fillRectPt(100, 300, 200, 20, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.y.compareTo(b.rect.y),
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        '19 Angaben für Freibeträge für Sie und weitere Haushaltsmitglieder',
        DisplayRect(x: 50, y: 180, width: 400, height: 10),
      ),
    ]);
    expect(result.fields.first.labelText, isNull);
  });

  test('a lower-row occupation cell keeps its shared column header', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(462, 180, 84, 37, _white)
      ..fillRectPt(462, 230, 84, 37, _white)
      ..fillRectPt(261, 180, 5, 5, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.y.compareTo(b.rect.y),
    );
    final List<FormFieldCandidate> values = fields
        .where((FormFieldCandidate f) => f.rect.x > 400)
        .toList();
    expect(values, hasLength(2));
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        'Derzeit ausgeübte',
        DisplayRect(x: 472, y: 68, width: 65, height: 8),
      ),
      _label(
        'weiblich männlich',
        DisplayRect(x: 269, y: 180, width: 56, height: 8),
      ),
    ]);
    for (final FormFieldCandidate value in values) {
      final FieldAssignment assignment = result.fields.firstWhere(
        (FieldAssignment a) =>
            a.rect.x == value.rect.x && a.rect.y == value.rect.y,
      );
      expect(assignment.labelText, 'Derzeit ausgeübte', reason: assignment.id);
    }
  });

  test('a unit annotation never owns a column cell', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 220, 84, 28, _white)
      ..fillRectPt(100, 280, 84, 28, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.y.compareTo(b.rect.y),
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        'Höhe der (Brutto-)',
        DisplayRect(x: 100, y: 120, width: 84, height: 8),
      ),
      _label('- in Euro -', DisplayRect(x: 110, y: 200, width: 60, height: 8)),
    ]);
    for (final FieldAssignment assignment in result.fields) {
      expect(assignment.labelText, 'Höhe der (Brutto-)', reason: assignment.id);
    }
  });

  test('a fused option line keeps both checkbox labels over below texts', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 220, 10, 10, _white)
      ..fillRectPt(150, 220, 10, 10, _white)
      ..fillRectPt(120, 260, 120, 30, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.x.compareTo(b.rect.x),
    );
    final List<FormFieldCandidate> checkboxes = fields
        .where((FormFieldCandidate f) => f.kind == FormFieldKind.checkbox)
        .toList();
    expect(checkboxes, hasLength(2));
    checkboxes.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.x.compareTo(b.rect.x),
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        'ja nein',
        DisplayRect(
          x: checkboxes.first.rect.x - 2,
          y: checkboxes.first.rect.y,
          width: 100,
          height: 8,
        ),
      ),
    ]);
    for (final FormFieldCandidate checkbox in checkboxes) {
      final FieldAssignment assignment = result.fields.firstWhere(
        (FieldAssignment a) => a.id == checkbox.id,
      );
      expect(
        assignment.labelText,
        checkbox == checkboxes.first ? 'ja' : 'nein',
        reason: assignment.id,
      );
    }
  });

  test('a wrapped fragment does not block the shared header', () {
    final SyntheticFormPage page = _page()
      ..fillRectPt(100, 220, 84, 28, _white)
      ..fillRectPt(100, 280, 84, 28, _white);
    final List<FormFieldCandidate> fields = _fields(page);
    fields.sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.y.compareTo(b.rect.y),
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(
        'Höhe der (Brutto-)',
        DisplayRect(x: 100, y: 120, width: 84, height: 8),
      ),
      _label(
        'dertem Blatt)',
        DisplayRect(x: 110, y: 200, width: 60, height: 8),
      ),
    ]);
    for (final FieldAssignment assignment in result.fields) {
      expect(assignment.labelText, 'Höhe der (Brutto-)', reason: assignment.id);
    }
  });

  test('the norm assignment is observation-order independent', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
    expect(fields, hasLength(2));
    final List<LabelObservation> observations = <LabelObservation>[
      _label('ja\u00A0nein', _fusedRowLine(fields.first.rect, 'ja\u00A0nein')),
      _label('Art', _aboveOf(fields.first.rect, 'Art')),
    ];
    final List<FieldAssignment> forward = _assign(fields, observations).fields;
    final List<FieldAssignment> reverse = _assign(
      fields,
      observations.reversed.toList(),
    ).fields;
    for (int index = 0; index < forward.length; index++) {
      expect(reverse[index].id, forward[index].id);
      expect(reverse[index].labelText, forward[index].labelText);
      expect(reverse[index].labelPosition, forward[index].labelPosition);
      expect(reverse[index].proposedType, forward[index].proposedType);
    }
  });
}
