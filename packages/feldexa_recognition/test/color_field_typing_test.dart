// T389 PASS C host tests: deterministic label assignment and typing.
@TestOn('vm')
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:feldexa_recognition/src/color_field_inventory.dart';
import 'package:feldexa_recognition/src/color_field_typing.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart';
import 'package:flutter_test/flutter_test.dart';

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;
const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];

/// A synthetic upright RGBA page.
class _Page {
  _Page({this.background = _ocher})
    : widthPx = (_pageWidthPt / 72 * 150).round(),
      heightPx = (_pageHeightPt / 72 * 150).round() {
    rgba = Uint8List(widthPx * heightPx * 4);
    for (int i = 0; i < widthPx * heightPx; i++) {
      final int offset = i * 4;
      rgba[offset] = background[0];
      rgba[offset + 1] = background[1];
      rgba[offset + 2] = background[2];
      rgba[offset + 3] = 255;
    }
  }

  final List<int> background;
  final int widthPx;
  final int heightPx;
  late final Uint8List rgba;

  int pixelX(double xPt) => (xPt * widthPx / _pageWidthPt).round();

  int pixelY(double yPt) => (yPt * heightPx / _pageHeightPt).round();

  void fillRectPt(
    double xPt,
    double yPt,
    double widthPt,
    double heightPt,
    List<int> color,
  ) {
    final int left = pixelX(xPt);
    final int top = pixelY(yPt);
    final int right = pixelX(xPt + widthPt);
    final int bottom = pixelY(yPt + heightPt);
    for (int y = top; y < bottom; y++) {
      for (int x = left; x < right; x++) {
        final int offset = (y * widthPx + x) * 4;
        rgba[offset] = color[0];
        rgba[offset + 1] = color[1];
        rgba[offset + 2] = color[2];
        rgba[offset + 3] = 255;
      }
    }
  }
}

ColorFieldInventory _inventory(_Page page, {int pageIndex = 0}) {
  return ColorFieldInventoryBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    pageIndex: pageIndex,
  );
}

_Page _textPage() => _Page()..fillRectPt(100, 100, 200, 20, _white);

_Page _twoTextPage() => _Page()
  ..fillRectPt(100, 160, 120, 20, _white)
  ..fillRectPt(260, 160, 120, 20, _white);

_Page _checkboxPage() => _Page()..fillRectPt(100, 220, 10, 10, _white);

_Page _checkboxRowPage() => _Page()
  ..fillRectPt(100, 220, 10, 10, _white)
  ..fillRectPt(150, 220, 10, 10, _white);

_Page _checkboxRow3Page() => _Page()
  ..fillRectPt(100, 220, 10, 10, _white)
  ..fillRectPt(220, 220, 10, 10, _white)
  ..fillRectPt(340, 220, 10, 10, _white);

_Page _tallTextPage() => _Page()..fillRectPt(100, 100, 200, 80, _white);

_Page _signaturePage() => _Page()..fillRectPt(100, 100, 200, 36, _white);

_Page _dateBlockPage() => _Page()
  ..fillRectPt(100, 100, 200, 20, _white)
  ..fillRectPt(100, 170, 200, 20, _white)
  ..fillRectPt(100, 240, 200, 80, _white);

ColorFieldCandidate _onlyText(ColorFieldInventory inventory) {
  expect(
    inventory.fields,
    hasLength(1),
    reason: 'fixture must yield one field',
  );
  final ColorFieldCandidate field = inventory.fields.single;
  expect(field.kind, ColorFieldKind.text);
  return field;
}

ColorFieldCandidate _onlyCheckbox(ColorFieldInventory inventory) {
  expect(
    inventory.fields,
    hasLength(1),
    reason: 'fixture must yield one field',
  );
  final ColorFieldCandidate field = inventory.fields.single;
  expect(field.kind, ColorFieldKind.checkbox);
  return field;
}

double _labelWidth(String text) => math.max(20, 10 + text.length * 5.0);

DisplayRect _leftOf(
  DisplayRect field,
  String text, {
  double gapPt = 6,
  double heightPt = 10,
}) {
  final double width = _labelWidth(text);
  return DisplayRect(
    x: field.x - gapPt - width,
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
  final double width = field.width * 0.6;
  return DisplayRect(
    x: field.x + field.width * 0.2,
    y: field.y - gapPt - heightPt,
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
  final double width = field.width * 0.6;
  return DisplayRect(
    x: field.x + field.width * 0.2,
    y: field.y + field.height + gapPt,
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
  final double width = _labelWidth(text);
  return DisplayRect(
    x: field.x + field.width + gapPt,
    y: field.y + (field.height - heightPt) / 2,
    width: width,
    height: heightPt,
  );
}

ColorTextObservation _observation(
  String text,
  DisplayRect rect, {
  double confidence = 0.95,
  int pageIndex = 0,
}) {
  return ColorTextObservation(
    pageIndex: pageIndex,
    rect: rect,
    text: text,
    confidence: confidence,
  );
}

ColorFieldTypingResult _assign(
  ColorFieldInventory inventory,
  List<ColorTextObservation> observations, {
  ColorFieldTypingConfig config = ColorFieldTypingConfig.enabled,
  bool nativePdfFieldsPresent = false,
}) {
  return ColorFieldTyping.assign(
    inventory: inventory,
    observations: observations,
    config: config,
    nativePdfFieldsPresent: nativePdfFieldsPresent,
  );
}

void _expectContentFreeArgumentError(
  void Function() body, {
  required String secret,
}) {
  try {
    body();
  } on ArgumentError catch (error) {
    final String message = error.toString();
    expect(message.length, lessThan(240), reason: message);
    expect(message, isNot(contains('\n')), reason: message);
    expect(message, isNot(contains(secret)), reason: message);
    return;
  }
  fail('expected a content-free ArgumentError');
}

void main() {
  group('label assignment by position', () {
    test('assigns a left label on the field row', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Vorname', _leftOf(field.rect, 'Vorname')),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      expect(assignment.id, field.id);
      expect(assignment.labelText, 'Vorname');
      expect(assignment.labelPosition, ColorFieldLabelPosition.left);
      expect(assignment.proposedType, 'text');
      expect(assignment.ambiguousLabel, isFalse);
      expect(assignment.addedCues, contains('keyword_vorname'));
      expect(assignment.addedCues, contains('ocr_alignment_right'));
      expect(result.labeledCount, 1);
    });

    test('assigns an above label when there is no left label', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Betrag', _aboveOf(field.rect, 'Betrag')),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      expect(assignment.labelText, 'Betrag');
      expect(assignment.labelPosition, ColorFieldLabelPosition.above);
      expect(assignment.proposedType, 'number');
      expect(assignment.addedCues, contains('keyword_betrag'));
      expect(assignment.addedCues, contains('numeric_context'));
      expect(assignment.addedCues, contains('ocr_alignment_below'));
    });

    test('a text field does not take a right-hand label', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Bemerkung', _rightOf(field.rect, 'Bemerkung')),
        ],
      );

      expect(result.fields.single.labelText, isNull);
      expect(result.fields.single.proposedType, isNull);
      expect(result.untypedCount, 1);
    });

    test('a checkbox takes a right-hand label', () {
      final ColorFieldInventory inventory = _inventory(_checkboxPage());
      final ColorFieldCandidate field = _onlyCheckbox(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Einwilligung', _rightOf(field.rect, 'Einwilligung')),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      expect(assignment.labelText, 'Einwilligung');
      expect(assignment.labelPosition, ColorFieldLabelPosition.right);
      expect(assignment.proposedType, 'checkbox');
    });

    test(
      'a checkbox row owns each right-hand label, not the left neighbour',
      () {
        final ColorFieldInventory inventory = _inventory(_checkboxRow3Page());
        expect(inventory.fields, hasLength(3));
        final ColorFieldCandidate first = inventory.fields[0];
        final ColorFieldCandidate second = inventory.fields[1];
        final ColorFieldCandidate third = inventory.fields[2];
        final List<String> inputIds = <String>[
          for (final ColorFieldCandidate field in inventory.fields) field.id,
        ];
        final ColorFieldTypingResult result = _assign(
          inventory,
          <ColorTextObservation>[
            // The section label left of the first cell; before T402 this was
            // taken by the first checkbox and shifted the whole row by one.
            _observation('Zahlungsart', _leftOf(first.rect, 'Zahlungsart')),
            _observation('Barzahlung', _rightOf(first.rect, 'Barzahlung')),
            _observation('Überweisung', _rightOf(second.rect, 'Überweisung')),
            _observation('Lastschrift', _rightOf(third.rect, 'Lastschrift')),
          ],
        );

        expect(
          <String>[
            for (final ColorFieldAssignment field in result.fields)
              field.labelText!,
          ],
          <String>['Barzahlung', 'Überweisung', 'Lastschrift'],
        );
        for (final ColorFieldAssignment field in result.fields) {
          expect(field.labelPosition, ColorFieldLabelPosition.right);
          expect(field.proposedType, 'checkbox');
          expect(field.ambiguousLabel, isFalse, reason: field.id);
        }
        // OCR never creates a field: the ids are exactly the frozen inventory.
        expect(<String>[
          for (final ColorFieldAssignment field in result.fields) field.id,
        ], inputIds);
        expect(result.fields, hasLength(inventory.fields.length));
      },
    );

    test('an unlabelled checkbox keeps its geometry type and id', () {
      final ColorFieldInventory inventory = _inventory(_checkboxPage());
      final ColorFieldCandidate field = _onlyCheckbox(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        const <ColorTextObservation>[],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      expect(assignment.id, field.id);
      expect(assignment.labelText, isNull);
      expect(assignment.proposedType, 'checkbox');
      expect(result.untypedCount, 0);
    });

    test('a left label outranks above and below labels', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Vorname', _aboveOf(field.rect, 'Vorname')),
          _observation('Nachname', _belowOf(field.rect, 'Nachname')),
          _observation('Name', _leftOf(field.rect, 'Name')),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      expect(assignment.labelText, 'Name');
      expect(assignment.labelPosition, ColorFieldLabelPosition.left);
      expect(assignment.ambiguousLabel, isFalse);
    });

    test('an above label without column alignment is not assigned', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final DisplayRect misaligned = DisplayRect(
        x: 0,
        y: field.rect.y - 30,
        width: 60,
        height: 10,
      );
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[_observation('Name', misaligned)],
      );

      expect(result.fields.single.labelText, isNull);
      expect(result.fields.single.ambiguousLabel, isFalse);
    });

    test('assigns a below label and prefers above over below', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);

      final ColorFieldAssignment below = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Unterschrift', _belowOf(field.rect, 'Unterschrift')),
        ],
      ).fields.single;
      expect(below.labelText, 'Unterschrift');
      expect(below.labelPosition, ColorFieldLabelPosition.below);
      expect(below.proposedType, 'signature');
      expect(below.addedCues, contains('label_below'));

      final ColorFieldAssignment both = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Betrag', _aboveOf(field.rect, 'Betrag')),
          _observation('Unterschrift', _belowOf(field.rect, 'Unterschrift')),
        ],
      ).fields.single;
      expect(both.labelPosition, ColorFieldLabelPosition.above);
      expect(both.labelText, 'Betrag');
    });

    test('a low-confidence label is not credible', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Name', _leftOf(field.rect, 'Name'), confidence: 0.4),
        ],
      );

      expect(result.fields.single.labelText, isNull);
      expect(result.fields.single.proposedType, isNull);
    });

    test('a bare date mask is evidence, not a label', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('TT.MM.JJJJ', _leftOf(field.rect, 'TT.MM.JJJJ')),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      // Removing the bare-mask filter would attach `TT.MM.JJJJ` as a left
      // label and add the alignment cue.
      expect(assignment.labelText, isNull);
      expect(assignment.labelPosition, isNull);
      expect(assignment.addedCues, isNot(contains('ocr_alignment_right')));
      // The mask is still the field's own row evidence (T389H parity).
      expect(assignment.proposedType, 'date');
      expect(assignment.addedCues, contains('date_context'));
    });

    test('field content is never a label', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      // A tight OCR box in the 2 pt row-tolerance band with its centre inside
      // the field. Without the field-content filter the classifier would accept
      // it as an above label.
      final DisplayRect content = DisplayRect(
        x: field.rect.x + field.rect.width * 0.2,
        y: field.rect.y - 1.5,
        width: field.rect.width * 0.6,
        height: 3.4,
      );
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[_observation('Betrag', content)],
      );

      expect(result.fields.single.labelText, isNull);
      expect(result.fields.single.proposedType, isNull);
    });
  });

  group('label ownership', () {
    test('a left label on the own row outranks a higher-scoring above label', () {
      final _Page page = _Page()
        ..fillRectPt(300, 100, 150, 20, _white)
        ..fillRectPt(100, 130, 150, 20, _white);
      final ColorFieldInventory inventory = _inventory(page);
      expect(inventory.fields, hasLength(2));
      final ColorFieldCandidate ownRow = inventory.fields[0];
      final ColorFieldCandidate lower = inventory.fields[1];
      expect(ownRow.rect.y, lessThan(lower.rect.y));
      // The same observation is `ownRow`'s left label (20 pt gap) and
      // `lower`'s above label (closer, so a higher score). The documented rank
      // is position-primary: the left claim wins.
      final DisplayRect shared = DisplayRect(
        x: lower.rect.x,
        y: ownRow.rect.y + ownRow.rect.height / 2 - 4,
        width: ownRow.rect.x - 20 - lower.rect.x,
        height: 8,
      );
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[_observation('Name', shared)],
      );

      expect(result.fields[0].labelText, 'Name');
      expect(result.fields[0].labelPosition, ColorFieldLabelPosition.left);
      expect(result.fields[1].labelText, isNull);
    });
  });

  group('ambiguity', () {
    test('equal same-position labels are flagged and confidence is halved', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final DisplayRect labelRect = _leftOf(field.rect, 'Vorname');
      final ColorFieldTypingResult single = _assign(
        inventory,
        <ColorTextObservation>[_observation('Vorname', labelRect)],
      );
      final ColorFieldTypingResult duplicated = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Vorname', labelRect),
          _observation('Vorname', labelRect),
        ],
      );

      final ColorFieldAssignment assignment = duplicated.fields.single;
      expect(assignment.ambiguousLabel, isTrue);
      expect(assignment.labelText, 'Vorname');
      expect(assignment.proposedType, 'text');
      expect(
        assignment.assignmentConfidence,
        lessThan(single.fields.single.assignmentConfidence),
      );
      expect(
        assignment.assignmentConfidence,
        closeTo(single.fields.single.assignmentConfidence * 0.5, 1e-9),
      );
    });

    test('contradictory label semantics are flagged and stay conservative', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      // Equal width keeps the score equal; the semantics conflict.
      final DisplayRect first = _leftOf(field.rect, 'Geburtsdatum');
      final DisplayRect second = _leftOf(field.rect, 'Steuernummer');
      expect(first.width, second.width);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Geburtsdatum', first),
          _observation('Steuernummer', second),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      expect(assignment.ambiguousLabel, isTrue);
      expect(assignment.proposedType, 'text');
      expect(assignment.proposedType, isNot('date'));
      expect(assignment.proposedType, isNot('number'));
      expect(result.ambiguousCount, 1);
    });

    test('a third contradictory label in the same position is flagged', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Betrag', _leftOf(field.rect, 'Betrag')),
          _observation('Summe', _leftOf(field.rect, 'Summe', gapPt: 20)),
          _observation('Datum', _leftOf(field.rect, 'Datum', gapPt: 40)),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      // The top two labels are both `number`; only the third one (`date`)
      // contradicts them. A top-2-only check would miss it.
      expect(assignment.labelText, 'Betrag');
      expect(assignment.ambiguousLabel, isTrue);
      expect(assignment.proposedType, 'text');
    });

    test('a lower-priority contradicting label does not flag ambiguity', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Betrag', _leftOf(field.rect, 'Betrag')),
          _observation('Summe', _leftOf(field.rect, 'Summe', gapPt: 20)),
          _observation('Datum', _aboveOf(field.rect, 'Datum')),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      // Strict position priority owns the left labels; the heading above is
      // not a competitor (T402; before this rule the row became `text`).
      expect(assignment.labelText, 'Betrag');
      expect(assignment.labelPosition, ColorFieldLabelPosition.left);
      expect(assignment.ambiguousLabel, isFalse);
      expect(assignment.proposedType, 'number');
    });

    test('one label is not shared by two text fields', () {
      final ColorFieldInventory inventory = _inventory(_twoTextPage());
      expect(inventory.fields, hasLength(2));
      final ColorFieldCandidate first = inventory.fields[0];
      final ColorFieldCandidate second = inventory.fields[1];
      expect(second.rect.y, first.rect.y);
      final DisplayRect shared = DisplayRect(
        x: 150,
        y: first.rect.y - 8 - 10,
        width: 180,
        height: 10,
      );
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[_observation('Name', shared)],
      );

      expect(result.fields, hasLength(2));
      final int labeled = result.fields
          .where((ColorFieldAssignment field) => field.labelText != null)
          .length;
      expect(labeled, 1);
      expect(result.untypedCount, 1);
    });

    test('aligned checkboxes may share one label (documented group)', () {
      final ColorFieldInventory inventory = _inventory(_checkboxRowPage());
      expect(inventory.fields, hasLength(2));
      final ColorFieldCandidate first = inventory.fields[0];
      final DisplayRect shared = _leftOf(first.rect, 'Ja');
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[_observation('Ja', shared)],
      );

      expect(result.fields, hasLength(2));
      for (final ColorFieldAssignment assignment in result.fields) {
        expect(assignment.labelText, 'Ja', reason: assignment.id);
        expect(assignment.proposedType, 'checkbox', reason: assignment.id);
      }
    });
  });

  group('typing semantics', () {
    test('unmatched label text is text and no label stays untyped', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult unmatched = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Bemerkung', _leftOf(field.rect, 'Bemerkung')),
        ],
      );
      expect(unmatched.fields.single.proposedType, 'text');

      final ColorFieldTypingResult unlabeled = _assign(
        inventory,
        const <ColorTextObservation>[],
      );
      expect(unlabeled.fields.single.labelText, isNull);
      expect(unlabeled.fields.single.proposedType, isNull);
      expect(unlabeled.fields.single.addedCues, isEmpty);
      expect(unlabeled.untypedCount, 1);
    });

    test('checkbox geometry wins over label semantics', () {
      final ColorFieldInventory inventory = _inventory(_checkboxPage());
      final ColorFieldCandidate field = _onlyCheckbox(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Datum', _leftOf(field.rect, 'Datum')),
        ],
      );

      expect(result.fields.single.proposedType, 'checkbox');
    });

    test('Betrag in € stays number despite a contradicting row below', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      // `Barzahlung` sits on the next row (a lower-priority below label). It
      // must not compete with the owned left label (T402, sf-006 p0-betrag).
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Betrag in €', _leftOf(field.rect, 'Betrag in €')),
          _observation('Barzahlung', _belowOf(field.rect, 'Barzahlung')),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      expect(assignment.labelText, 'Betrag in €');
      expect(assignment.labelPosition, ColorFieldLabelPosition.left);
      expect(assignment.proposedType, 'number');
      expect(assignment.ambiguousLabel, isFalse);
      expect(assignment.addedCues, contains('keyword_betrag'));
      expect(assignment.addedCues, contains('numeric_context'));
    });

    test(
      'Unterschrift stays signature among checkbox labels above and notes',
      () {
        final ColorFieldInventory inventory = _inventory(_signaturePage());
        final ColorFieldCandidate field = _onlyText(inventory);
        final DisplayRect row = field.rect;
        final ColorFieldTypingResult result = _assign(
          inventory,
          <ColorTextObservation>[
            _observation('Unterschrift', _leftOf(row, 'Unterschrift')),
            // Checkbox row on the section above the signature block.
            for (int index = 0; index < 3; index++)
              _observation(
                <String>['Barzahlung', 'Überweisung', 'Lastschrift'][index],
                DisplayRect(
                  x: row.x + index * 60,
                  y: row.y - 8 - 10,
                  width: 58,
                  height: 10,
                ),
              ),
            // Notes block on the next section below.
            _observation(
              'Dieses Dokument ist ein synthetisches Testformular.',
              _belowOf(
                row,
                'Dieses Dokument ist ein synthetisches Testformular.',
              ),
            ),
          ],
        );

        final ColorFieldAssignment assignment = result.fields.single;
        expect(assignment.labelText, 'Unterschrift');
        expect(assignment.proposedType, 'signature');
        expect(assignment.proposedType, isNot('text'));
        expect(assignment.ambiguousLabel, isFalse);
        expect(assignment.addedCues, contains('keyword_unterschrift'));
      },
    );

    test('a tall neutral field is multiline by the §3.2 geometry rule', () {
      final ColorFieldInventory inventory = _inventory(_tallTextPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Bemerkung', _leftOf(field.rect, 'Bemerkung')),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      expect(assignment.labelText, 'Bemerkung');
      expect(assignment.proposedType, 'multiline');
      expect(assignment.ambiguousLabel, isFalse);
    });

    test('a keyword class outranks the multiline geometry', () {
      ColorFieldTypingResult assignTall(String label) {
        final ColorFieldInventory inventory = _inventory(_tallTextPage());
        final ColorFieldCandidate field = _onlyText(inventory);
        return _assign(inventory, <ColorTextObservation>[
          _observation(label, _leftOf(field.rect, label)),
        ]);
      }

      expect(assignTall('Betrag').fields.single.proposedType, 'number');
      expect(
        assignTall('Unterschrift').fields.single.proposedType,
        'signature',
      );
      expect(assignTall('Datum').fields.single.proposedType, 'date');
      expect(assignTall('PLZ').fields.single.proposedType, 'text');
    });

    test('signature, number, numeric text and date guards', () {
      ColorFieldTypingResult assignLabel(String label) {
        final ColorFieldInventory inventory = _inventory(_textPage());
        final ColorFieldCandidate field = _onlyText(inventory);
        return _assign(inventory, <ColorTextObservation>[
          _observation(label, _leftOf(field.rect, label)),
        ]);
      }

      expect(
        assignLabel('Unterschrift').fields.single.proposedType,
        'signature',
      );
      expect(assignLabel('IBAN').fields.single.proposedType, 'number');
      expect(assignLabel('PLZ').fields.single.proposedType, 'text');
      expect(assignLabel('Monat Datum').fields.single.proposedType, 'text');
    });

    test('a keyword class outranks the own date mask', () {
      ColorFieldTypingResult assignMasked(String label) {
        final ColorFieldInventory inventory = _inventory(_textPage());
        final ColorFieldCandidate field = _onlyText(inventory);
        // A credible mask in another column of the field's own row: row-band
        // evidence (§3.2 step 4), never a label.
        final DisplayRect ownRowMask = DisplayRect(
          x: field.rect.x + field.rect.width + 6,
          y: field.rect.y + (field.rect.height - 8) / 2,
          width: 70,
          height: 8,
        );
        return _assign(inventory, <ColorTextObservation>[
          _observation(label, _leftOf(field.rect, label)),
          _observation('TT.MM.JJJJ', ownRowMask),
        ]);
      }

      final ColorFieldAssignment betrag = assignMasked('Betrag').fields.single;
      expect(betrag.proposedType, 'number');
      expect(betrag.addedCues, contains('keyword_betrag'));
      expect(betrag.addedCues, contains('numeric_context'));
      expect(betrag.addedCues, contains('date_context'));

      expect(
        assignMasked('Unterschrift').fields.single.proposedType,
        'signature',
      );
      final ColorFieldAssignment plz = assignMasked('PLZ').fields.single;
      expect(plz.proposedType, 'text');
      expect(plz.addedCues, contains('date_context'));

      expect(assignMasked('Datum').fields.single.proposedType, 'date');
      expect(assignMasked('Monat').fields.single.proposedType, 'text');
    });

    test('a mask-only field is typed date with date_context', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);

      // The mask is the field's only printed evidence, on its own row.
      final DisplayRect ownRow = DisplayRect(
        x: field.rect.x + field.rect.width + 6,
        y: field.rect.y + (field.rect.height - 8) / 2,
        width: 70,
        height: 8,
      );
      final ColorFieldAssignment onRow = _assign(
        inventory,
        <ColorTextObservation>[_observation('TT.MM.JJJJ', ownRow)],
      ).fields.single;
      expect(onRow.proposedType, 'date');
      expect(onRow.labelText, isNull);
      expect(onRow.addedCues, contains('date_context'));

      // The mask is the field's only printed label above its column.
      final ColorFieldAssignment above = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('TT.MM.JJJJ', _aboveOf(field.rect, 'TT.MM.JJJJ')),
        ],
      ).fields.single;
      expect(above.proposedType, 'date');
      expect(above.labelText, isNull);
      expect(above.addedCues, contains('date_context'));

      // No label and no mask evidence stays untyped.
      final ColorFieldAssignment none = _assign(
        inventory,
        const <ColorTextObservation>[],
      ).fields.single;
      expect(none.proposedType, isNull);
      expect(none.addedCues, isEmpty);
    });
  });

  group('invariants', () {
    test('OCR observations never create, remove, move or merge fields', () {
      final ColorFieldInventory inventory = _inventory(_twoTextPage());
      final List<String> inputIds = <String>[
        for (final ColorFieldCandidate field in inventory.fields) field.id,
      ];
      final List<DisplayRect> inputRects = <DisplayRect>[
        for (final ColorFieldCandidate field in inventory.fields) field.rect,
      ];
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Name', _leftOf(inventory.fields[0].rect, 'Name')),
          _observation(
            'Hinweis',
            DisplayRect(x: 50, y: 600, width: 90, height: 12),
          ),
          _observation(
            'Fussnote',
            DisplayRect(x: 400, y: 700, width: 80, height: 12),
          ),
        ],
      );

      expect(result.fields, hasLength(inventory.fields.length));
      expect(<String>[
        for (final ColorFieldAssignment field in result.fields) field.id,
      ], inputIds);
      expect(<DisplayRect>[
        for (final ColorFieldAssignment field in result.fields) field.rect,
      ], inputRects);
      final Set<DisplayRect> uniqueRects = <DisplayRect>{
        for (final ColorFieldAssignment field in result.fields) field.rect,
      };
      expect(uniqueRects, hasLength(result.fields.length));
    });

    test('ids are stable and the page index is preserved', () {
      final ColorFieldInventory inventory = _inventory(
        _twoTextPage(),
        pageIndex: 3,
      );
      final List<String> ids = <String>[
        for (final ColorFieldCandidate field in inventory.fields) field.id,
      ];
      final ColorFieldTypingResult result = _assign(
        inventory,
        const <ColorTextObservation>[],
        config: const ColorFieldTypingConfig(colorPathEnabled: true),
      );

      expect(result.pageIndex, 3);
      expect(<String>[
        for (final ColorFieldAssignment field in result.fields) field.id,
      ], ids);
      for (final ColorFieldAssignment field in result.fields) {
        expect(field.pageIndex, 3);
        expect(ids, contains(field.id));
      }
      expect(inventory.fields.map((ColorFieldCandidate f) => f.id), ids);
    });

    test('assignment is deterministic and the inputs are untouched', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final List<ColorTextObservation> observations = <ColorTextObservation>[
        _observation('Vorname', _leftOf(field.rect, 'Vorname')),
        _observation('Name', _aboveOf(field.rect, 'Name')),
        _observation('Betrag', _aboveOf(field.rect, 'Betrag')),
      ];
      final List<DisplayRect> rectsBefore = <DisplayRect>[
        for (final ColorTextObservation observation in observations)
          observation.rect,
      ];
      final List<String> textsBefore = <String>[
        for (final ColorTextObservation observation in observations)
          observation.text,
      ];

      final Map<String, Object?> first = _assign(
        inventory,
        observations,
      ).toJson();
      final Map<String, Object?> second = _assign(
        inventory,
        observations,
      ).toJson();
      final Map<String, Object?> reversed = _assign(
        inventory,
        observations.reversed.toList(),
      ).toJson();

      expect(second, first);
      expect(reversed, first);
      expect(<DisplayRect>[
        for (final ColorTextObservation observation in observations)
          observation.rect,
      ], rectsBefore);
      expect(<String>[
        for (final ColorTextObservation observation in observations)
          observation.text,
      ], textsBefore);
      final ColorFieldTypingResult result = _assign(inventory, observations);
      expect(
        () => result.fields.add(result.fields.first),
        throwsUnsupportedError,
      );
    });

    test('the checkbox orientation assignment is order-independent', () {
      final ColorFieldInventory inventory = _inventory(_checkboxRow3Page());
      final ColorFieldCandidate first = inventory.fields[0];
      final ColorFieldCandidate second = inventory.fields[1];
      final ColorFieldCandidate third = inventory.fields[2];
      final List<ColorTextObservation> observations = <ColorTextObservation>[
        _observation('Zahlungsart', _leftOf(first.rect, 'Zahlungsart')),
        _observation('Barzahlung', _rightOf(first.rect, 'Barzahlung')),
        _observation('Überweisung', _rightOf(second.rect, 'Überweisung')),
        _observation('Lastschrift', _rightOf(third.rect, 'Lastschrift')),
      ];

      final Map<String, Object?> firstRun = _assign(
        inventory,
        observations,
      ).toJson();
      final Map<String, Object?> secondRun = _assign(
        inventory,
        observations,
      ).toJson();
      final Map<String, Object?> reversed = _assign(
        inventory,
        observations.reversed.toList(),
      ).toJson();

      expect(secondRun, firstRun);
      expect(reversed, firstRun);
    });

    test('invalid observations fail content-free', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      const String secret = 'GeheimerLabeltext';

      _expectContentFreeArgumentError(
        () => ColorTextObservation(
          pageIndex: 0,
          rect: DisplayRect(x: 10, y: 10, width: 40, height: 8),
          text: secret,
          confidence: double.nan,
        ),
        secret: secret,
      );
      _expectContentFreeArgumentError(
        () => _assign(inventory, <ColorTextObservation>[
          ColorTextObservation(
            pageIndex: 0,
            rect: DisplayRect(x: 10, y: 10, width: 40, height: 8),
            text: secret,
            confidence: 1.5,
          ),
        ]),
        secret: secret,
      );
      _expectContentFreeArgumentError(
        () => _assign(inventory, <ColorTextObservation>[
          _observation(
            secret,
            DisplayRect(x: 600, y: 10, width: 40, height: 8),
          ),
        ]),
        secret: secret,
      );
      _expectContentFreeArgumentError(
        () => _assign(inventory, <ColorTextObservation>[
          _observation(
            secret,
            DisplayRect(x: 10, y: 10, width: 40, height: 8),
            pageIndex: 1,
          ),
        ]),
        secret: secret,
      );
    });
  });

  group('#335 own-label date mask', () {
    test('a neighbouring date mask does not type Vorname or Geburtsort', () {
      final _Page page = _Page()
        ..fillRectPt(300, 100, 150, 20, _white)
        ..fillRectPt(300, 130, 150, 20, _white)
        ..fillRectPt(300, 170, 150, 20, _white)
        ..fillRectPt(300, 240, 150, 20, _white);
      final ColorFieldInventory inventory = _inventory(page);
      expect(inventory.fields, hasLength(4));
      final ColorFieldCandidate vorname = inventory.fields[0];
      final ColorFieldCandidate middle = inventory.fields[1];
      final ColorFieldCandidate geburtsort = inventory.fields[2];
      final ColorFieldCandidate geburtsdatum = inventory.fields[3];

      final ColorTextObservation mask = _observation(
        'TT.MM.JJJJ',
        DisplayRect(x: 210, y: middle.rect.y + 6, width: 70, height: 8),
      );
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Vorname', _leftOf(vorname.rect, 'Vorname')),
          _observation('Angabe', _leftOf(middle.rect, 'Angabe')),
          _observation('Geburtsort', _leftOf(geburtsort.rect, 'Geburtsort')),
          _observation(
            'Geburtsdatum',
            _leftOf(geburtsdatum.rect, 'Geburtsdatum'),
          ),
          mask,
        ],
      );

      expect(result.fields[0].proposedType, 'text', reason: 'Vorname');
      expect(result.fields[2].proposedType, 'text', reason: 'Geburtsort');
      expect(result.fields[0].proposedType, isNot('date'));
      expect(result.fields[2].proposedType, isNot('date'));
      expect(result.fields[1].proposedType, 'date');
      expect(result.fields[1].addedCues, contains('date_context'));
      expect(result.fields[3].proposedType, 'date');
    });

    test('the own-label date rule is unchanged beside a tall block', () {
      final ColorFieldInventory inventory = _inventory(_dateBlockPage());
      expect(inventory.fields, hasLength(3));
      final ColorFieldCandidate vorname = inventory.fields[0];
      final ColorFieldCandidate geburtsdatum = inventory.fields[1];
      final DisplayRect ownRowMask = DisplayRect(
        x: geburtsdatum.rect.x + geburtsdatum.rect.width + 6,
        y: geburtsdatum.rect.y + (geburtsdatum.rect.height - 10) / 2,
        width: 70,
        height: 10,
      );
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Vorname', _leftOf(vorname.rect, 'Vorname')),
          _observation(
            'Geburtsdatum',
            _leftOf(geburtsdatum.rect, 'Geburtsdatum'),
          ),
          _observation('TT.MM.JJJJ', ownRowMask),
        ],
      );

      // The mask types only its own row; the neighbouring field stays text and
      // the unlabelled tall block stays untyped (no hallucinated multiline).
      expect(result.fields[0].proposedType, 'text');
      expect(result.fields[1].proposedType, 'date');
      expect(result.fields[1].addedCues, contains('date_context'));
      expect(result.fields[2].proposedType, isNull);
    });

    test('a mask inside the own label text types date', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation(
            'Datum TT.MM.JJJJ',
            _leftOf(field.rect, 'Datum TT.MM.JJJJ'),
          ),
        ],
      );

      expect(result.fields.single.proposedType, 'date');
      expect(result.fields.single.addedCues, contains('date_context'));
    });

    test('a mask on the own label line counts only over the field column', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final DisplayRect label = _aboveOf(field.rect, 'Angabe');

      // The mask shares the neutral label's line and covers the field column.
      final ColorFieldAssignment overColumn = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Angabe', label),
          _observation(
            'TT.MM.JJJJ',
            DisplayRect(
              x: field.rect.x + field.rect.width * 0.7,
              y: label.y,
              width: 60,
              height: label.height,
            ),
          ),
        ],
      ).fields.single;
      expect(overColumn.labelText, 'Angabe');
      expect(overColumn.proposedType, 'date');
      expect(overColumn.addedCues, contains('date_context'));

      // The same line, but the mask does not cover the field column.
      final ColorFieldAssignment beside = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Angabe', label),
          _observation(
            'TT.MM.JJJJ',
            DisplayRect(x: 10, y: label.y, width: 60, height: label.height),
          ),
        ],
      ).fields.single;
      expect(beside.labelText, 'Angabe');
      expect(beside.proposedType, 'text');
      expect(beside.addedCues, isNot(contains('date_context')));
    });

    test('a below-threshold mask does not type a field as date', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final DisplayRect ownRowMask = DisplayRect(
        x: field.rect.x + field.rect.width + 6,
        y: field.rect.y + (field.rect.height - 8) / 2,
        width: 70,
        height: 8,
      );
      final ColorFieldTypingResult result = _assign(
        inventory,
        <ColorTextObservation>[
          _observation('Name', _leftOf(field.rect, 'Name')),
          _observation('TT.MM.JJJJ', ownRowMask, confidence: 0.4),
        ],
      );

      expect(result.fields.single.proposedType, 'text');
      expect(result.fields.single.addedCues, isNot(contains('date_context')));
    });
  });

  group('suitability and fallback data', () {
    test('applicable page with the switch on uses the colour path', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorTypingPlan plan = ColorFieldTyping.plan(
        inventory: inventory,
        config: ColorFieldTypingConfig.enabled,
      );

      expect(plan.path, ColorTypingPath.colorMask);
      expect(plan.usesColorMask, isTrue);
      expect(plan.fallsBackToExisting, isFalse);
      expect(plan.reason, ColorTypingFallbackReason.none);
      expect(plan.nativePdfFieldsPrimary, isFalse);
      // Policy flag: colour suggestions are additive even without native
      // fields, so `false` can never be read as "may overwrite".
      expect(plan.colorSuggestionsAdditive, isTrue);
    });

    test('monochrome page falls back to the existing path', () {
      final ColorFieldInventory inventory = _inventory(
        _Page(background: _white),
      );
      expect(inventory.isApplicable, isFalse);
      final ColorTypingPlan plan = ColorFieldTyping.plan(
        inventory: inventory,
        config: ColorFieldTypingConfig.enabled,
      );

      expect(plan.path, ColorTypingPath.existing);
      expect(plan.reason, ColorTypingFallbackReason.monochrome);
      expect(plan.colorSuggestionsAdditive, isTrue);
    });

    test('monochrome is reported before the disabled switch', () {
      final ColorFieldInventory inventory = _inventory(
        _Page(background: _white),
      );
      final ColorTypingPlan plan = ColorFieldTyping.plan(inventory: inventory);

      expect(plan.path, ColorTypingPath.existing);
      expect(plan.reason, ColorTypingFallbackReason.monochrome);
    });

    test('an applicable page without candidates reports noFieldCandidates', () {
      final ColorFieldInventory inventory = _inventory(_Page());
      expect(inventory.isApplicable, isTrue);
      expect(inventory.fields, isEmpty);
      final ColorTypingPlan plan = ColorFieldTyping.plan(
        inventory: inventory,
        config: ColorFieldTypingConfig.enabled,
      );

      expect(plan.path, ColorTypingPath.existing);
      expect(plan.reason, ColorTypingFallbackReason.noFieldCandidates);
    });

    test('competing background panels report mixedBackground', () {
      final _Page page = _Page()
        ..fillRectPt(0, 0, _pageWidthPt, 420, <int>[16, 16, 120]);
      final ColorFieldInventory inventory = _inventory(page);
      expect(inventory.isApplicable, isFalse);
      expect(inventory.assessment.reason, ColorFieldPageReason.mixedBackground);
      final ColorTypingPlan plan = ColorFieldTyping.plan(
        inventory: inventory,
        config: ColorFieldTypingConfig.enabled,
      );

      expect(plan.path, ColorTypingPath.existing);
      expect(plan.reason, ColorTypingFallbackReason.mixedBackground);
    });

    test('a coloured logo on white paper reports lowBackgroundSupport', () {
      final _Page page = _Page(background: _white)
        ..fillRectPt(40, 40, 120, 40, _ocher);
      final ColorFieldInventory inventory = _inventory(page);
      expect(inventory.isApplicable, isFalse);
      expect(
        inventory.assessment.reason,
        ColorFieldPageReason.lowBackgroundSupport,
      );
      final ColorTypingPlan plan = ColorFieldTyping.plan(
        inventory: inventory,
        config: ColorFieldTypingConfig.enabled,
      );

      expect(plan.path, ColorTypingPath.existing);
      expect(plan.reason, ColorTypingFallbackReason.lowBackgroundSupport);
    });

    test('the non-default switch reports disabled', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorTypingPlan plan = ColorFieldTyping.plan(inventory: inventory);

      expect(plan.path, ColorTypingPath.existing);
      expect(plan.reason, ColorTypingFallbackReason.disabled);
      final ColorFieldTypingResult result = ColorFieldTyping.assign(
        inventory: inventory,
        observations: const <ColorTextObservation>[],
      );
      expect(result.plan.path, ColorTypingPath.existing);
      expect(result.plan.reason, ColorTypingFallbackReason.disabled);
    });

    test('the disabled switch gates the assignments themselves', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorFieldCandidate field = _onlyText(inventory);
      final ColorFieldTypingResult result = ColorFieldTyping.assign(
        inventory: inventory,
        observations: <ColorTextObservation>[
          _observation('Betrag', _leftOf(field.rect, 'Betrag')),
        ],
      );

      final ColorFieldAssignment assignment = result.fields.single;
      expect(assignment.id, field.id);
      expect(assignment.labelText, isNull);
      expect(assignment.proposedType, isNull);
      expect(assignment.addedCues, isEmpty);
      expect(result.untypedCount, 1);
      expect(result.plan.reason, ColorTypingFallbackReason.disabled);
    });

    test('native PDF fields stay primary and colour suggestions additive', () {
      final ColorFieldInventory inventory = _inventory(_textPage());
      final ColorTypingPlan plan = ColorFieldTyping.plan(
        inventory: inventory,
        config: ColorFieldTypingConfig.enabled,
        nativePdfFieldsPresent: true,
      );

      expect(plan.path, ColorTypingPath.colorMask);
      expect(plan.nativePdfFieldsPrimary, isTrue);
      expect(plan.colorSuggestionsAdditive, isTrue);
    });
  });
}
