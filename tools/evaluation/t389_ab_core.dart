// Pure measurement primitives for the T389F A/B harness (issue #389).
//
// This file adds no production behaviour. It holds the deterministic pieces
// the host harness needs so they can be unit-tested without rendering:
//
//  * a binary PPM (`P6`, maxval 255) reader,
//  * the documented RGB -> grayscale and RGB -> RGBA conversions,
//  * the strict scoring rule frozen in the T389 baseline
//    (`reports/2026-11-29-t389-baseline.md`): a one-to-one assignment of
//    suggestions to declared fields (IoU descending, greedy), strict iff the
//    assigned suggestion's type equals the declared type; every unassigned
//    suggestion is a strict FP.
//
// The scoring rule must stay exactly the frozen one. In the pre-change
// baseline `sf-001` had 23 geometry matches, 7 type mismatches, strict TP
// 16/23, strict FP 39 and best case 17/23; the "best case" counts a field
// whose one-to-one assigned suggestion has the wrong type but another suggestion with
// IoU >= 0.5 has the correct type (that is `p1-betrag-4` in the baseline).
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// Minimum IoU for a suggestion to be the declared field (frozen rule).
const double abStrictIou = 0.5;

/// One decoded binary PPM page (`P6`, 8-bit, no row padding).
final class AbPpm {
  /// Creates a decoded page.
  const AbPpm({required this.width, required this.height, required this.rgb});

  /// Raster width in pixels.
  final int width;

  /// Raster height in pixels.
  final int height;

  /// Tight RGB bytes, `3 * width * height`.
  final Uint8List rgb;

  /// Decodes a binary PPM from [bytes]; [source] only names it in errors.
  ///
  /// Throws a [FormatException] for any other magic or maxval and a
  /// [StateError] when the payload length does not match the header.
  static AbPpm decode(Uint8List bytes, String source) {
    int offset = 0;

    String token() {
      while (offset < bytes.length) {
        final int byte = bytes[offset];
        if (byte == 0x23) {
          while (offset < bytes.length && bytes[offset] != 0x0A) {
            offset += 1;
          }
          continue;
        }
        if (byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D) {
          offset += 1;
          continue;
        }
        break;
      }
      final int start = offset;
      while (offset < bytes.length &&
          bytes[offset] != 0x20 &&
          bytes[offset] != 0x09 &&
          bytes[offset] != 0x0A &&
          bytes[offset] != 0x0D) {
        offset += 1;
      }
      return String.fromCharCodes(bytes.sublist(start, offset));
    }

    final String magic = token();
    if (magic != 'P6') {
      throw FormatException('$source is not a binary PPM (P6)');
    }
    final int width = int.parse(token());
    final int height = int.parse(token());
    final int maxval = int.parse(token());
    if (maxval != 255) {
      throw FormatException('$source has maxval $maxval, expected 255');
    }
    offset += 1;
    final int expected = width * height * 3;
    final Uint8List rgb = Uint8List.sublistView(bytes, offset);
    if (rgb.length != expected) {
      throw StateError(
        '$source holds ${rgb.length} RGB bytes, expected $expected',
      );
    }
    return AbPpm(width: width, height: height, rgb: rgb);
  }
}

/// Rec.601 luma of one RGB pixel, rounded to the nearest byte.
///
/// `round(0.299 R + 0.587 G + 0.114 B)`. For a grayscale page (`R == G == B`)
/// this is exactly the channel value, which is why the derived raster of the
/// rendered `sf-001` reproduces the committed Poppler `-gray` raster byte for
/// byte.
int abLuma(int r, int g, int b) =>
    ((299 * r + 587 * g + 114 * b) / 1000).round().clamp(0, 255);

/// Derives the tight grayscale raster the existing production stage consumes.
Uint8List abGrayFromRgb(AbPpm page) {
  final Uint8List out = Uint8List(page.width * page.height);
  final Uint8List rgb = page.rgb;
  for (int i = 0; i < out.length; i += 1) {
    out[i] = abLuma(rgb[i * 3], rgb[i * 3 + 1], rgb[i * 3 + 2]);
  }
  return out;
}

/// Derives the tight opaque non-premultiplied RGBA raster PASS A/B consume.
Uint8List abRgbaFromRgb(AbPpm page) {
  final Uint8List out = Uint8List(page.width * page.height * 4);
  final Uint8List rgb = page.rgb;
  for (int i = 0; i < page.width * page.height; i += 1) {
    out[i * 4] = rgb[i * 3];
    out[i * 4 + 1] = rgb[i * 3 + 1];
    out[i * 4 + 2] = rgb[i * 3 + 2];
    out[i * 4 + 3] = 255;
  }
  return out;
}

/// A page-point rectangle.
final class AbRect {
  /// Creates a rectangle.
  const AbRect(this.x, this.y, this.width, this.height);

  /// Left edge in points.
  final double x;

  /// Top edge in points.
  final double y;

  /// Width in points.
  final double width;

  /// Height in points.
  final double height;

  /// Area in square points.
  double get area => width * height;

  /// Intersection area with [other].
  double intersection(AbRect other) {
    final double overlapX =
        math.min(x + width, other.x + other.width) - math.max(x, other.x);
    final double overlapY =
        math.min(y + height, other.y + other.height) - math.max(y, other.y);
    if (overlapX <= 0 || overlapY <= 0) {
      return 0;
    }
    return overlapX * overlapY;
  }

  /// Intersection over union with [other], in `0 ... 1`.
  double iou(AbRect other) {
    final double inter = intersection(other);
    if (inter <= 0) {
      return 0;
    }
    final double union = area + other.area - inter;
    if (union <= 0) {
      return 0;
    }
    return inter / union;
  }
}

/// One declared ground-truth field.
final class AbField {
  /// Creates a field.
  const AbField({
    required this.id,
    required this.type,
    required this.label,
    required this.pageIndex,
    required this.rect,
  });

  /// Stable catalogue id (not document content).
  final String id;

  /// Declared field type.
  final String type;

  /// Declared label (compared only inside this process).
  final String label;

  /// Zero-based page index.
  final int pageIndex;

  /// Declared rectangle in page points.
  final AbRect rect;

  /// Reads the `groundTruth.fields` array of one catalogue fixture.
  static List<AbField> fromCatalog(
    Map<String, Object?> fixture, {
    int? pageIndex,
  }) {
    final Map<String, Object?> truth =
        (fixture['groundTruth']! as Map<Object?, Object?>)
            .cast<String, Object?>();
    final List<AbField> fields = <AbField>[];
    for (final Object? raw in truth['fields']! as List<Object?>) {
      final Map<String, Object?> field = (raw! as Map<Object?, Object?>)
          .cast<String, Object?>();
      final Map<String, Object?> rect =
          (field['rect']! as Map<Object?, Object?>).cast<String, Object?>();
      fields.add(
        AbField(
          id: field['id']! as String,
          type: field['type']! as String,
          label: field['label']! as String,
          pageIndex: field['pageIndex']! as int,
          rect: AbRect(
            (rect['xPt']! as num).toDouble(),
            (rect['yPt']! as num).toDouble(),
            (rect['widthPt']! as num).toDouble(),
            (rect['heightPt']! as num).toDouble(),
          ),
        ),
      );
    }
    if (pageIndex == null) {
      return List<AbField>.unmodifiable(fields);
    }
    return List<AbField>.unmodifiable(
      fields.where((AbField field) => field.pageIndex == pageIndex),
    );
  }
}

/// The strict outcome of one suggestion list against one page's fields.
final class AbScore {
  const AbScore._({
    required this.suggestions,
    required this.strictTp,
    required this.strictFn,
    required this.strictFp,
    required this.bestCase,
    required this.labelCorrect,
    required this.meanIouStrict,
    required this.meanIouMatched,
    required this.matchedFields,
    required this.duplicates,
    required this.fields,
  });

  /// Total suggestions in the page.
  final int suggestions;

  /// Fields whose one-to-one assigned suggestion has IoU >= 0.5 and the declared type.
  final int strictTp;

  /// Declared fields without a strict match.
  final int strictFn;

  /// Suggestions that are not one of the strict matches.
  final int strictFp;

  /// Fields with any suggestion at IoU >= 0.5 and the declared type.
  final int bestCase;

  /// Strict matches whose label equals the declared label (trimmed, lowercase).
  final int labelCorrect;

  /// Mean IoU of the strict matches, or 0 when there is none.
  final double meanIouStrict;

  /// Mean IoU of every field's one-to-one assigned suggestion, or 0 when none.
  final double meanIouMatched;

  /// Number of declared fields with a geometry match (IoU >= 0.5).
  final int matchedFields;

  /// Suggestions that overlap a declared field but are not its chosen match.
  final int duplicates;

  /// Per-field details (catalogue id, type, geometry, strict flag).
  final List<AbFieldScore> fields;

  /// Precision over the strict definition.
  double get precision => suggestions == 0 ? 0 : strictTp / suggestions;

  /// Recall over the strict definition.
  double get recall {
    final int total = strictTp + strictFn;
    return total == 0 ? 0 : strictTp / total;
  }

  /// F1 over the strict definition.
  double get f1 {
    final double p = precision;
    final double r = recall;
    return (p + r) == 0 ? 0 : 2 * p * r / (p + r);
  }

  /// Label accuracy among strict matches.
  double get labelAccuracy => strictTp == 0 ? 0 : labelCorrect / strictTp;

  /// A content-free report-ready summary (no label text, no pixels).
  Map<String, Object?> toJson() => <String, Object?>{
    'suggestions': suggestions,
    'strict': <String, Object?>{
      'tp': strictTp,
      'fn': strictFn,
      'fp': strictFp,
      'bestCase': bestCase,
      'precision': _round(precision),
      'recall': _round(recall),
      'f1': _round(f1),
    },
    'label': <String, Object?>{
      'correct': labelCorrect,
      'total': strictTp,
      'accuracy': _round(labelAccuracy),
    },
    'position': <String, Object?>{
      'meanIouStrict': _round(meanIouStrict),
      'meanIouMatched': _round(meanIouMatched),
      'matchedFields': matchedFields,
    },
    'duplicates': duplicates,
    'fields': <Map<String, Object?>>[
      for (final AbFieldScore field in fields) field.toJson(),
    ],
  };
}

/// One declared field's match in a suggestion list.
final class AbFieldScore {
  const AbFieldScore({
    required this.id,
    required this.declaredType,
    required this.suggestionId,
    required this.suggestionType,
    required this.iou,
    required this.strict,
    required this.labelMatch,
  });

  /// Catalogue field id.
  final String id;

  /// Declared type.
  final String declaredType;

  /// Chosen suggestion id, or null when nothing reached [abStrictIou].
  final String? suggestionId;

  /// Chosen suggestion type, or null.
  final String? suggestionType;

  /// IoU of the chosen suggestion (0 when none).
  final double iou;

  /// Whether the chosen suggestion has the declared type.
  final bool strict;

  /// Whether the chosen suggestion's label equals the declared label.
  final bool labelMatch;

  /// A content-free summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'declaredType': declaredType,
    'suggestionId': suggestionId,
    'suggestionType': suggestionType,
    'iou': _round(iou),
    'strict': strict,
    'labelMatch': labelMatch,
  };
}

/// Applies the frozen strict rule to one page.
///
/// Every (field, suggestion) pair with IoU at or above [abStrictIou] is sorted
/// by IoU descending (ties by field id, then suggestion id) and assigned
/// greedily: a field and a suggestion are each used at most once. The assigned
/// suggestion is strict iff its `proposedType` equals the declared type. Every
/// unassigned suggestion is a strict FP — including a second suggestion for the
/// same field — and a field without an assignment is a strict FN. Exactly as
/// the frozen baseline counts it.
AbScore abScorePage({
  required List<Map<String, Object?>> suggestions,
  required List<AbField> fields,
}) {
  final List<_AbPair> candidates = <_AbPair>[];
  for (int fieldIndex = 0; fieldIndex < fields.length; fieldIndex += 1) {
    final AbField field = fields[fieldIndex];
    for (final Map<String, Object?> suggestion in suggestions) {
      final double iou = _suggestionRect(suggestion).iou(field.rect);
      if (iou < abStrictIou) {
        continue;
      }
      candidates.add(_AbPair(field, fieldIndex, suggestion, iou));
    }
  }
  candidates.sort((_AbPair a, _AbPair b) {
    final int byIou = b.iou.compareTo(a.iou);
    if (byIou != 0) {
      return byIou;
    }
    final int byField = a.field.id.compareTo(b.field.id);
    if (byField != 0) {
      return byField;
    }
    return (a.suggestion['id']! as String).compareTo(
      b.suggestion['id']! as String,
    );
  });

  final List<AbFieldScore?> assigned = List<AbFieldScore?>.filled(
    fields.length,
    null,
  );
  final Set<String> claimed = <String>{};
  for (final _AbPair pair in candidates) {
    if (assigned[pair.fieldIndex] != null) {
      continue;
    }
    final String suggestionId = pair.suggestion['id']! as String;
    if (claimed.contains(suggestionId)) {
      continue;
    }
    claimed.add(suggestionId);
    final String suggestionType = pair.suggestion['proposedType']! as String;
    assigned[pair.fieldIndex] = AbFieldScore(
      id: pair.field.id,
      declaredType: pair.field.type,
      suggestionId: suggestionId,
      suggestionType: suggestionType,
      iou: pair.iou,
      strict: suggestionType == pair.field.type,
      labelMatch: _labelsMatch(
        pair.suggestion['labelText'] as String?,
        pair.field.label,
      ),
    );
  }
  final List<AbFieldScore> fieldScores = <AbFieldScore>[
    for (int index = 0; index < fields.length; index += 1)
      assigned[index] ??
          AbFieldScore(
            id: fields[index].id,
            declaredType: fields[index].type,
            suggestionId: null,
            suggestionType: null,
            iou: 0,
            strict: false,
            labelMatch: false,
          ),
  ];

  int strictTp = 0;
  int labelCorrect = 0;
  double iouStrict = 0;
  double iouMatched = 0;
  for (final AbFieldScore field in fieldScores) {
    if (field.suggestionId == null) {
      continue;
    }
    iouMatched += field.iou;
    if (field.strict) {
      strictTp += 1;
      iouStrict += field.iou;
      if (field.labelMatch) {
        labelCorrect += 1;
      }
    }
  }
  final int matched = fieldScores
      .where((AbFieldScore field) => field.suggestionId != null)
      .length;

  int bestCase = 0;
  for (final AbField field in fields) {
    for (final Map<String, Object?> suggestion in suggestions) {
      if (_suggestionRect(suggestion).iou(field.rect) >= abStrictIou &&
          suggestion['proposedType'] == field.type) {
        bestCase += 1;
        break;
      }
    }
  }

  int duplicates = 0;
  for (final Map<String, Object?> suggestion in suggestions) {
    final String id = suggestion['id']! as String;
    if (claimed.contains(id)) {
      continue;
    }
    final AbRect candidate = _suggestionRect(suggestion);
    for (final AbField field in fields) {
      if (candidate.iou(field.rect) >= abStrictIou) {
        duplicates += 1;
        break;
      }
    }
  }

  return AbScore._(
    suggestions: suggestions.length,
    strictTp: strictTp,
    strictFn: fields.length - strictTp,
    strictFp: suggestions.length - strictTp,
    bestCase: bestCase,
    labelCorrect: labelCorrect,
    meanIouStrict: strictTp == 0 ? 0 : iouStrict / strictTp,
    meanIouMatched: matched == 0 ? 0 : iouMatched / matched,
    matchedFields: matched,
    duplicates: duplicates,
    fields: List<AbFieldScore>.unmodifiable(fieldScores),
  );
}

/// Canonical JSON of a suggestion list, used for the fallback identity check.
String abCanonicalSuggestions(List<Map<String, Object?>> suggestions) =>
    jsonEncode(suggestions);

/// One candidate (field, suggestion) pair of the greedy assignment.
final class _AbPair {
  const _AbPair(this.field, this.fieldIndex, this.suggestion, this.iou);

  final AbField field;
  final int fieldIndex;
  final Map<String, Object?> suggestion;
  final double iou;
}

AbRect _suggestionRect(Map<String, Object?> suggestion) {
  final Map<String, Object?> rect =
      (suggestion['rect']! as Map<Object?, Object?>).cast<String, Object?>();
  return AbRect(
    (rect['x']! as num).toDouble(),
    (rect['y']! as num).toDouble(),
    (rect['width']! as num).toDouble(),
    (rect['height']! as num).toDouble(),
  );
}

bool _labelsMatch(String? actual, String expected) {
  if (actual == null) {
    return false;
  }
  return actual.trim().toLowerCase() == expected.trim().toLowerCase();
}

double _round(double value) => double.parse(value.toStringAsFixed(6));
