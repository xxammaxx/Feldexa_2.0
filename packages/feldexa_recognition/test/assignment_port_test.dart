// FEX-DE-ASSIGNMENT-PORT — deterministic caption blocks and guarded column
// headers ported from the measured global-assignment lab.
//
// The four RED cases pin the classes that moved most in the lab:
//  * page-2 household table: a stacked `Geburtsdatum,` / `Geburtsort` header
//    is one label unit, not a per-cell split;
//  * page-4 income table: a bullet legend block is one label unit above the
//    income rows;
//  * a wrapped caption with a parenthetical continuation is one label;
//  * one shared column header labels every aligned cell below it.
//
// The regression cases pin the guards that must not move: no duplicate
// ownership, no far header, an intervening label block ends a column, a
// credible same-row caption beats a short line above, aligned checkbox groups
// may share one group header, unlabelled fields stay visible, and the result
// is observation-order independent.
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

/// A three-row table column with the real page-2 birth-header geometry.
SyntheticFormPage _householdTablePage() => _page()
  ..fillRectPt(170.625, 104.0, 84.25, 14.75, _white)
  ..fillRectPt(170.625, 133.5, 84.25, 22.375, _white)
  ..fillRectPt(170.625, 163.0, 84.25, 22.375, _white);

/// The real page-2 birth block: the place cell sits above the date cell.
SyntheticFormPage _birthBlockPage() => _page()
  ..fillRectPt(170.625, 104.0, 84.25, 14.75, _white)
  ..fillRectPt(170.625, 119.5, 84.25, 22.375, _white);

/// Two aligned table cells far below a lone section heading.
SyntheticFormPage _farHeaderPage() => _page()
  ..fillRectPt(99.875, 349.875, 84, 20.25, _white)
  ..fillRectPt(99.875, 399.875, 84, 20.125, _white);

/// Three aligned cells far below a lone section heading.
SyntheticFormPage _farThreeRowPage() => _page()
  ..fillRectPt(99.875, 300, 84, 20, _white)
  ..fillRectPt(99.875, 350, 84, 20, _white)
  ..fillRectPt(99.875, 400, 84, 20, _white);

/// The reviewed far-header column plus one unrelated field in the vertical gap.
SyntheticFormPage _farTwoPlusFieldPage() => _page()
  ..fillRectPt(99.875, 349.875, 84, 20.25, _white)
  ..fillRectPt(99.875, 399.875, 84, 20.125, _white)
  ..fillRectPt(420, 200, 80, 20, _white);

/// Three income rows under a bullet legend block.
SyntheticFormPage _incomeTablePage() => _page()
  ..fillRectPt(295.85, 170.0, 84.125, 28.0, _white)
  ..fillRectPt(295.85, 200.0, 84.125, 28.0, _white)
  ..fillRectPt(295.85, 230.0, 84.125, 28.0, _white);

SyntheticFormPage _multiLineCaptionPage() =>
    _page()..fillRectPt(100, 220, 100, 20, _white);

SyntheticFormPage _sharedHeaderPage() => _page()
  ..fillRectPt(100, 150, 150, 20, _white)
  ..fillRectPt(100, 190, 150, 20, _white);

SyntheticFormPage _interveningHeaderPage() => _page()
  ..fillRectPt(100, 300, 84, 20, _white)
  ..fillRectPt(100, 380, 84, 20, _white)
  ..fillRectPt(100, 700, 84, 20, _white);

SyntheticFormPage _noDuplicatePage() => _page()
  ..fillRectPt(100, 300, 84, 20, _white)
  ..fillRectPt(100, 350, 84, 20, _white);

SyntheticFormPage _sameRowOptionPage() =>
    _page()..fillRectPt(200, 300, 120, 20, _white);

SyntheticFormPage _checkboxGroupPage() => _page()
  ..fillRectPt(100, 220, 10, 10, _white)
  ..fillRectPt(160, 220, 10, 10, _white);

void main() {
  test('page-2 household table: a stacked header is one label unit', () {
    final List<FormFieldCandidate> fields = _fields(_householdTablePage())
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(3));
    final DisplayRect first = fields.first.rect;
    final DisplayRect place = _rect(first.x, first.y - 6 - 8, 70, 8);
    final DisplayRect date = _rect(first.x, place.y - 1 - 8, 70, 8);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Geburtsdatum,', date),
      _label('Geburtsort', place),
    ]);
    for (final FieldAssignment assignment in result.fields) {
      expect(
        assignment.labelText,
        'Geburtsdatum, Geburtsort',
        reason: assignment.id,
      );
      expect(assignment.ambiguousLabel, isFalse, reason: assignment.id);
    }
    // Each cell types from its nearest unclaimed block line: the first row is
    // the neutral `Geburtsort`, the next takes `Geburtsdatum,`, and the third
    // has no line left (conservative neutral = text).
    expect(
      <String?>[
        for (final FieldAssignment assignment in result.fields)
          assignment.proposedType,
      ],
      <String?>['text', 'date', 'text'],
    );
  });

  test(
    'regression: the mixed birth block types each cell from its own line',
    () {
      final List<FormFieldCandidate> fields = _fields(_birthBlockPage())
        ..sort(
          (FormFieldCandidate a, FormFieldCandidate b) =>
              a.rect.y.compareTo(b.rect.y),
        );
      expect(fields, hasLength(2));
      final FieldTypingResult result = _assign(fields, <LabelObservation>[
        _label(
          'Geburtsdatum,',
          DisplayRect(x: 175.58, y: 67.667, width: 53.025, height: 7.437),
        ),
        _label(
          'Geburtsort',
          DisplayRect(x: 175.58, y: 76.807, width: 37.844, height: 7.437),
        ),
      ]);
      // The block is one owned/displayed label unit on both cells ...
      for (final FieldAssignment assignment in result.fields) {
        expect(
          assignment.labelText,
          'Geburtsdatum, Geburtsort',
          reason: assignment.id,
        );
        expect(assignment.ambiguousLabel, isFalse, reason: assignment.id);
      }
      // ... but the place cell is typed from its own nearest line, not from the
      // date keyword elsewhere in the block (P2-2).
      expect(result.fields[0].proposedType, 'text');
      expect(
        result.fields[0].addedCues,
        isNot(contains('keyword_geburtsdatum')),
      );
      expect(result.fields[1].proposedType, 'date');
      expect(result.fields[1].addedCues, contains('keyword_geburtsdatum'));
    },
  );

  test('regression: a header beyond the nearest-row cap claims no column', () {
    final List<FormFieldCandidate> far = _fields(_farHeaderPage())
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(far, hasLength(2));
    final FieldTypingResult rejected = _assign(far, <LabelObservation>[
      _label('Geburtsdatum', _rect(100, 100, 70, 8)),
    ]);
    // Nearest member gap 241.875 pt: a lone heading, not a column header.
    for (final FieldAssignment assignment in rejected.fields) {
      expect(assignment.labelText, isNull, reason: assignment.id);
    }

    // Control: the same header one row above the first cell (41.875 pt) still
    // shares the column, so the 64 pt cap does not break the normal table path.
    final FieldTypingResult shared = _assign(far, <LabelObservation>[
      _label('Geburtsdatum', _rect(100, 300, 70, 8)),
    ]);
    for (final FieldAssignment assignment in shared.fields) {
      expect(assignment.labelText, 'Geburtsdatum', reason: assignment.id);
      expect(assignment.proposedType, 'date', reason: assignment.id);
    }
  });

  test('regression: a far header cannot claim three aligned rows', () {
    final List<FormFieldCandidate> far = _fields(_farThreeRowPage())
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(far, hasLength(3));
    final FieldTypingResult rejected = _assign(far, <LabelObservation>[
      _label('Geburtsdatum', _rect(100, 100, 70, 8)),
    ]);
    // Nearest member gap 192 pt: a long table alone does not reach that far.
    for (final FieldAssignment assignment in rejected.fields) {
      expect(assignment.labelText, isNull, reason: assignment.id);
    }
  });

  test(
    'regression: an unrelated field in the gap does not rescue a far header',
    () {
      final List<FormFieldCandidate> far = _fields(_farTwoPlusFieldPage())
        ..sort(
          (FormFieldCandidate a, FormFieldCandidate b) =>
              a.rect.y.compareTo(b.rect.y),
        );
      expect(far, hasLength(3));
      final FieldTypingResult rejected = _assign(far, <LabelObservation>[
        _label('Geburtsdatum', _rect(100, 100, 70, 8)),
      ]);
      // The field at (420, 200) is in the vertical gap but in another column
      // band: it cannot corroborate the 241.875 pt header.
      for (final FieldAssignment assignment in rejected.fields) {
        expect(assignment.labelText, isNull, reason: assignment.id);
      }
    },
  );

  test('page-4 income table: a bullet legend block is one label unit', () {
    final List<FormFieldCandidate> fields = _fields(_incomeTablePage())
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(3));
    final DisplayRect first = fields.first.rect;
    final double left = first.x;
    final DisplayRect third = _rect(left, first.y - 10 - 8, 70, 8);
    final DisplayRect secondLine = _rect(left, third.y - 9, 70, 8);
    final DisplayRect firstLine = _rect(left, secondLine.y - 9, 70, 8);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('- Gehalt/Lohn', firstLine),
      _label('- Renten, Pensionen', secondLine),
      _label('- Arbeitslosengeld', third),
    ]);
    const String expected =
        '- Gehalt/Lohn - Renten, Pensionen - Arbeitslosengeld';
    for (final FieldAssignment assignment in result.fields) {
      expect(assignment.labelText, expected, reason: assignment.id);
    }
  });

  test('a parenthetical continuation is one caption', () {
    final List<FormFieldCandidate> fields = _fields(_multiLineCaptionPage());
    expect(fields, hasLength(1));
    final DisplayRect field = fields.single.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Anschrift', _rect(field.x, field.y - 18, 70, 8)),
      _label(
        '(Straße, Hausnr., PLZ, Ort)',
        _rect(field.x, field.y - 9, 140, 8),
      ),
    ]);
    expect(
      result.fields.single.labelText,
      'Anschrift (Straße, Hausnr., PLZ, Ort)',
    );
    expect(result.fields.single.proposedType, 'text');
  });

  test('a shared header labels every aligned cell with the full block', () {
    final List<FormFieldCandidate> fields = _fields(_sharedHeaderPage())
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(2));
    final DisplayRect first = fields.first.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Verhältnis zur', _rect(first.x, first.y - 35, 70, 8)),
      _label('antragstellen\u00ad', _rect(first.x, first.y - 26, 60, 8)),
      _label('den Person', _rect(first.x, first.y - 17, 50, 8)),
    ]);
    for (final FieldAssignment assignment in result.fields) {
      expect(
        assignment.labelText,
        'Verhältnis zur antragstellenden Person',
        reason: assignment.id,
      );
    }
  });

  test('regression: one ordinary label is never owned by two fields', () {
    final List<FormFieldCandidate> fields = _fields(_noDuplicatePage())
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(2));
    final DisplayRect first = fields.first.rect;
    // An ordinary sentence caption is not a column header (the heading-like
    // guard), so it may label exactly one of the two stacked fields.
    const String question =
        'Haben Sie in den letzten zwölf Monaten bereits Wohngeld beantragt?';
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label(question, _rect(first.x, first.y - 18, 200, 8)),
    ]);
    final int owners = result.fields
        .where((FieldAssignment field) => field.labelText == question)
        .length;
    expect(owners, 1);
  });

  test('regression: a far header and an intervening block end the column', () {
    final List<FormFieldCandidate> fields = _fields(_interveningHeaderPage())
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    expect(fields, hasLength(3));
    final DisplayRect first = fields.first.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Geburtsdatum', _rect(first.x, first.y - 30, 70, 10)),
      // A wide group heading between the header and the second cell: it is
      // not a field caption, but its block ends the column.
      _label('Persönliche Angaben', _rect(40, fields[1].rect.y - 20, 260, 10)),
    ]);
    expect(result.fields.first.labelText, 'Geburtsdatum');
    expect(result.fields[1].labelText, isNull);
    // More than the historical 300 pt reach: never a shared header.
    expect(result.fields[2].labelText, isNull);
  });

  test('regression: a short line above loses to a credible side caption', () {
    final List<FormFieldCandidate> fields = _fields(_sameRowOptionPage());
    expect(fields, hasLength(1));
    final DisplayRect field = fields.single.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('ja', _rect(field.x, field.y - 20, 20, 8)),
      _label('Betrag', _rect(field.x - 60, field.y + 5, 50, 8)),
    ]);
    expect(result.fields.single.labelText, 'Betrag');
    expect(result.fields.single.labelPosition, FieldLabelPosition.left);
  });

  test('regression: aligned checkboxes may share one group header', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxGroupPage())
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.x.compareTo(b.rect.x),
      );
    expect(fields, hasLength(2));
    final DisplayRect first = fields.first.rect;
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Geschlecht', _rect(first.x, first.y - 18, 80, 8)),
    ]);
    for (final FieldAssignment assignment in result.fields) {
      expect(assignment.labelText, 'Geschlecht', reason: assignment.id);
    }
  });

  test('regression: an unresolved field stays visible and unlabelled', () {
    final List<FormFieldCandidate> fields = _fields(_multiLineCaptionPage());
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      _label('Ganz weit weg', _rect(400, 600, 100, 10)),
    ]);
    expect(result.fields, hasLength(1));
    expect(result.fields.single.labelText, isNull);
    expect(result.untypedCount, 1);
  });

  test('regression: the port is observation-order independent', () {
    final List<FormFieldCandidate> fields = _fields(_householdTablePage())
      ..sort(
        (FormFieldCandidate a, FormFieldCandidate b) =>
            a.rect.y.compareTo(b.rect.y),
      );
    final DisplayRect first = fields.first.rect;
    final List<LabelObservation> observations = <LabelObservation>[
      _label('Geburtsdatum,', _rect(first.x, first.y - 22, 70, 8)),
      _label('Geburtsort', _rect(first.x, first.y - 13, 70, 8)),
    ];
    final List<FieldAssignment> forward = _assign(fields, observations).fields;
    final List<FieldAssignment> reverse = _assign(
      fields,
      observations.reversed.toList(),
    ).fields;
    for (int index = 0; index < forward.length; index++) {
      expect(reverse[index].labelText, forward[index].labelText);
      expect(reverse[index].labelPosition, forward[index].labelPosition);
      expect(reverse[index].proposedType, forward[index].proposedType);
    }
  });
}
