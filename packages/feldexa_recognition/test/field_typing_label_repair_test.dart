// Multiline label repair RED/GREEN tests over synthetic OCR caption blocks.
//
// The pass replaces an already-owned multiline label from a local above
// caption, a column header, a unit annotation or an observed inline caption.
// It never creates a label and never promotes a list item, value, prose
// sentence, group heading or unit as a semantic caption.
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

/// The repair gate under test. The RED run sets it to false with
/// `--dart-define=FELDEXA_LABEL_REPAIR_TEST=false`; the default GREEN run
/// enables the pass exactly as the T403 parity build does.
const bool _repairEnabled = bool.fromEnvironment(
  'FELDEXA_LABEL_REPAIR_TEST',
  defaultValue: true,
);

FormFieldCandidate _field(
  String id,
  double x,
  double y,
  double width,
  double height, {
  FormFieldKind kind = FormFieldKind.text,
}) {
  return FormFieldCandidate.synthetic(
    id: id,
    pageIndex: 0,
    rect: DisplayRect(x: x, y: y, width: width, height: height),
    kind: kind,
  );
}

LabelObservation _observation(
  String text,
  double x,
  double y,
  double width,
  double height, {
  double confidence = 1,
}) {
  return LabelObservation(
    text: text,
    rect: DisplayRect(x: x, y: y, width: width, height: height),
    ocrConfidence: confidence,
  );
}

FieldTypingResult _assign(
  FormFieldCandidate field,
  List<LabelObservation> observations,
) {
  return FieldTyping.assign(
    candidates: <FormFieldCandidate>[field],
    pageIndex: 0,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    observations: observations,
    config: FieldTypingConfig(labelRepairEnabled: _repairEnabled),
  );
}

FieldTypingResult _assignMany(
  List<FormFieldCandidate> fields,
  List<LabelObservation> observations,
) {
  return FieldTyping.assign(
    candidates: fields,
    pageIndex: 0,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    observations: observations,
    config: FieldTypingConfig(labelRepairEnabled: _repairEnabled),
  );
}

FieldAssignment _only(FieldTypingResult result) => result.fields.single;

void main() {
  test('production config keeps the repair off by default', () {
    expect(FieldTypingConfig.production.labelRepairEnabled, isFalse);
    expect(
      const FieldTypingConfig(labelRepairEnabled: true).labelRepairEnabled,
      isTrue,
    );
  });

  test('test_local_above_caption_replaces_side_row_label', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 100, 200, 80, 30), <LabelObservation>[
        _observation('nein', 40, 205, 20, 8),
        _observation('Derzeit ausgeuebte Taetigkeit', 100, 193, 100, 8),
      ]),
    );
    expect(field.labelText, 'Derzeit ausgeuebte Taetigkeit');
    expect(field.labelRepairReason, 'local_above_caption');
    expect(field.rawLabelText, 'nein');
  });

  test('test_short_above_caption_beats_far_column_header', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 100, 200, 80, 30), <LabelObservation>[
        _observation('nein', 40, 205, 20, 8),
        _observation('Kurzer Hinweis', 100, 193, 80, 8),
        _observation('Name, Vorname, ggf. Geburtsname', 100, 60, 120, 20),
      ]),
    );
    expect(field.labelText, 'Kurzer Hinweis');
    expect(field.labelRepairReason, 'local_above_caption');
  });

  test('test_inline_caption_wins_for_tall_field_over_section_heading', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 100, 500, 200, 60), <LabelObservation>[
        _observation(
          'Aenderungen oder Ergaenzungen unter Nummer(n)',
          100,
          465,
          180,
          8,
        ),
        _observation('Ort, Datum', 100, 505, 60, 8),
      ]),
    );
    expect(field.labelText, 'Ort, Datum');
    expect(field.labelRepairReason, 'inline_caption');
  });

  test('test_column_header_above_replaces_below_row_heading', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 100, 200, 100, 40), <LabelObservation>[
        _observation(
          'Wird sich die Zahl auf Dauer erhoehen oder verringern?',
          60,
          280,
          300,
          8,
        ),
        _observation('Name, Vorname, ggf. Geburtsname', 100, 60, 120, 8),
      ]),
    );
    expect(field.labelText, 'Name, Vorname, ggf. Geburtsname');
    expect(field.labelRepairReason, 'column_header');
  });

  test(
    'test_column_header_not_used_when_current_label_is_a_left_row_label',
    () {
      final FieldAssignment field = _only(
        _assign(_field('f', 155, 250, 134, 28), <LabelObservation>[
          _observation('Antragsteller(in)\n(Name, Vorname)', 62, 253, 64, 17),
          _observation('Art der Einnahmen, z. B.', 160, 120, 92, 9),
        ]),
      );
      expect(field.labelRepairReason, isNull);
      expect(field.labelText, isNot('Art der Einnahmen, z. B.'));
    },
  );

  test('test_unit_annotation_does_not_replace_a_column_cell_label', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 300, 200, 80, 30), <LabelObservation>[
        _observation(
          'rpositiven Ein- (erhoehte Werbungskosten',
          200,
          205,
          50,
          8,
        ),
        _observation('- in Euro -', 300, 180, 40, 8),
        _observation(
          'erhoehte Werbungskosten und Kinderbetreuungskosten',
          300,
          100,
          80,
          40,
        ),
      ]),
    );
    expect(field.labelText, 'rpositiven Ein- (erhoehte Werbungskosten');
    expect(field.labelRepairReason, isNull);
  });

  test('test_unit_annotation_never_owns_a_shared_column_cell', () {
    final FieldTypingResult result = _assignMany(
      <FormFieldCandidate>[
        _field('upper', 100, 220, 84, 28),
        _field('lower', 100, 280, 84, 28),
      ],
      <LabelObservation>[
        _observation('Hoehe der (Brutto-)', 100, 120, 84, 8),
        _observation('- in Euro -', 110, 200, 60, 8),
      ],
    );
    for (final FieldAssignment assignment in result.fields) {
      expect(assignment.labelText, 'Hoehe der (Brutto-)');
      expect(assignment.labelRepairReason, isNull);
    }
  });

  test('test_help_continuation_yields_to_the_shared_column_header', () {
    final SyntheticFormPage page =
        SyntheticFormPage(
            dpi: 150,
            background: <int>[196, 157, 86],
            pageWidthPt: _pageWidthPt,
            pageHeightPt: _pageHeightPt,
          )
          ..fillRectPt(290.875, 249.75, 84.125, 28.5, <int>[255, 255, 255])
          ..fillRectPt(290.875, 279, 84.125, 28, <int>[255, 255, 255]);
    final FormFieldMask mask = FormFieldMaskBuilder.build(
      rgba: page.rgba,
      widthPx: page.widthPx,
      heightPx: page.heightPx,
      pageWidthPt: _pageWidthPt,
      pageHeightPt: _pageHeightPt,
      pageIndex: 0,
    );
    final List<FormFieldCandidate> fields =
        List<FormFieldCandidate>.of(FormFieldDetector.detect(mask).fields)
          ..sort(
            (FormFieldCandidate a, FormFieldCandidate b) =>
                a.rect.y.compareTo(b.rect.y),
          );
    expect(fields, hasLength(2));
    final FieldTypingResult result = _assignMany(fields, <LabelObservation>[
      _observation('Höhe der (Brutto-)', 295.85, 121.93, 68.94, 7.43),
      _observation('Einnahmen bzw.', 295.85, 131.17, 62.71, 7.43),
      _observation('der', 295.85, 140.38, 11.16, 5.76),
      _observation('rpositiven Ein-', 306.66, 136.42, 56.15, 14.4),
      _observation('künfte', 295.85, 149.53, 24.03, 7.43),
      _observation('(erhöhte Werbungs-', 295.85, 160.93, 71.34, 7.43),
      _observation('kosten und Kinder-', 295.85, 170.05, 67.26, 7.43),
      _observation('betreuungskosten', 295.85, 179.29, 63.68, 7.43),
      _observation('ggf. bitte auf geson-', 295.85, 188.41, 70.86, 7.43),
      _observation('dertem Blatt)', 295.85, 197.65, 45.85, 7.43),
    ]);
    const String header =
        'Höhe der (Brutto-) Einnahmen bzw. rpositiven Einkünfte '
        '(erhöhte Werbungskosten und Kinderbetreuungskosten';
    for (final FieldAssignment assignment in result.fields) {
      expect(assignment.labelText, header);
      expect(assignment.labelRepairReason, isNull);
    }
  });

  test('test_bulletless_vertical_list_item_is_not_a_caption', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 155, 300, 134, 28), <LabelObservation>[
        _observation('Antragsteller(in)\n(Name, Vorname)', 62, 303, 64, 17),
        _observation('Gehalt/Lohn', 160, 269, 120, 8),
        _observation('Renten, Pensionen', 160, 281, 120, 8),
        _observation('Sachleistungen', 160, 293, 120, 8),
      ]),
    );
    expect(field.labelRepairReason, isNull);
    expect(field.labelText, isNot('Sachleistungen'));
  });

  test(
    'test_production_bulletless_list_with_wrapped_sibling_is_not_a_caption',
    () {
      final FieldAssignment field = _only(
        _assign(_field('f', 155.875, 249.75, 134.25, 28.5), <LabelObservation>[
          _observation('(Name, Vorname)', 62.6, 262.8, 62.6, 7.6),
          _observation('Elterngeld', 168.1, 213.4, 35.3, 7.6),
          _observation(
            'auslaendische Einkuenfte / Einnahmen',
            167.7,
            221.4,
            101.9,
            16.9,
          ),
          _observation('Sachleistungen', 167.7, 240.8, 54.3, 8.3),
        ]),
      );
      expect(field.labelRepairReason, isNull);
      expect(field.labelText, isNot('Sachleistungen'));
    },
  );

  test('test_near_supported_caption_is_not_overridden_by_inline_block', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 100, 500, 200, 60), <LabelObservation>[
        _observation(
          'Aenderungen oder Ergaenzungen unter Nummer(n)',
          100,
          485,
          180,
          8,
        ),
        _observation('Ort, Datum', 100, 505, 60, 8),
      ]),
    );
    expect(field.labelText, 'Aenderungen oder Ergaenzungen unter Nummer(n)');
    expect(field.labelRepairReason, isNull);
  });

  test('test_supported_label_is_kept', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 100, 200, 120, 30), <LabelObservation>[
        _observation('Name, Vorname, Anschrift', 100, 190, 120, 8),
      ]),
    );
    expect(field.labelText, 'Name, Vorname, Anschrift');
    expect(field.labelRepairReason, isNull);
  });

  test('test_list_block_is_not_a_caption', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 155, 279, 134, 28), <LabelObservation>[
        _observation(
          '- Gehalt/Lohn\n- Renten, Pensionen\n- Sachleistungen',
          160,
          130,
          120,
          120,
        ),
      ]),
    );
    expect(field.labelRepairReason, isNull);
  });

  test('test_prose_section_heading_is_not_promoted', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 100, 500, 200, 60), <LabelObservation>[
        _observation(
          'Die Fragen, die Hinweise und die Erklaerung habe ich verstanden.',
          100,
          480,
          200,
          10,
        ),
      ]),
    );
    expect(field.labelRepairReason, isNull);
  });

  test('test_group_heading_is_not_a_caption', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 100, 200, 80, 30), <LabelObservation>[
        _observation('nein', 40, 205, 20, 8),
        _observation('Ganze Gruppe', 0, 190, 500, 8),
      ]),
    );
    expect(field.labelRepairReason, isNull);
  });

  test('test_non_multiline_fields_are_not_repaired', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 100, 200, 300, 12), <LabelObservation>[
        _observation('nein', 40, 205, 20, 8),
        _observation('Derzeit ausgeuebte Taetigkeit', 100, 193, 100, 8),
      ]),
    );
    expect(field.labelText, 'nein');
    expect(field.labelRepairReason, isNull);
  });

  test('test_repair_is_idempotent', () {
    final FormFieldCandidate field = _field('f', 100, 200, 80, 30);
    final List<LabelObservation> observations = <LabelObservation>[
      _observation('nein', 40, 205, 20, 8),
      _observation('Derzeit ausgeuebte Taetigkeit', 100, 193, 100, 8),
    ];
    final FieldAssignment first = _only(_assign(field, observations));
    final FieldAssignment second = _only(_assign(field, observations));
    expect(first.labelText, 'Derzeit ausgeuebte Taetigkeit');
    expect(second.labelText, first.labelText);
    expect(second.labelRepairReason, first.labelRepairReason);
  });

  test('test_raw_label_is_preserved_and_repair_evidence_is_set', () {
    final FieldAssignment field = _only(
      _assign(_field('f', 100, 200, 80, 30), <LabelObservation>[
        _observation('nein', 40, 205, 20, 8),
        _observation('Derzeit ausgeuebte Taetigkeit', 100, 193, 100, 8),
      ]),
    );
    expect(field.rawLabelText, 'nein');
    expect(field.labelText, 'Derzeit ausgeuebte Taetigkeit');
    expect(field.labelRepairReason, 'local_above_caption');
    expect(field.labelRepairBlockId, isNotNull);
    expect(field.labelRepairGapPt, isNotNull);
    expect(field.labelRepairSupport, 'none');
    expect(field.labelRepairRelation, 'above');
    final Map<String, Object?> json = field.toJson();
    expect(json['labelRepairReason'], 'local_above_caption');
    expect(json['labelRepairBlockId'], field.labelRepairBlockId);
    expect(json['rawLabelText'], 'nein');
  });

  test('test_masked_or_low_confidence_inline_block_is_not_promoted', () {
    final FormFieldCandidate field = _field('f', 100, 500, 200, 60);
    final FieldAssignment masked = _only(
      _assign(field, <LabelObservation>[
        _observation(
          'Aenderungen oder Ergaenzungen unter Nummer(n)',
          100,
          480,
          180,
          10,
        ),
      ]),
    );
    expect(masked.labelRepairReason, isNull);
    expect(masked.labelText, 'Aenderungen oder Ergaenzungen unter Nummer(n)');

    final FieldAssignment lowConfidence = _only(
      _assign(field, <LabelObservation>[
        _observation(
          'Aenderungen oder Ergaenzungen unter Nummer(n)',
          100,
          480,
          180,
          10,
        ),
        _observation('Ort, Datum', 100, 505, 60, 8, confidence: 0.4),
      ]),
    );
    expect(lowConfidence.labelRepairReason, isNull);
    expect(
      lowConfidence.labelText,
      'Aenderungen oder Ergaenzungen unter Nummer(n)',
    );
  });
}
