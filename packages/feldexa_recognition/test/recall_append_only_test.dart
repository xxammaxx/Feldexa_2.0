// Append-only typing and caption rules of the post-OCR recall reconstruction.
@TestOn('vm')
library;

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

LabelObservation _label(String text, DisplayRect rect) =>
    LabelObservation(text: text, rect: rect, ocrConfidence: 0.95);

FormFieldCandidate _reconstructed({
  required String id,
  required DisplayRect rect,
  String? captionText,
  String captionRole = 'header',
  String surface = 'table_cell',
  double bandLineRatio = 2,
}) {
  final DisplayRect normalized = DisplayRect(
    x: rect.x / _pageWidthPt,
    y: rect.y / _pageHeightPt,
    width: rect.width / _pageWidthPt,
    height: rect.height / _pageHeightPt,
  );
  return FormFieldCandidate.reconstructed(
    id: id,
    pageIndex: 0,
    rect: rect,
    normalizedRect: normalized,
    surface: surface == 'multiline'
        ? FieldSurface.reconstructedMultiline
        : FieldSurface.reconstructedTableCell,
    reconstruction: ReconstructionCandidateEvidence(
      source: 'post-ocr-reconstruction',
      surface: surface,
      cellRect: rect,
      cellHeightPt: rect.height,
      bandHeightPt: rect.height,
      blankRatio: 0.8,
      bandInkFraction: 0,
      captionBlockId: captionText == null ? null : 'ocr_0_1',
      captionText: captionText,
      captionRole: captionRole,
      bandLineRatio: bandLineRatio,
      accepted: true,
      gateReason: captionRole,
    ),
  );
}

FieldTypingResult _assign(
  List<FormFieldCandidate> candidates,
  List<LabelObservation> observations, {
  int? frozenPrefix,
}) {
  return FieldTyping.assign(
    candidates: candidates,
    pageIndex: 0,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    observations: observations,
    frozenPrefix: frozenPrefix,
  );
}

void main() {
  test(
    'typing the original prefix first freezes every original assignment',
    () {
      final List<FormFieldCandidate> original = _fields(
        _page()..fillRectPt(100, 100, 200, 20, _white),
      );
      expect(original, hasLength(1));
      final DisplayRect field = original.single.rect;
      final List<LabelObservation> observations = <LabelObservation>[
        _label(
          'Betrag',
          DisplayRect(x: field.x + 20, y: field.y - 18, width: 120, height: 10),
        ),
      ];
      final FormFieldCandidate appended = _reconstructed(
        id: 'r_p0_0001',
        rect: DisplayRect(
          x: field.x,
          y: field.y - 12,
          width: field.width,
          height: 10,
        ),
        captionText: 'Betrag',
      );
      final FieldTypingResult originalOnly = _assign(original, observations);
      final FieldTypingResult amended = _assign(
        <FormFieldCandidate>[...original, appended],
        observations,
        frozenPrefix: original.length,
      );
      expect(amended.fields, hasLength(2));
      for (int index = 0; index < original.length; index++) {
        expect(
          amended.fields[index].labelText,
          originalOnly.fields[index].labelText,
        );
        expect(
          amended.fields[index].proposedType,
          originalOnly.fields[index].proposedType,
        );
      }
    },
  );

  test('a reconstructed field uses its local caption and its type cue', () {
    final FormFieldCandidate dated = _reconstructed(
      id: 'r_p0_0001',
      rect: DisplayRect(x: 450, y: 54.7, width: 95.4, height: 15.8),
      captionText: 'Wann? (Sterbedatum)',
    );
    final FieldAssignment dateAssignment = _assign(<FormFieldCandidate>[
      dated,
    ], const <LabelObservation>[]).fields.single;
    expect(dateAssignment.labelText, 'Wann? (Sterbedatum)');
    expect(dateAssignment.proposedType, 'date');

    final FormFieldCandidate amount = _reconstructed(
      id: 'r_p0_0002',
      rect: DisplayRect(x: 366.1, y: 77.8, width: 179.3, height: 15.8),
      captionText: 'Zukünftiges monatliches Einkommen in Euro',
    );
    final FieldAssignment amountAssignment = _assign(<FormFieldCandidate>[
      amount,
    ], const <LabelObservation>[]).fields.single;
    expect(
      amountAssignment.labelText,
      'Zukünftiges monatliches Einkommen in Euro',
    );
    expect(amountAssignment.proposedType, 'number');
  });

  test('a unit block never becomes an appended field caption', () {
    final FormFieldCandidate unit = _reconstructed(
      id: 'r_p0_0001',
      rect: DisplayRect(x: 469.4, y: 666.7, width: 74.2, height: 11.5),
      captionText: 'Euro',
      captionRole: 'unit',
    );
    final FieldTypingResult typing = _assign(<FormFieldCandidate>[
      unit,
    ], const <LabelObservation>[]);
    expect(typing.fields.single.labelText, isNull);
    expect(
      FieldAssembly.assemble(
        pageIndex: 0,
        candidates: <FormFieldCandidate>[unit],
        typing: typing,
        ocrUsed: true,
        pageContrastLow: false,
      ),
      isEmpty,
    );
  });

  test('an unlabelled appended band is suppressed, an original is not', () {
    final List<FormFieldCandidate> original = _fields(
      _page()..fillRectPt(100, 100, 200, 20, _white),
    );
    final FormFieldCandidate unlabelled = _reconstructed(
      id: 'r_p0_0001',
      rect: DisplayRect(x: 100, y: 150, width: 200, height: 20),
      captionText: null,
      captionRole: 'none',
    );
    final List<FormFieldCandidate> candidates = <FormFieldCandidate>[
      ...original,
      unlabelled,
    ];
    final FieldTypingResult typing = _assign(
      candidates,
      const <LabelObservation>[],
      frozenPrefix: original.length,
    );
    final List<Map<String, Object?>> suggestions = FieldAssembly.assemble(
      pageIndex: 0,
      candidates: candidates,
      typing: typing,
      ocrUsed: true,
      pageContrastLow: false,
    );
    expect(suggestions, hasLength(1));
    expect(suggestions.single['labelText'], isNull);
  });

  test(
    'an untrusted reconstructed band cannot borrow an unrelated global caption',
    () {
      // A lone unit annotation (`Euro`) is a trustworthy reconstruction band
      // but not a field caption. The global ownership pass would happily label
      // it with the nearby instruction; the no-caption rule must suppress it.
      final FormFieldCandidate unit = _reconstructed(
        id: 'r_p0_0001',
        rect: DisplayRect(x: 150, y: 150, width: 200, height: 18),
        captionText: 'Euro',
        captionRole: 'unit',
      );
      final List<LabelObservation> observations = <LabelObservation>[
        _label(
          'Zukünftiges monatliches Einkommen in Euro',
          DisplayRect(x: 150, y: 130, width: 200, height: 12),
        ),
      ];
      final FieldTypingResult typing = _assign(<FormFieldCandidate>[
        unit,
      ], observations);
      expect(typing.fields.single.labelText, isNull);
      expect(typing.fields.single.proposedType, isNull);
      expect(
        FieldAssembly.assemble(
          pageIndex: 0,
          candidates: <FormFieldCandidate>[unit],
          typing: typing,
          ocrUsed: true,
          pageContrastLow: false,
        ),
        isEmpty,
      );
    },
  );

  test(
    'a tall single-line table cell stays text, a true multiline is multiline',
    () {
      // A household name cell is tall but has a single-line table_cell surface.
      final FormFieldCandidate household = _reconstructed(
        id: 'r_p0_0001',
        rect: DisplayRect(x: 59.4, y: 268.5, width: 93.6, height: 36.4),
        captionText: 'Haushaltsmitglied (Name, Vorname)',
        surface: 'table_cell',
      );
      final FieldAssignment householdAssignment = _assign(<FormFieldCandidate>[
        household,
      ], const <LabelObservation>[]).fields.single;
      expect(householdAssignment.proposedType, 'text');

      final FormFieldCandidate address = _reconstructed(
        id: 'r_p0_0002',
        rect: DisplayRect(x: 59.4, y: 129.0, width: 243.0, height: 96.8),
        captionText: 'Anschrift der Wohngeldbehörde',
        surface: 'multiline',
      );
      final FieldAssignment addressAssignment = _assign(<FormFieldCandidate>[
        address,
      ], const <LabelObservation>[]).fields.single;
      expect(addressAssignment.proposedType, 'multiline');
    },
  );

  test('the caption question word decides date, text and amount types', () {
    String typeOf(String caption) {
      final FormFieldCandidate candidate = _reconstructed(
        id: 'r_p0_0001',
        rect: DisplayRect(x: 59.4, y: 340.0, width: 200.0, height: 16.0),
        captionText: caption,
      );
      return _assign(<FormFieldCandidate>[
        candidate,
      ], const <LabelObservation>[]).fields.single.proposedType!;
    }

    expect(typeOf('Wenn ja, wann? (voraussichtlich)'), 'date');
    expect(typeOf('Wenn ja, wer? (Name, Vorname, Geburtsdatum)'), 'text');
    expect(typeOf('Ort, Datum'), 'date');
    expect(typeOf('Ab wann?'), 'date');
    expect(
      typeOf(
        'Wie hoch ist das monatliche Entgelt, das Sie für die '
        'Untervermietung oder das Mitbewohnen erhalten?',
      ),
      'number',
    );
    expect(typeOf('In welcher Höhe? (Angabe in Euro)'), 'number');
  });

  test('a signature noun wins over a date noun on a reconstructed band', () {
    FieldAssignment assign(String caption, {String surface = 'table_cell'}) {
      final FormFieldCandidate candidate = _reconstructed(
        id: 'r_p0_0001',
        rect: DisplayRect(x: 59.4, y: 340.0, width: 200.0, height: 16.0),
        captionText: caption,
        surface: surface,
      );
      return _assign(<FormFieldCandidate>[
        candidate,
      ], const <LabelObservation>[]).fields.single;
    }

    for (final String caption in <String>[
      'Datum, Unterschrift/Namensangabe durch die auszubildende Person',
      'Datum, UnterschriftUNamensangabe durch die auszubildende Person',
      'Datum, UnterschrifUNamensangabe durch die erklärende Person',
      'Datum, Unterschrift(en) und Namensangabe',
      'Datum, unterschrieben von der antragstellenden Person',
      'Namensangabe',
    ]) {
      expect(assign(caption).proposedType, 'text', reason: caption);
    }
    // A genuine date caption without a signature noun stays a date.
    expect(assign('Ort, Datum').proposedType, 'date');
    expect(assign('Datum').proposedType, 'date');
    expect(assign('Seit wann?').proposedType, 'date');
  });

  test('the generic signature slash join is repaired in the label only', () {
    final FormFieldCandidate candidate = _reconstructed(
      id: 'r_p0_0001',
      rect: DisplayRect(x: 59.4, y: 340.0, width: 200.0, height: 16.0),
      captionText:
          'Datum, UnterschriftUNamensangabe durch die auszubildende Person',
    );
    final FieldAssignment assignment = _assign(<FormFieldCandidate>[
      candidate,
    ], const <LabelObservation>[]).fields.single;
    expect(
      assignment.labelText,
      'Datum, Unterschrift/Namensangabe durch die auszubildende Person',
    );
    expect(candidate.reconstruction!.captionText, contains('UNamensangabe'));

    final FormFieldCandidate representative = _reconstructed(
      id: 'r_p0_0002',
      rect: DisplayRect(x: 59.4, y: 360.0, width: 200.0, height: 16.0),
      captionText:
          'Datum, Unterschrift/Namensangabe des gesetzlichen '
          'VertreterinNertreters',
    );
    expect(
      _assign(<FormFieldCandidate>[
        representative,
      ], const <LabelObservation>[]).fields.single.labelText,
      'Datum, Unterschrift/Namensangabe des gesetzlichen '
      'Vertreterin/Vertreters',
    );

    // An unrelated compound with the same letter pattern stays unchanged.
    final FormFieldCandidate unrelated = _reconstructed(
      id: 'r_p0_0003',
      rect: DisplayRect(x: 59.4, y: 380.0, width: 200.0, height: 16.0),
      captionText: 'GebäudeNertreters',
    );
    expect(
      _assign(<FormFieldCandidate>[
        unrelated,
      ], const <LabelObservation>[]).fields.single.labelText,
      'GebäudeNertreters',
    );
  });

  test('a wide tall header band is multiline, a narrow one stays text', () {
    FieldAssignment typed({required double width, required double ratio}) {
      final FormFieldCandidate candidate = _reconstructed(
        id: 'r_p0_0001',
        rect: DisplayRect(x: 100.0, y: 200.0, width: width, height: 24.0),
        captionText: 'Förderungsnummer (falls vorhanden)',
        captionRole: 'header',
        bandLineRatio: ratio,
      );
      return _assign(<FormFieldCandidate>[
        candidate,
      ], const <LabelObservation>[]).fields.single;
    }

    // 0.4 of the 595.28 pt page is 238.1 pt.
    expect(typed(width: 275.0, ratio: 4.3).proposedType, 'multiline');
    expect(typed(width: 120.0, ratio: 4.3).proposedType, 'text');
    expect(typed(width: 275.0, ratio: 2.0).proposedType, 'text');
    // Signature captions keep the signature gate even in a wide tall band.
    final FormFieldCandidate signature = _reconstructed(
      id: 'r_p0_0002',
      rect: DisplayRect(x: 100.0, y: 250.0, width: 275.0, height: 24.0),
      captionText: 'Datum, Unterschrift/Namensangabe durch die Person',
      captionRole: 'header',
      bandLineRatio: 4.3,
    );
    expect(
      _assign(<FormFieldCandidate>[
        signature,
      ], const <LabelObservation>[]).fields.single.proposedType,
      'text',
    );
  });
}
