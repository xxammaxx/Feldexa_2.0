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

SyntheticFormPage _twoTextPage() => _page()
  ..fillRectPt(100, 160, 120, 20, _white)
  ..fillRectPt(260, 160, 120, 20, _white);

SyntheticFormPage _checkboxRowPage() => _page()
  ..fillRectPt(100, 220, 10, 10, _white)
  ..fillRectPt(220, 220, 10, 10, _white)
  ..fillRectPt(340, 220, 10, 10, _white);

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

  test('an above label in the field column is owned', () {
    final List<FormFieldCandidate> fields = _fields(_textPage());
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Unterschrift', _aboveOf(fields.single.rect, 'Unterschrift')),
    ]);
    expect(result.fields.single.labelText, 'Unterschrift');
    expect(result.fields.single.proposedType, 'signature');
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
}
