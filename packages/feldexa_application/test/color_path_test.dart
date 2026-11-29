// ignore_for_file: implementation_imports

// T389E host tests for the additive colour-path composition and fallback gate.
//
// These are host-VM tests (evidence class NONE). They pin:
//   * the production switch: with `colorPathEnabled == false` no PASS A/B/C
//     work happens and the existing suggestion maps are returned unchanged;
//   * the suitability fallback: monochrome, low background support, and an
//     applicable page with no candidates keep the existing path;
//   * PASS A -> PASS B -> PASS C composition with injected existing OCR text:
//     typed colour suggestions, a built mask, a colour plan;
//   * the explicit dedupe: a colour suggestion replaces its covered heuristic
//     suggestion, native PDF field rectangles suppress both origins, no two
//     merged suggestions describe the same field, ids stay contiguous and
//     deterministic;
//   * content-free error paths.

@TestOn('vm')
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:feldexa_application/src/recognition/color_path.dart';
import 'package:feldexa_recognition/src/color_field_inventory.dart';
import 'package:feldexa_recognition/src/color_field_typing.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart';
import 'package:feldexa_recognition/src/page_analysis.dart';
import 'package:feldexa_recognition/src/suggestion_schema.dart';
import 'package:feldexa_recognition/src/type_inference.dart';
import 'package:flutter_test/flutter_test.dart';

const double _pageWidthPt = 595.28;
const double _pageHeightPt = 841.89;
const String _analysisRunId = '22222222-2222-4222-8222-222222222222';
const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];

/// A synthetic upright RGBA page at 150 DPI.
final class _Page {
  _Page({List<int> background = _ocher})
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

_Page _textPage() => _Page()..fillRectPt(100, 100, 200, 20, _white);

_Page _twoTextPage() => _Page()
  ..fillRectPt(100, 160, 120, 20, _white)
  ..fillRectPt(260, 160, 120, 20, _white);

_Page _checkboxPage() => _Page()..fillRectPt(100, 220, 10, 10, _white);

_Page _monochromePage() => _Page(background: _white);

_Page _lowSupportPage() =>
    _Page(background: _white)..fillRectPt(40, 40, 24, 24, _ocher);

_Page _emptyApplicablePage() => _Page();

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

ColorFieldInventory _inventory(_Page page) {
  return ColorFieldInventoryBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    pageIndex: 0,
  );
}

LabelObservation _label(String text, DisplayRect rect) {
  return LabelObservation(text: text, rect: rect, ocrConfidence: 0.95);
}

ColorPathPageResult _compose({
  required _Page page,
  List<LabelObservation> observations = const <LabelObservation>[],
  List<Map<String, Object?>> existing = const <Map<String, Object?>>[],
  List<DisplayRect> native = const <DisplayRect>[],
  bool enabled = true,
  bool ocrUsed = true,
  Uint8List? rgba,
}) {
  return ColorPathComposition.compose(
    rgba: rgba ?? page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: _pageWidthPt,
    pageHeightPt: _pageHeightPt,
    pageIndex: 0,
    observations: observations,
    ocrUsed: ocrUsed,
    existingSuggestions: existing,
    nativePdfFields: native,
    typingConfig: enabled
        ? ColorFieldTypingConfig.enabled
        : ColorFieldTypingConfig.production,
  );
}

Map<String, Object?> _suggestion({
  required String id,
  required DisplayRect rect,
  String proposedType = 'text',
  String? labelText = 'Alt',
  double confidence = 0.5,
  List<String> cues = const <String>['whitespace'],
}) {
  return <String, Object?>{
    'id': id,
    'pageIndex': 0,
    'rect': <String, Object?>{
      'x': rect.x,
      'y': rect.y,
      'width': rect.width,
      'height': rect.height,
    },
    'proposedType': proposedType,
    'confidence': confidence,
    'uncertainty': 1.0 - confidence,
    'labelText': labelText,
    'evidence': <String, Object?>{
      'cues': cues,
      'cueAgreement': 1,
      'skewDegrees': 0.0,
      'contrast': 'normal',
      'ocrUsed': true,
    },
    'conflictsWith': const <String>[],
    'resolution': 'unresolved',
  };
}

Map<String, Object?> _rectOf(Map<String, Object?> suggestion) {
  return suggestion['rect']! as Map<String, Object?>;
}

double _iou(Map<String, Object?> first, Map<String, Object?> second) {
  final Map<String, Object?> a = _rectOf(first);
  final Map<String, Object?> b = _rectOf(second);
  final double left = math.max(a['x']! as double, b['x']! as double);
  final double top = math.max(a['y']! as double, b['y']! as double);
  final double right = math.min(
    (a['x']! as double) + (a['width']! as double),
    (b['x']! as double) + (b['width']! as double),
  );
  final double bottom = math.min(
    (a['y']! as double) + (a['height']! as double),
    (b['y']! as double) + (b['height']! as double),
  );
  if (right <= left || bottom <= top) {
    return 0;
  }
  final double intersection = (right - left) * (bottom - top);
  final double union =
      (a['width']! as double) * (a['height']! as double) +
      (b['width']! as double) * (b['height']! as double) -
      intersection;
  return intersection / union;
}

void _expectNoDuplicates(List<Map<String, Object?>> suggestions) {
  for (int first = 0; first < suggestions.length; first++) {
    for (int second = first + 1; second < suggestions.length; second++) {
      expect(
        _iou(suggestions[first], suggestions[second]),
        lessThan(0.5),
        reason: 'two merged suggestions must not describe one field',
      );
    }
  }
}

/// Wraps the merged maps in the real T057 envelope validator.
void _expectValidEnvelope(List<Map<String, Object?>> suggestions) {
  final FieldSuggestionSet set = FieldSuggestionSet(
    pageIndex: 0,
    analysisRunId: _analysisRunId,
    pageSizePt: PageDisplaySize(_pageWidthPt, _pageHeightPt),
    status: FieldSuggestionSet.statusComplete,
    suggestions: suggestions,
    evidenceClass: 'simulated',
  );
  expect(set.suggestions, hasLength(suggestions.length));
}

void main() {
  test('the disabled switch returns the existing suggestions unchanged', () {
    final _Page page = _textPage();
    final DisplayRect field = _inventory(page).fields.single.rect;
    final List<Map<String, Object?>> existing = <Map<String, Object?>>[
      _suggestion(id: 's_p0_0001', rect: field),
    ];

    final ColorPathPageResult result = _compose(
      page: page,
      existing: existing,
      // A disabled switch must not validate or touch the colour inputs.
      rgba: Uint8List(0),
      enabled: false,
    );

    expect(result.plan.path, ColorTypingPath.existing);
    expect(result.plan.reason, ColorTypingFallbackReason.disabled);
    expect(result.plan.nativePdfFieldsPrimary, isFalse);
    expect(result.plan.colorSuggestionsAdditive, isTrue);
    expect(result.inventory, isNull);
    expect(result.mask, isNull);
    expect(result.typing, isNull);
    expect(result.colorSuggestions, isEmpty);
    expect(result.colorSuggestionIds, isEmpty);
    expect(
      SuggestionSchema.canonicalJson(result.suggestions),
      SuggestionSchema.canonicalJson(existing),
    );
  });

  test('a monochrome page falls back to the existing path', () {
    final ColorPathPageResult result = _compose(
      page: _monochromePage(),
      existing: <Map<String, Object?>>[
        _suggestion(
          id: 's_p0_0001',
          rect: DisplayRect(x: 40, y: 40, width: 100, height: 12),
        ),
      ],
    );

    expect(result.plan.path, ColorTypingPath.existing);
    expect(result.plan.reason, ColorTypingFallbackReason.monochrome);
    expect(result.inventory, isNotNull);
    expect(result.mask, isNull);
    expect(result.typing, isNull);
    expect(result.colorSuggestions, isEmpty);
    expect(result.suggestions, hasLength(1));
    expect(result.suggestions.single['id'], 's_p0_0001');
  });

  test(
    'a weakly supported colour page falls back as low background support',
    () {
      final ColorPathPageResult result = _compose(page: _lowSupportPage());

      expect(result.plan.path, ColorTypingPath.existing);
      expect(
        result.plan.reason,
        ColorTypingFallbackReason.lowBackgroundSupport,
      );
      expect(result.mask, isNull);
      expect(result.suggestions, isEmpty);
    },
  );

  test('an applicable page without candidates reports no field candidates', () {
    final ColorPathPageResult result = _compose(page: _emptyApplicablePage());

    expect(result.plan.path, ColorTypingPath.existing);
    expect(result.plan.reason, ColorTypingFallbackReason.noFieldCandidates);
    expect(result.mask, isNull);
    expect(result.suggestions, isEmpty);
  });

  test('an injected left label yields one typed colour suggestion', () {
    final _Page page = _textPage();
    final ColorFieldCandidate field = _inventory(page).fields.single;
    final LabelObservation label = _label('Name', _leftOf(field.rect, 'Name'));

    final ColorPathPageResult result = _compose(
      page: page,
      observations: <LabelObservation>[label],
    );

    expect(result.plan.path, ColorTypingPath.colorMask);
    expect(result.plan.reason, ColorTypingFallbackReason.none);
    expect(result.plan.usesColorMask, isTrue);
    expect(result.mask, isNotNull);
    expect(result.mask!.maskedFieldCount, 1);
    expect(result.colorSuggestions, hasLength(1));

    final Map<String, Object?> colour = result.colorSuggestions.single;
    expect(colour['proposedType'], 'text');
    expect(colour['labelText'], 'Name');
    final Map<String, Object?> evidence =
        colour['evidence']! as Map<String, Object?>;
    final List<String> cues = (evidence['cues']! as List<String>);
    expect(cues, contains('whitespace'));
    expect(cues, contains('keyword_name'));
    expect(cues, contains('ocr_alignment_right'));
    expect(evidence['cueAgreement'], greaterThanOrEqualTo(2));

    expect(result.suggestions, hasLength(1));
    expect(result.colorSuggestionIds, hasLength(1));
    expect(result.existingSuggestionIds, isEmpty);
    expect(result.replacedExistingCount, 0);
    _expectNoDuplicates(result.suggestions);
    _expectValidEnvelope(result.suggestions);
  });

  test('a Geburtsdatum label types the colour field as date', () {
    final _Page page = _textPage();
    final ColorFieldCandidate field = _inventory(page).fields.single;
    final ColorPathPageResult result = _compose(
      page: page,
      observations: <LabelObservation>[
        _label('Geburtsdatum', _leftOf(field.rect, 'Geburtsdatum')),
      ],
    );

    expect(result.colorSuggestions.single['proposedType'], 'date');
    expect(result.colorSuggestions.single['labelText'], 'Geburtsdatum');
    _expectValidEnvelope(result.suggestions);
  });

  test('a checkbox candidate is typed from its geometry', () {
    final _Page page = _checkboxPage();
    final ColorFieldCandidate field = _inventory(page).fields.single;
    final ColorPathPageResult result = _compose(
      page: page,
      observations: <LabelObservation>[_label('Ja', _leftOf(field.rect, 'Ja'))],
    );

    final Map<String, Object?> colour = result.colorSuggestions.single;
    expect(colour['proposedType'], 'checkbox');
    final List<String> cues =
        (colour['evidence']! as Map<String, Object?>)['cues']! as List<String>;
    expect(cues, contains('small_square'));
    _expectValidEnvelope(result.suggestions);
  });

  test('a colour suggestion replaces its covered heuristic suggestion', () {
    final _Page page = _textPage();
    final ColorFieldCandidate field = _inventory(page).fields.single;
    final DisplayRect far = DisplayRect(x: 100, y: 500, width: 120, height: 15);
    final ColorPathPageResult result = _compose(
      page: page,
      observations: <LabelObservation>[
        _label('Name', _leftOf(field.rect, 'Name')),
      ],
      existing: <Map<String, Object?>>[
        _suggestion(id: 's_p0_0001', rect: field.rect, labelText: 'Heuristik'),
        _suggestion(id: 's_p0_0002', rect: far, labelText: 'Weit'),
      ],
    );

    expect(result.replacedExistingCount, 1);
    expect(result.suggestions, hasLength(2));
    expect(result.colorSuggestionIds, hasLength(1));
    expect(result.existingSuggestionIds, hasLength(1));
    expect(
      <String>[...result.colorSuggestionIds, ...result.existingSuggestionIds],
      <String>['s_p0_0001', 's_p0_0002'],
    );
    // The colour suggestion is the covered field; the far heuristic survives.
    expect(result.suggestions.first['labelText'], 'Name');
    expect(result.suggestions.last['labelText'], 'Weit');
    _expectNoDuplicates(result.suggestions);
    _expectValidEnvelope(result.suggestions);
  });

  test('native PDF fields are primary and suppress both origins', () {
    final _Page page = _textPage();
    final ColorFieldCandidate field = _inventory(page).fields.single;
    final ColorPathPageResult result = _compose(
      page: page,
      observations: <LabelObservation>[
        _label('Name', _leftOf(field.rect, 'Name')),
      ],
      existing: <Map<String, Object?>>[
        _suggestion(id: 's_p0_0001', rect: field.rect),
      ],
      native: <DisplayRect>[field.rect],
    );

    expect(result.plan.path, ColorTypingPath.colorMask);
    expect(result.plan.nativePdfFieldsPrimary, isTrue);
    expect(result.plan.colorSuggestionsAdditive, isTrue);
    // The raw colour list still reports what PASS C found, but no suggestion
    // is emitted over the native field.
    expect(result.colorSuggestions, hasLength(1));
    expect(result.suggestions, isEmpty);
    expect(result.suppressedNativeCount, 2);
    expect(result.colorSuggestionIds, isEmpty);
    expect(result.existingSuggestionIds, isEmpty);
  });

  test('the merge is deterministic for shuffled observations', () {
    final _Page page = _twoTextPage();
    final List<ColorFieldCandidate> fields = _inventory(page).fields;
    final List<LabelObservation> labels = <LabelObservation>[
      _label('Name', _leftOf(fields[0].rect, 'Name')),
      _label('Vorname', _leftOf(fields[1].rect, 'Vorname')),
    ];

    final ColorPathPageResult first = _compose(
      page: page,
      observations: labels,
    );
    final ColorPathPageResult second = _compose(
      page: page,
      observations: labels.reversed.toList(),
    );

    expect(
      SuggestionSchema.canonicalJson(first.suggestions),
      SuggestionSchema.canonicalJson(second.suggestions),
    );
    expect(first.colorSuggestionIds, second.colorSuggestionIds);
    expect(first.suggestions, hasLength(2));
    _expectNoDuplicates(first.suggestions);
    _expectValidEnvelope(first.suggestions);
  });

  test('without OCR evidence a text candidate yields no colour suggestion', () {
    final _Page page = _textPage();
    final ColorPathPageResult result = _compose(page: page);

    expect(result.plan.path, ColorTypingPath.colorMask);
    expect(result.mask, isNotNull);
    expect(result.colorSuggestions, isEmpty);
    expect(result.suggestions, isEmpty);
    expect(result.colorSuggestionIds, isEmpty);
  });

  test('an observation outside the page fails content-free', () async {
    final _Page page = _textPage();
    const String secret = 'GEHEIM';
    final LabelObservation outside = LabelObservation(
      text: secret,
      rect: DisplayRect(x: _pageWidthPt - 5, y: 100, width: 20, height: 10),
      ocrConfidence: 0.9,
    );

    Object? error;
    try {
      _compose(page: page, observations: <LabelObservation>[outside]);
    } catch (caught) {
      error = caught;
    }
    expect(error, isA<ArgumentError>());
    expect(error.toString(), isNot(contains(secret)));
  });

  test('a native field outside the page fails content-free', () async {
    final _Page page = _textPage();
    Object? error;
    try {
      _compose(
        page: page,
        native: <DisplayRect>[
          DisplayRect(x: _pageWidthPt - 5, y: 100, width: 20, height: 10),
        ],
      );
    } catch (caught) {
      error = caught;
    }
    expect(error, isA<ArgumentError>());
  });

  test('an invalid RGBA buffer fails content-free', () async {
    final _Page page = _textPage();
    Object? error;
    try {
      _compose(page: page, rgba: Uint8List(12));
    } catch (caught) {
      error = caught;
    }
    expect(error, isA<ArgumentError>());
  });

  test('an unlabelled checkbox still carries its geometric type', () {
    final _Page page = _checkboxPage();
    final ColorPathPageResult result = _compose(page: page);

    expect(result.colorSuggestions, hasLength(1));
    expect(result.colorSuggestions.single['proposedType'], 'checkbox');
    _expectValidEnvelope(result.suggestions);
  });

  test('native field presence is reported even when the switch is off', () {
    final _Page page = _textPage();
    final ColorPathPageResult result = _compose(
      page: page,
      enabled: false,
      native: <DisplayRect>[
        DisplayRect(x: 100, y: 100, width: 200, height: 20),
      ],
    );

    expect(result.plan.reason, ColorTypingFallbackReason.disabled);
    expect(result.plan.nativePdfFieldsPrimary, isTrue);
    expect(result.plan.colorSuggestionsAdditive, isTrue);
  });
}
