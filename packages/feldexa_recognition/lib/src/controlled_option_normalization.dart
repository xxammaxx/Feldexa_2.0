// Controlled option normalization (research FEX-DE-09D variant E, ported).
//
// The OCR sometimes reads the answer option `ja` as the identifier-like forms
// `ia` / `ija`, fuses the printed checkbox glyph to the option (`Jja`, `O ja`)
// or appends a trailing private-use glyph (`ja <U+F034>`). This library maps
// exactly those controlled forms back to `ja`. It never rewrites any other
// text.
//
// The rule is deliberately narrow and evidence-bound:
//  * only a checkbox-kind candidate is considered;
//  * its frozen rectangle must be a small square (the real fixtures are
//    8.625 x 8.625 pt; the accepted class is 3 ... 24 pt with aspect <= 2);
//  * a same-row checkbox option neighbour with a non-empty option word must
//    exist (the real fixtures carry a same-row `nein`); row overlap tolerance
//    is 4 pt and the horizontal reach is 160 pt;
//  * the option form must pass the lexical gates: no digit, at most two
//    tokens, at most eight compact characters, and a closed target (`ja`).
//
// The raw observation is never replaced: [ControlledOptionResult.rawText] is
// the input text, and the typing keeps the pre-normalization label in
// `FieldAssignment.rawLabelText`. The taxonomy is the same closed set the
// research report reviewed: `ia`, `ija`, reviewed glyph prefixes and a trailing
// private-use glyph. There is no fuzzy matching and no form-specific
// vocabulary.
library;

import 'dart:math' as math;

import 'form_field_detector.dart' show FormFieldKind;
import 'geometry_detector.dart' show DisplayRect;

/// Accepted short side of an option square, in points.
const double _smallSquareMinPt = 3.0;

/// Accepted long side of an option square, in points.
const double _smallSquareMaxPt = 24.0;

/// Largest accepted square aspect ratio.
const double _smallSquareMaxAspect = 2.0;

/// Vertical tolerance for a same-row neighbour, in points.
const double _neighbourRowTolerancePt = 4.0;

/// Largest horizontal gap to a same-row neighbour, in points.
const double _neighbourHorizontalReachPt = 160.0;

/// Largest compact option form accepted by the lexical gate.
const int _maxOptionChars = 8;

/// OCR identifier confusions reviewed for the answer option `ja`.
const Map<String, String> _identifierConfusions = <String, String>{
  'ia': 'ja',
  'ija': 'ja',
};

/// Printed checkbox glyphs (the existing label normalizer's closed set) plus
/// the reviewed lower-case `j` fallback.
const Set<String> _glyphPrefixes = <String>{
  'O',
  'D',
  'U',
  'I',
  'J',
  'N',
  'n',
  '|',
  '\\',
  'j',
};

/// Punctuation that may surround an OCR option token.
const String _tokenStrip = ' .,;:!?()[]{}"\'`„“”';

/// Punctuation members as code points, for token trimming.
final Set<int> _tokenStripRunes = _tokenStrip.runes.toSet();

/// One same-row checkbox option used as evidence.
///
/// [label] is the neighbour's own option word (for example `nein`); [rect] is
/// the neighbour checkbox rectangle in page display-space points.
final class ControlledOptionNeighbour {
  /// Creates one same-row option neighbour.
  const ControlledOptionNeighbour({required this.label, required this.rect});

  /// The neighbour's option word.
  final String label;

  /// The neighbour checkbox rectangle.
  final DisplayRect rect;
}

/// Result of one controlled option normalization with its raw input kept.
final class ControlledOptionResult {
  const ControlledOptionResult._({
    required this.rawText,
    required this.normalizedText,
    required this.changed,
    required this.controlledChanged,
    required this.ruleId,
    required this.evidence,
  });

  /// The input label text, exactly as observed.
  final String rawText;

  /// The normalized label: `ja` when a controlled rule passed every gate,
  /// otherwise [rawText] unchanged.
  final String normalizedText;

  /// Whether [normalizedText] differs from [rawText].
  final bool changed;

  /// Whether a controlled option rule was applied. Always implies [changed] or
  /// that the input was already the target form.
  final bool controlledChanged;

  /// The applied rule id, or null when no rule passed the gates.
  final String? ruleId;

  /// Content-free geometric, lexical and gate evidence.
  final Map<String, Object?> evidence;

  /// A report-ready summary. The raw text is document content and is kept out
  /// of the evidence map.
  Map<String, Object?> toJson() => <String, Object?>{
    'normalizedText': normalizedText,
    'changed': changed,
    'controlledChanged': controlledChanged,
    'ruleId': ruleId,
    'evidence': evidence,
  };
}

/// Normalizes one OCR option label under the narrow variant-E evidence gates.
///
/// [text] is the label text the typing already cleaned with the existing label
/// normalizers. [fieldKind] and [fieldRect] are the frozen candidate's own kind
/// and rectangle. [sameRowOptions] are the other checkbox options on the page;
/// only a same-row neighbour within the documented reach counts.
///
/// The result always keeps [text] as [ControlledOptionResult.rawText]. A rule
/// is applied only when the field is a checkbox, its rectangle is a small
/// square, a same-row option neighbour exists and the lexical gates pass.
ControlledOptionResult normalizeControlledOption({
  required String text,
  required FormFieldKind fieldKind,
  required DisplayRect fieldRect,
  Iterable<ControlledOptionNeighbour> sameRowOptions =
      const <ControlledOptionNeighbour>[],
}) {
  final bool isCheckbox = fieldKind == FormFieldKind.checkbox;
  final bool smallSquare = _isSmallSquare(fieldRect);
  final bool sameRowOption = _hasSameRowOption(fieldRect, sameRowOptions);
  final bool hasDigit = _containsDigit(text);
  final _OptionTarget target = _optionTarget(text);
  final Map<String, Object?> gates = <String, Object?>{
    'fieldIsCheckbox': isCheckbox,
    'smallSquare': smallSquare,
    'sameRowOptionNeighbour': sameRowOption,
    'optionZone': smallSquare && sameRowOption,
    'targetPresent': target.target != null,
    'noDigits': !hasDigit,
  };
  final bool applied =
      isCheckbox &&
      smallSquare &&
      sameRowOption &&
      target.target != null &&
      !hasDigit;
  final String normalized = applied ? target.target! : text;

  final double shorter = math.min(fieldRect.width, fieldRect.height);
  final double longer = math.max(fieldRect.width, fieldRect.height);
  final double aspect = shorter > 0 ? longer / shorter : double.infinity;
  return ControlledOptionResult._(
    rawText: text,
    normalizedText: normalized,
    changed: normalized != text,
    controlledChanged: applied,
    ruleId: applied ? target.ruleId : null,
    evidence: <String, Object?>{
      'fieldType': fieldKind.name,
      'widthPt': fieldRect.width,
      'heightPt': fieldRect.height,
      'aspectRatio': aspect.isFinite ? aspect : null,
      'smallSquare': smallSquare,
      'sameRowOptionNeighbour': sameRowOption,
      'optionZone': smallSquare && sameRowOption,
      'targetOption': target.target,
      'targetPresent': target.target != null,
      'noDigits': !hasDigit,
      'gates': gates,
      ...target.evidence,
    },
  );
}

bool _isSmallSquare(DisplayRect rect) {
  final double shorter = math.min(rect.width, rect.height);
  final double longer = math.max(rect.width, rect.height);
  if (shorter <= 0) {
    return false;
  }
  return shorter >= _smallSquareMinPt &&
      longer <= _smallSquareMaxPt &&
      longer / shorter <= _smallSquareMaxAspect;
}

bool _hasSameRowOption(
  DisplayRect field,
  Iterable<ControlledOptionNeighbour> options,
) {
  final double fieldRight = field.x + field.width;
  final double fieldBottom = field.y + field.height;
  for (final ControlledOptionNeighbour option in options) {
    final String core = _tokenCore(option.label);
    if (core.runes.length < 2) {
      continue;
    }
    final double optionRight = option.rect.x + option.rect.width;
    final double optionBottom = option.rect.y + option.rect.height;
    final double verticalOverlap =
        math.min(fieldBottom, optionBottom) - math.max(field.y, option.rect.y);
    final double horizontalGap = math.max(
      0.0,
      math.max(field.x - optionRight, option.rect.x - fieldRight),
    );
    if (verticalOverlap >= -_neighbourRowTolerancePt &&
        horizontalGap <= _neighbourHorizontalReachPt) {
      return true;
    }
  }
  return false;
}

final class _OptionTarget {
  const _OptionTarget(this.target, this.ruleId, this.evidence);

  final String? target;
  final String? ruleId;
  final Map<String, Object?> evidence;
}

_OptionTarget _optionTarget(String text) {
  if (text.isEmpty) {
    return const _OptionTarget(null, null, <String, Object?>{
      'reason': 'empty',
    });
  }
  if (_containsDigit(text)) {
    return const _OptionTarget(null, null, <String, Object?>{
      'reason': 'numeric',
    });
  }
  final List<String> tokens = text
      .split(RegExp(r'\s+'))
      .where((String token) => token.isNotEmpty)
      .toList();
  if (tokens.length > 2) {
    return const _OptionTarget(null, null, <String, Object?>{
      'reason': 'multi_token',
    });
  }
  final String compact = _foldForComparison(text).replaceAll(' ', '');
  if (compact.isEmpty || compact.length > _maxOptionChars) {
    return const _OptionTarget(null, null, <String, Object?>{
      'reason': 'length',
    });
  }
  final String? confusion = _identifierConfusions[compact];
  if (confusion != null) {
    return _OptionTarget(
      confusion,
      'option_identifier_confusion',
      <String, Object?>{
        'confusion': '$compact->$confusion',
        'compact': compact,
      },
    );
  }

  final String withoutPrivateUse = _withoutPrivateUse(text);
  final String cleaned = withoutPrivateUse
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned != text && _foldForComparison(cleaned) == 'ja') {
    return _OptionTarget('ja', 'option_private_use_glyph', <String, Object?>{
      'removedCodePoints': <String>[
        for (final int rune in text.runes)
          if (_isPrivateUse(rune))
            'U+${rune.toRadixString(16).toUpperCase().padLeft(4, '0')}',
      ],
      'cleaned': cleaned,
    });
  }

  if (tokens.length == 2) {
    final String first = _tokenCore(tokens[0]);
    final String second = _tokenCore(tokens[1]);
    if (first.isNotEmpty &&
        _isGlyphPrefix(first) &&
        _foldForComparison(second) == 'ja') {
      return _OptionTarget('ja', 'option_glyph_prefix', <String, Object?>{
        'glyph': first,
        'remainder': second,
      });
    }
  }
  if (tokens.length == 1) {
    final String core = _tokenCore(tokens[0]);
    final List<int> runes = core.runes.toList();
    if (runes.length >= 2) {
      final String prefix = String.fromCharCode(runes.first);
      final String remainder = String.fromCharCodes(runes.skip(1));
      if (_isGlyphPrefix(prefix) && _foldForComparison(remainder) == 'ja') {
        return _OptionTarget('ja', 'option_glyph_prefix', <String, Object?>{
          'glyph': prefix,
          'remainder': remainder,
        });
      }
    }
  }
  return const _OptionTarget(null, null, <String, Object?>{
    'reason': 'no_controlled_form',
  });
}

bool _isGlyphPrefix(String value) {
  if (_glyphPrefixes.contains(value)) {
    return true;
  }
  return value.toLowerCase() == 'j';
}

String _tokenCore(String token) {
  final List<int> runes = token.runes.toList();
  int start = 0;
  int end = runes.length;
  while (start < end && _tokenStripRunes.contains(runes[start])) {
    start++;
  }
  while (end > start && _tokenStripRunes.contains(runes[end - 1])) {
    end--;
  }
  return String.fromCharCodes(runes.sublist(start, end));
}

bool _containsDigit(String text) {
  for (final int rune in text.runes) {
    if (rune >= 0x30 && rune <= 0x39) {
      return true;
    }
  }
  return false;
}

String _withoutPrivateUse(String text) {
  return String.fromCharCodes(
    text.runes.where((int rune) => !_isPrivateUse(rune)),
  );
}

bool _isPrivateUse(int rune) => rune >= 0xE000 && rune <= 0xF8FF;

/// Case/diacritic fold used only for comparison, never written back.
String _foldForComparison(String text) {
  final String lower = text
      .trim()
      .toLowerCase()
      .replaceAll('ä', 'ae')
      .replaceAll('ö', 'oe')
      .replaceAll('ü', 'ue')
      .replaceAll('ß', 'ss');
  final StringBuffer buffer = StringBuffer();
  bool pendingSpace = false;
  for (final int rune in lower.runes) {
    if (_isWordRune(rune)) {
      if (pendingSpace && buffer.isNotEmpty) {
        buffer.write(' ');
      }
      pendingSpace = false;
      buffer.writeCharCode(rune);
    } else {
      pendingSpace = buffer.isNotEmpty;
    }
  }
  return buffer.toString();
}

bool _isWordRune(int rune) {
  return (rune >= 0x30 && rune <= 0x39) || // 0-9
      (rune >= 0x61 && rune <= 0x7A) || // a-z
      (rune >= 0xC0 && rune <= 0x24F) || // Latin-1/Extended letters
      (rune >= 0x1E00 && rune <= 0x1EFF); // Latin Extended Additional
}
