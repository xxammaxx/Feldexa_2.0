// FEX-DE-10F1 controlled option normalization (research variant E) tests.
//
// The fixtures carry the real OCR observations the research harness recorded:
// the Wohngeld `s_p0_0028` checkbox (`ia`, 8.625 x 8.625 pt, same-row `nein`)
// and the T403 `ia` / `ija` / `Jja` checkbox labels. The negative cases pin
// that names, amounts and free text are never rewritten and that a standalone
// `ia` label without same-row option evidence stays untouched.
@TestOn('vm')
library;

import 'package:feldexa_recognition/src/controlled_option_normalization.dart';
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

// Real geometry from the research report (FEX-DE-09D-CONTROLLED-TEXTNORM).
final DisplayRect _wohngeldIa = DisplayRect(
  x: 474.75,
  y: 595.0,
  width: 8.625,
  height: 8.625,
);
final DisplayRect _t403Ija = DisplayRect(
  x: 469.375,
  y: 372.875,
  width: 8.625,
  height: 8.625,
);
final DisplayRect _t403Jja = DisplayRect(
  x: 467.5,
  y: 426.125,
  width: 8.625,
  height: 8.75,
);

ControlledOptionNeighbour _neighbourNextTo(DisplayRect field) {
  return ControlledOptionNeighbour(
    label: 'nein',
    rect: DisplayRect(
      x: field.x + field.width + 11.375,
      y: field.y,
      width: 8.625,
      height: field.height,
    ),
  );
}

ControlledOptionResult _normalize(
  String text, {
  FormFieldKind kind = FormFieldKind.checkbox,
  DisplayRect? rect,
  List<ControlledOptionNeighbour>? neighbours,
}) {
  final DisplayRect field =
      rect ?? DisplayRect(x: 100, y: 100, width: 8.625, height: 8.625);
  return normalizeControlledOption(
    text: text,
    fieldKind: kind,
    fieldRect: field,
    sameRowOptions:
        neighbours ?? <ControlledOptionNeighbour>[_neighbourNextTo(field)],
  );
}

void main() {
  group('controlled option forms', () {
    test('Wohngeld s_p0_0028 ia checkbox becomes ja', () {
      final ControlledOptionResult result = _normalize('ia', rect: _wohngeldIa);
      expect(result.rawText, 'ia');
      expect(result.normalizedText, 'ja');
      expect(result.controlledChanged, isTrue);
      expect(result.ruleId, 'option_identifier_confusion');
      expect(result.evidence['smallSquare'], isTrue);
      expect(result.evidence['sameRowOptionNeighbour'], isTrue);
    });

    test('T403 ia checkbox becomes ja', () {
      final ControlledOptionResult result = _normalize(
        'ia',
        rect: DisplayRect(x: 474.75, y: 595.0, width: 8.625, height: 8.625),
      );
      expect(result.normalizedText, 'ja');
    });

    test('T403 ija checkbox becomes ja', () {
      final ControlledOptionResult result = _normalize('ija', rect: _t403Ija);
      expect(result.normalizedText, 'ja');
      expect(result.ruleId, 'option_identifier_confusion');
    });

    test('T403 Jja checkbox becomes ja through the glyph prefix rule', () {
      final ControlledOptionResult result = _normalize('Jja', rect: _t403Jja);
      expect(result.normalizedText, 'ja');
      expect(result.ruleId, 'option_glyph_prefix');
      expect(result.evidence['glyph'], 'J');
    });

    test('a reviewed private-use glyph is removed from ja', () {
      final ControlledOptionResult result = _normalize('ja \uE034');
      expect(result.normalizedText, 'ja');
      expect(result.ruleId, 'option_private_use_glyph');
    });
  });

  group('negative gates', () {
    test('a standalone ia checkbox without same-row option stays ia', () {
      final ControlledOptionResult result = _normalize(
        'ia',
        neighbours: const <ControlledOptionNeighbour>[],
      );
      expect(result.normalizedText, 'ia');
      expect(result.controlledChanged, isFalse);
    });

    test('a non-checkbox field with ia stays ia', () {
      final ControlledOptionResult result = _normalize(
        'ia',
        kind: FormFieldKind.text,
      );
      expect(result.normalizedText, 'ia');
      expect(result.controlledChanged, isFalse);
    });

    test('a large checkbox with a same-row option stays ia', () {
      final DisplayRect large = DisplayRect(
        x: 100,
        y: 100,
        width: 100,
        height: 100,
      );
      final ControlledOptionResult result = normalizeControlledOption(
        text: 'ia',
        fieldKind: FormFieldKind.checkbox,
        fieldRect: large,
        sameRowOptions: <ControlledOptionNeighbour>[
          ControlledOptionNeighbour(
            label: 'nein',
            rect: DisplayRect(x: 220, y: 100, width: 8.625, height: 8.625),
          ),
        ],
      );
      expect(result.normalizedText, 'ia');
      expect(result.controlledChanged, isFalse);
    });

    test('names, amounts and free text are never rewritten', () {
      for (final String text in <String>[
        'Name',
        'Betrag',
        '1.500,00 €',
        'freie Bemerkung',
      ]) {
        final ControlledOptionResult result = _normalize(text);
        expect(result.normalizedText, text, reason: text);
        expect(result.controlledChanged, isFalse, reason: text);
      }
    });

    test('digits and the already correct option are unchanged', () {
      expect(_normalize('i1a').normalizedText, 'i1a');
      expect(_normalize('ja').normalizedText, 'ja');
      expect(_normalize('nein').normalizedText, 'nein');
    });
  });

  group('typing integration', () {
    test('the Wohngeld pair turns the ia checkbox label into ja', () {
      final SyntheticFormPage page = _pairPage(
        first: _wohngeldIa,
        second: DisplayRect(x: 494.75, y: 595.0, width: 8.625, height: 8.625),
      );
      final List<FormFieldCandidate> fields = _fields(page);
      expect(fields, hasLength(2));
      final FieldTypingResult typing = _assign(fields, <LabelObservation>[
        _optionLine(fields.first.rect, 'ia'),
        _optionLine(fields.last.rect, 'nein'),
      ]);
      expect(typing.fields.first.labelText, 'ja');
      expect(typing.fields.first.rawLabelText, 'ia');
      expect(typing.fields.last.labelText, 'nein');
    });

    test('T403 ija becomes ja while the raw observation is kept', () {
      final SyntheticFormPage page = _pairPage(
        first: _t403Ija,
        second: DisplayRect(
          x: 489.375,
          y: 372.875,
          width: 8.625,
          height: 8.625,
        ),
      );
      final List<FormFieldCandidate> fields = _fields(page);
      expect(fields, hasLength(2));
      final LabelObservation observation = _optionLine(
        fields.first.rect,
        'ija',
      );
      final FieldTypingResult typing = _assign(fields, <LabelObservation>[
        observation,
        _optionLine(fields.last.rect, 'nein'),
      ]);
      expect(observation.rawText, 'ija');
      expect(typing.fields.first.labelText, 'ja');
      expect(typing.fields.first.rawLabelText, 'ija');
    });

    test('T403 Jja becomes ja and keeps the raw OCR line', () {
      final SyntheticFormPage page = _pairPage(
        first: _t403Jja,
        second: DisplayRect(x: 487.5, y: 426.125, width: 8.625, height: 8.75),
      );
      final List<FormFieldCandidate> fields = _fields(page);
      expect(fields, hasLength(2));
      final LabelObservation observation = _optionLine(
        fields.first.rect,
        'Jja',
      );
      final FieldTypingResult typing = _assign(fields, <LabelObservation>[
        observation,
        _optionLine(fields.last.rect, 'nein'),
      ]);
      expect(observation.rawText, 'Jja');
      expect(typing.fields.first.labelText, 'ja');
    });

    test('a standalone ia checkbox keeps its raw label', () {
      final SyntheticFormPage page = _singlePage(_wohngeldIa);
      final List<FormFieldCandidate> fields = _fields(page);
      expect(fields, hasLength(1));
      final FieldTypingResult typing = _assign(fields, <LabelObservation>[
        _optionLine(fields.single.rect, 'ia'),
      ]);
      expect(typing.fields.single.labelText, 'ia');
      expect(typing.fields.single.rawLabelText, 'ia');
    });
  });
}

SyntheticFormPage _basePage() => SyntheticFormPage(
  dpi: 150,
  background: _ocher,
  pageWidthPt: _pageWidthPt,
  pageHeightPt: _pageHeightPt,
);

SyntheticFormPage _singlePage(DisplayRect field) =>
    _basePage()
      ..fillRectPt(field.x, field.y, field.width, field.height, _white);

SyntheticFormPage _pairPage({
  required DisplayRect first,
  required DisplayRect second,
}) =>
    _singlePage(first)
      ..fillRectPt(second.x, second.y, second.width, second.height, _white);

List<FormFieldCandidate> _fields(SyntheticFormPage page) {
  final FormFieldMask mask = FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    pageIndex: 0,
  );
  return List<FormFieldCandidate>.of(FormFieldDetector.detect(mask).fields)
    ..sort(
      (FormFieldCandidate a, FormFieldCandidate b) =>
          a.rect.x.compareTo(b.rect.x),
    );
}

LabelObservation _optionLine(DisplayRect field, String text) {
  return LabelObservation(
    text: text,
    rect: DisplayRect(
      x: field.x,
      y: field.y,
      width: text.length * 10.0,
      height: 8,
    ),
    ocrConfidence: 0.95,
  );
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
