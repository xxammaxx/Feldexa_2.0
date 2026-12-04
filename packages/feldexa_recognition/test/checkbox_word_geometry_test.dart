// FEX-DE-LABEL-WORDS: OCR word geometry in the checkbox option zone.
//
// The engine's word/element boxes split a fused option row at real word
// boundaries. These tests pin the split, the empty-words fallback, the
// square-glyph handling and determinism. Host-VM evidence; no OCR or emulator
// runs here.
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

SyntheticFormPage _singleCheckboxPage() =>
    _page()..fillRectPt(100, 220, 10, 10, _white);

SyntheticFormPage _checkboxPairPage() => _page()
  ..fillRectPt(100, 220, 10, 10, _white)
  ..fillRectPt(150, 220, 10, 10, _white);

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

LabelWord _word(
  String text,
  double x,
  double y, {
  double width = 12,
  double height = 8,
}) {
  return LabelWord(
    text: text,
    rect: DisplayRect(x: x, y: y, width: width, height: height),
  );
}

DisplayRect _rowLine(
  DisplayRect field, {
  required double start,
  required double width,
}) {
  return DisplayRect(
    x: start,
    y: field.y + (field.height - 8) / 2,
    width: width,
    height: 8,
  );
}

void main() {
  test(
    'word boxes split a fused option row where the line estimate fuses both',
    () {
      final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
      expect(fields, hasLength(2));
      final DisplayRect first = fields.first.rect;
      final DisplayRect second = fields.last.rect;
      // The line starts fused with the first square and runs across the next
      // one. Proportional character centres put the second word inside the
      // first zone; the word boxes put it after the next square.
      final DisplayRect line = _rowLine(first, start: first.x - 2, width: 68);
      final FieldTypingResult result = _assign(fields, <LabelObservation>[
        LabelObservation(
          text: 'ja nein',
          rect: line,
          ocrConfidence: 0.95,
          words: <LabelWord>[
            _word('ja', 111, line.y),
            _word('nein', second.x + 4, line.y, width: 14),
          ],
        ),
      ]);
      expect(
        result.fields.map((FieldAssignment field) => field.labelText).toList(),
        <String>['ja', 'nein'],
      );
      for (final FieldAssignment field in result.fields) {
        expect(field.labelPosition, FieldLabelPosition.right, reason: field.id);
      }
    },
  );

  test('empty words keep the historical proportional estimate', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
    final DisplayRect first = fields.first.rect;
    final DisplayRect line = _rowLine(first, start: first.x - 2, width: 68);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(text: 'ja nein', rect: line, ocrConfidence: 0.95),
    ]);
    // The line-only path fuses the second word into the first option and
    // leaves the second checkbox unlabelled. This is the documented fallback,
    // not the desired split: it only runs when the adapter has no word boxes.
    expect(
      result.fields.map((FieldAssignment field) => field.labelText).toList(),
      <String?>['ja nein', null],
    );
  });

  test('a standalone square glyph word is never the option label', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    final DisplayRect field = fields.single.rect;
    final DisplayRect line = _rowLine(field, start: field.x - 2, width: 32);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'O ja',
        rect: line,
        ocrConfidence: 0.95,
        words: <LabelWord>[
          _word('O', field.x + 1, line.y, width: 6),
          _word('ja', field.x + 12, line.y),
        ],
      ),
    ]);
    expect(result.fields.single.labelText, 'ja');
    expect(result.fields.single.labelPosition, FieldLabelPosition.right);
  });

  test('a checkbox between words takes the word after its own square', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
    final DisplayRect first = fields.first.rect;
    final DisplayRect second = fields.last.rect;
    final DisplayRect line = _rowLine(first, start: first.x - 2, width: 86);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'ja O nein',
        rect: line,
        ocrConfidence: 0.95,
        words: <LabelWord>[
          _word('ja', 111, line.y),
          // ML Kit returns the second square itself as a word inside the row.
          _word('O', second.x + 2, line.y, width: 6),
          _word('nein', second.x + 12, line.y, width: 14),
        ],
      ),
    ]);
    expect(
      result.fields.map((FieldAssignment field) => field.labelText).toList(),
      <String>['ja', 'nein'],
    );
  });

  test('a word box that starts inside the square loses the fused glyph', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    final DisplayRect field = fields.single.rect;
    final DisplayRect line = _rowLine(field, start: field.x, width: 16);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'Oja',
        rect: line,
        ocrConfidence: 0.95,
        words: <LabelWord>[
          // The element box straddles the square's right edge: the glyph and
          // the option word are one word box.
          _word('Oja', field.x + 1, line.y, width: 15),
        ],
      ),
    ]);
    expect(result.fields.single.labelText, 'ja');
    expect(result.fields.single.labelPosition, FieldLabelPosition.right);
  });

  test('a word on the next visual row of a fused line is not the option', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    final DisplayRect field = fields.single.rect;
    // ML Kit returned one tall line that fuses the option row with the help
    // text below it. The word boxes still know which row each word is on.
    final DisplayRect line = DisplayRect(
      x: field.x - 2,
      y: field.y,
      width: 150,
      height: 26,
    );
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'O ja Derzeit ausgebübte Tätigkeit',
        rect: line,
        ocrConfidence: 0.95,
        words: <LabelWord>[
          _word('O', field.x + 1, field.y, width: 6),
          _word('ja', field.x + 12, field.y),
          _word('Derzeit', field.x + 30, field.y + 14, width: 30),
          _word('ausgeübte', field.x + 62, field.y + 14, width: 34),
          _word('Tätigkeit', field.x + 98, field.y + 14, width: 34),
        ],
      ),
    ]);
    expect(result.fields.single.labelText, 'ja');
    expect(result.fields.single.labelPosition, FieldLabelPosition.right);
  });

  test('a multi-word option keeps every word inside its zone', () {
    final List<FormFieldCandidate> fields = _fields(_singleCheckboxPage());
    final DisplayRect field = fields.single.rect;
    final DisplayRect line = _rowLine(field, start: field.x - 2, width: 70);
    final FieldTypingResult result = _assign(fields, <LabelObservation>[
      LabelObservation(
        text: 'O getrennt lebend',
        rect: line,
        ocrConfidence: 0.95,
        words: <LabelWord>[
          _word('O', field.x + 1, line.y, width: 6),
          _word('getrennt', field.x + 12, line.y, width: 24),
          _word('lebend', field.x + 40, line.y, width: 18),
        ],
      ),
    ]);
    expect(result.fields.single.labelText, 'getrennt lebend');
  });

  test('word-based assignment is deterministic across observation order', () {
    final List<FormFieldCandidate> fields = _fields(_checkboxPairPage());
    final DisplayRect first = fields.first.rect;
    final DisplayRect second = fields.last.rect;
    final DisplayRect line = _rowLine(first, start: first.x - 2, width: 68);
    final LabelObservation header = LabelObservation(
      text: 'Familienstand',
      rect: DisplayRect(x: first.x, y: first.y - 18, width: 60, height: 8),
      ocrConfidence: 0.95,
    );
    final LabelObservation row = LabelObservation(
      text: 'ja nein',
      rect: line,
      ocrConfidence: 0.95,
      words: <LabelWord>[
        _word('ja', 111, line.y),
        _word('nein', second.x + 4, line.y, width: 14),
      ],
    );
    final FieldTypingResult forward = _assign(fields, <LabelObservation>[
      header,
      row,
    ]);
    final FieldTypingResult reversed = _assign(fields, <LabelObservation>[
      row,
      header,
    ]);
    for (int index = 0; index < fields.length; index++) {
      expect(reversed.fields[index].labelText, forward.fields[index].labelText);
      expect(
        reversed.fields[index].labelRect!.x,
        forward.fields[index].labelRect!.x,
      );
      expect(
        reversed.fields[index].labelRect!.width,
        forward.fields[index].labelRect!.width,
      );
      expect(
        reversed.fields[index].labelPosition,
        forward.fields[index].labelPosition,
      );
    }
    expect(
      forward.fields.map((FieldAssignment field) => field.labelText).toList(),
      <String>['ja', 'nein'],
    );
  });
}
