// FEX-DE-03 deterministic writing-line / layout-group tests.
//
// Each case builds a real synthetic raster and runs the production
// FormFieldMaskBuilder -> FormFieldDetector -> FieldTyping.assign path. The
// cases pin the general norms added by this slice:
//  * a same-row left caption has a bounded typographic reach, so a distant
//    column word cannot take a writing block from its shared header;
//  * the last option on a row ends at a bounded multiple of the row's own
//    adjacent-square gap, so a neighbouring column header is not absorbed;
//  * a help/instruction continuation line yields to the shared column header,
//    while a wrapped noun phrase and a stand-alone lowercase caption do not.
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
  test(
    'a distant same-row word cannot take a writing block from its header',
    () {
      final SyntheticFormPage page = _page()
        ..fillRectPt(400, 180, 84, 37, _white)
        ..fillRectPt(400, 230, 84, 37, _white);
      final List<FormFieldCandidate> fields = _fields(page)
        ..sort(
          (FormFieldCandidate a, FormFieldCandidate b) =>
              a.rect.y.compareTo(b.rect.y),
        );
      expect(fields, hasLength(2));
      final FieldTypingResult result = _assign(fields, <LabelObservation>[
        _label('Derzeit ausgeübte', _rect(410, 68, 65, 8)),
        // The historical 40x line-height reach (~320 pt at this 8 pt body)
        // accepted this word 244 pt to the left as the field's caption.
        _label('weiblich', _rect(100, 180, 56, 8)),
        _label('Fülltext', _rect(100, 400, 40, 8)),
      ]);
      for (final FieldAssignment assignment in result.fields) {
        expect(
          assignment.labelText,
          'Derzeit ausgeübte',
          reason: assignment.id,
        );
      }
    },
  );

  test(
    'the last option ends at the row option-zone median, not at infinity',
    () {
      final SyntheticFormPage page = _page()
        ..fillRectPt(60, 220, 10, 10, _white)
        ..fillRectPt(130, 220, 10, 10, _white)
        ..fillRectPt(200, 220, 10, 10, _white)
        ..fillRectPt(270, 220, 10, 10, _white);
      final List<FormFieldCandidate> checkboxes =
          _fields(page)
              .where(
                (FormFieldCandidate field) =>
                    field.kind == FormFieldKind.checkbox,
              )
              .toList()
            ..sort(
              (FormFieldCandidate a, FormFieldCandidate b) =>
                  a.rect.x.compareTo(b.rect.x),
            );
      expect(checkboxes, hasLength(4));
      final FieldTypingResult result = _assign(
        <FormFieldCandidate>[...checkboxes],
        <LabelObservation>[
          // ML Kit fused the option phrase with the neighbouring column header
          // into one multi-baseline box (12 pt tall against an 8 pt body line).
          _label(
            'Student/in oder Auszubildende/r Derzeit ausgeübte Tätigkeit',
            _rect(283, 219, 230.16, 12),
          ),
          _label('Sonstiger Text', _rect(50, 100, 60, 8)),
          _label('Weiterer Text', _rect(50, 400, 60, 8)),
        ],
      );
      final FieldAssignment last = result.fields.firstWhere(
        (FieldAssignment assignment) =>
            assignment.rect.x == checkboxes.last.rect.x,
      );
      expect(last.labelText, 'Student/in oder Auszubildende/r');
      expect(last.labelPosition, FieldLabelPosition.right);
      expect(last.labelText, isNot(contains('Derzeit')));
    },
  );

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
      _label('der positiven Ein-', _rect(295.85, 140.29, 67.26, 7.43)),
      _label('künfte', _rect(295.85, 149.53, 24.03, 7.43)),
      _label('(erhöhte Werbungs-', _rect(295.85, 160.93, 71.34, 7.43)),
      _label('kosten und Kinder-', _rect(295.85, 170.05, 67.26, 7.43)),
      _label('betreuungskosten', _rect(295.85, 179.29, 63.68, 7.43)),
      _label('ggf. bitte auf geson-', _rect(295.85, 188.41, 70.86, 7.43)),
      _label('dertem Blatt)', _rect(295.85, 197.65, 45.85, 7.43)),
      _label('- in Euro -', _rect(314.33, 222.73, 37.5, 7.43)),
    ]);
    for (final FieldAssignment assignment in result.fields) {
      expect(assignment.labelText, 'Höhe der (Brutto-)', reason: assignment.id);
    }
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
    expect(result.fields.first.labelText, 'schaftsverhältnis');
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
    expect(result.fields.first.labelText, 'den Person');
  });
}
