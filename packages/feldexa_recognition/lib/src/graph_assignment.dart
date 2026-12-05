// FEX-DE-10F2 — hierarchical graph label assignment (Python-lab port).
//
// This module ports the *decision model* of the reference lab
// (`rec-opt-graph@9131357`, `assignment/graph_assignment.py`): a page is a
// hierarchy of fields, caption blocks, rows, columns, sections and option
// regions; one deterministic capacitated assignment chooses at most one label
// unit per field, while a shared header / option window may serve several
// fields up to its domain capacity. There is no second OCR pipeline, no form
// id, page number, coordinate or vocabulary table, and no GT/threshold.
//
// The port keeps the reference arithmetic (cost terms, capacities, unresolved
// penalty, stable SHA-256 edge rank) so the frozen Python goldens compare
// semantically and numerically. The solver is a rectangular Hungarian
// assignment over fields x (unit slots + unresolved options); the reference
// solves the same problem with scipy's square augmentation. Slots of units
// with no admissible pair cannot win and are pruned; the optimum is identical.
//
// Feature flag: the module is pure Dart and unused by the recognition path.
// Callers enable it explicitly; nothing here changes an existing suggestion.
//
// Gated geometry header-fill lives in `GraphGeometryHeaderFill` below: it acts
// only when a caller supplies measured ruled cells (from PDF vector rules) and
// only for cells with at least three measured sides and a compact header.
// Without cell evidence it returns its input unchanged.

import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

/// Explicit opt-in flag for the graph assignment path.
///
/// The module is dormant in the product: recognition keeps its existing
/// single label-ownership path unless a caller passes `--dart-define`
/// `FELDEXA_GRAPH_ASSIGNMENT=true` and wires this module in. Default off.
const bool graphAssignmentEnabled = bool.fromEnvironment(
  'FELDEXA_GRAPH_ASSIGNMENT',
  defaultValue: false,
);

/// Axis-aligned rectangle in page display-space points (top-left origin).
final class GraphBox {
  const GraphBox(this.x, this.y, this.width, this.height);

  final double x;
  final double y;
  final double width;
  final double height;

  double get x1 => x + width;
  double get y1 => y + height;
  double get cx => x + width / 2.0;
  double get cy => y + height / 2.0;

  bool containsBox(GraphBox other, {double tolerance = 2.0}) {
    return other.x >= x - tolerance &&
        other.y >= y - tolerance &&
        other.x1 <= x1 + tolerance &&
        other.y1 <= y1 + tolerance;
  }

  double intersectionArea(GraphBox other) {
    final double dx = _overlap1d(x, x1, other.x, other.x1);
    final double dy = _overlap1d(y, y1, other.y, other.y1);
    return dx * dy;
  }

  double iou(GraphBox other) {
    final double intersection = intersectionArea(other);
    final double union =
        width * height + other.width * other.height - intersection;
    return union > 0 ? intersection / union : 0.0;
  }

  Map<String, double> asMap() => <String, double>{
    'x': x,
    'y': y,
    'width': width,
    'height': height,
  };
}

double _overlap1d(double a0, double a1, double b0, double b1) =>
    math.max(0.0, math.min(a1, b1) - math.max(a0, b0));

/// One detected field (production suggestion box, never truth).
final class GraphField {
  const GraphField({
    required this.id,
    required this.pageIndex,
    required this.box,
    required this.fieldType,
  });

  final String id;
  final int pageIndex;
  final GraphBox box;

  /// `text`, `multiline` or `checkbox` after the shared type mapping.
  final String fieldType;
}

/// One printed text line (PDF text layer or OCR control).
final class GraphLine {
  const GraphLine({
    required this.id,
    required this.pageIndex,
    required this.text,
    required this.box,
    this.confidence = 1.0,
    this.source = 'text-layer',
    this.index = 0,
  });

  final String id;
  final int pageIndex;
  final String text;
  final GraphBox box;
  final double confidence;
  final String source;
  final int index;
}

/// Cost weights of the reference linear model.
final class GraphCostWeights {
  const GraphCostWeights({
    this.unresolvedPenalty = 0.62,
    this.gap = 0.28,
    this.alignment = 0.10,
    this.overlap = 0.12,
    this.shape = 0.30,
    this.structure = 0.20,
    this.confidence = 0.18,
    this.uncertainty = 0.18,
    this.checkboxWithOptionAbovePenalty = 0.26,
    this.textWithOptionAbovePenalty = 0.42,
    this.headerCapacityCost = 0.55,
    this.ambiguityMargin = 0.06,
    this.ambiguousCost = 0.54,
  });

  final double unresolvedPenalty;
  final double gap;
  final double alignment;
  final double overlap;
  final double shape;
  final double structure;
  final double confidence;
  final double uncertainty;
  final double checkboxWithOptionAbovePenalty;
  final double textWithOptionAbovePenalty;
  final double headerCapacityCost;
  final double ambiguityMargin;
  final double ambiguousCost;

  Map<String, double> asMap() => <String, double>{
    'unresolvedPenalty': unresolvedPenalty,
    'gap': gap,
    'alignment': alignment,
    'overlap': overlap,
    'shape': shape,
    'structure': structure,
    'confidence': confidence,
    'uncertainty': uncertainty,
    'checkboxWithOptionAbovePenalty': checkboxWithOptionAbovePenalty,
    'textWithOptionAbovePenalty': textWithOptionAbovePenalty,
    'headerCapacityCost': headerCapacityCost,
    'ambiguityMargin': ambiguityMargin,
    'ambiguousCost': ambiguousCost,
  };
}

/// Documented, form-independent structural tolerances.
final class GraphLayoutConfig {
  const GraphLayoutConfig({
    this.rowToleranceRatio = 0.55,
    this.rowMinTolerancePt = 5.0,
    this.columnLeftTolerancePt = 10.0,
    this.columnOverlapRatio = 0.55,
    this.sectionMinGapPt = 45.0,
    this.headerMaxGapPt = 240.0,
    this.headerMinBandOverlap = 0.55,
    this.headerMaxWidthRatio = 1.60,
    this.optionMinLines = 4,
    this.optionMaxGapRatio = 2.40,
    this.optionWindowMaxLines = 3,
    this.optionMaxFieldGapPt = 200.0,
    this.optionMinBulletRatio = 0.50,
    this.optionMinShortRatio = 0.60,
    this.optionMaxLineWidthPt = 220.0,
  });

  final double rowToleranceRatio;
  final double rowMinTolerancePt;
  final double columnLeftTolerancePt;
  final double columnOverlapRatio;
  final double sectionMinGapPt;
  final double headerMaxGapPt;
  final double headerMinBandOverlap;
  final double headerMaxWidthRatio;
  final int optionMinLines;
  final double optionMaxGapRatio;
  final int optionWindowMaxLines;
  final double optionMaxFieldGapPt;
  final double optionMinBulletRatio;
  final double optionMinShortRatio;
  final double optionMaxLineWidthPt;

  Map<String, Object?> asMap() => <String, Object?>{
    'rowToleranceRatio': rowToleranceRatio,
    'rowMinTolerancePt': rowMinTolerancePt,
    'columnLeftTolerancePt': columnLeftTolerancePt,
    'columnOverlapRatio': columnOverlapRatio,
    'sectionMinGapPt': sectionMinGapPt,
    'headerMaxGapPt': headerMaxGapPt,
    'headerMinBandOverlap': headerMinBandOverlap,
    'headerMaxWidthRatio': headerMaxWidthRatio,
    'optionMinLines': optionMinLines,
    'optionMaxGapRatio': optionMaxGapRatio,
    'optionWindowMaxLines': optionWindowMaxLines,
    'optionMaxFieldGapPt': optionMaxFieldGapPt,
    'optionMinBulletRatio': optionMinBulletRatio,
    'optionMinShortRatio': optionMinShortRatio,
    'optionMaxLineWidthPt': optionMaxLineWidthPt,
  };
}

/// Caption grouping tolerances (reference `BlockConfig`).
final class GraphBlockConfig {
  const GraphBlockConfig({
    this.maxGapRatio = 0.90,
    this.minGapPt = -2.5,
    this.minOverlapRatio = 0.55,
    this.maxHeightRatio = 1.55,
    this.indentTolerancePt = 6.0,
    this.maxHeadingWords = 4,
    this.centreToleranceRatio = 0.20,
  });

  final double maxGapRatio;
  final double minGapPt;
  final double minOverlapRatio;
  final double maxHeightRatio;
  final double indentTolerancePt;
  final int maxHeadingWords;
  final double centreToleranceRatio;
}

/// All graph behaviour switches (reference `GraphConfig`).
final class GraphConfig {
  const GraphConfig({
    this.weights = const GraphCostWeights(),
    this.layout = const GraphLayoutConfig(),
    this.block = const GraphBlockConfig(),
    this.useLayout = true,
    this.useSections = true,
    this.useHeaders = true,
    this.useOptionRegions = true,
    this.useTypeCompat = true,
    this.splitOptionBlocks = true,
    this.maxHeaderCapacity = 40,
    this.headerReusePenalty = 0.0,
    this.windowHeightWeight = 0.20,
    this.windowNearBonus = 0.08,
    this.localLabelHeaderPenalty = 0.30,
    this.sectionCrossPenalty = 0.55,
    this.maxStabilisePasses = 4,
  });

  final GraphCostWeights weights;
  final GraphLayoutConfig layout;
  final GraphBlockConfig block;
  final bool useLayout;
  final bool useSections;
  final bool useHeaders;
  final bool useOptionRegions;
  final bool useTypeCompat;
  final bool splitOptionBlocks;
  final int maxHeaderCapacity;
  final double headerReusePenalty;
  final double windowHeightWeight;
  final double windowNearBonus;
  final double localLabelHeaderPenalty;
  final double sectionCrossPenalty;
  final int maxStabilisePasses;

  Map<String, Object?> asMap() => <String, Object?>{
    'useLayout': useLayout,
    'useSections': useSections,
    'useHeaders': useHeaders,
    'useOptionRegions': useOptionRegions,
    'useTypeCompat': useTypeCompat,
    'splitOptionBlocks': splitOptionBlocks,
    'maxHeaderCapacity': maxHeaderCapacity,
    'headerReusePenalty': headerReusePenalty,
    'windowHeightWeight': windowHeightWeight,
    'windowNearBonus': windowNearBonus,
    'localLabelHeaderPenalty': localLabelHeaderPenalty,
    'sectionCrossPenalty': sectionCrossPenalty,
    'weights': weights.asMap(),
    'layout': layout.asMap(),
  };
}

// ---------------------------------------------------------------------------
// Text shape and canonicalisation (reference `assignment/text.py`).
// ---------------------------------------------------------------------------

bool _isLetterRune(int rune) {
  final String char = String.fromCharCode(rune);
  return char.toUpperCase() != char.toLowerCase();
}

bool _isUpperCaseRune(int rune) {
  final String char = String.fromCharCode(rune);
  return char.toUpperCase() == char && char.toLowerCase() != char;
}

bool _isLowerCaseRune(int rune) {
  final String char = String.fromCharCode(rune);
  return char.toLowerCase() == char && char.toUpperCase() != char;
}

bool hasLetters(String text) {
  int count = 0;
  for (final int rune in text.runes) {
    if (_isLetterRune(rune)) {
      count++;
      if (count >= 2) {
        return true;
      }
    }
  }
  return false;
}

int wordCount(String text) {
  final String trimmed = text.trim();
  if (trimmed.isEmpty) {
    return 0;
  }
  return trimmed
      .split(RegExp(r'[\s\u00a0]+'))
      .where((String part) => part.isNotEmpty)
      .length;
}

String canonicalText(String? text) {
  if (text == null || text.isEmpty) {
    return '';
  }
  String value = text;
  value = value.replaceAll(RegExp(r'\u00ad\s*'), '');
  value = value.replaceAll(RegExp(r'[-\u2010\u2011\u2012\u2013\u2014]\s+'), '');
  value = value
      .replaceAll('\u00df', 'ss')
      .replaceAll('\u00e4', 'ae')
      .replaceAll('\u00f6', 'oe')
      .replaceAll('\u00fc', 'ue')
      .replaceAll('\u00c4', 'Ae')
      .replaceAll('\u00d6', 'Oe')
      .replaceAll('\u00dc', 'Ue');
  value = value.replaceAll(RegExp(r'[\s\u00a0]+'), ' ').trim().toLowerCase();
  value = value.replaceAll(RegExp(r'[^0-9a-z]+'), ' ');
  return value.replaceAll(RegExp(r'[\s\u00a0]+'), ' ').trim();
}

String displayText(List<String> spans) {
  if (spans.isEmpty) {
    return '';
  }
  final List<String> parts = <String>[spans.first.trim()];
  for (final String span in spans.skip(1)) {
    final String previous = parts.last;
    final String current = span.trim();
    if (previous.endsWith('\u00ad')) {
      parts[parts.length - 1] =
          previous.substring(0, previous.length - 1) + current;
    } else if (previous.endsWith('-') &&
        current.isNotEmpty &&
        _isLowerCaseRune(current.runes.first)) {
      parts[parts.length - 1] =
          previous.substring(0, previous.length - 1) + current;
    } else {
      parts.add(current);
    }
  }
  return parts.join('\n');
}

final RegExp _datePattern = RegExp(r'^\d{1,2}[.\-/]\d{1,2}[.\-/]\d{2,4}$');
final RegExp _numberPattern = RegExp(r'^[\d\s.,:/-]+$');
final RegExp _currencyPattern = RegExp(r'^[\d\s.,]+(?:euro|eur|€)$');
final RegExp _maskPattern = RegExp(r'^(?:[a-z]{0,4}[.\-/]){1,4}[a-z]{0,4}$');

bool isValueLike(String text) {
  final String value = text.trim();
  if (value.isEmpty) {
    return true;
  }
  final String folded = canonicalText(value);
  if (folded.isEmpty) {
    return true;
  }
  if (_datePattern.hasMatch(value.replaceAll(' ', ''))) {
    return true;
  }
  if (_numberPattern.hasMatch(value) &&
      value.runes.where((int rune) => rune >= 0x30 && rune <= 0x39).length >=
          2) {
    return true;
  }
  if (_currencyPattern.hasMatch(folded.replaceAll(' ', ''))) {
    return true;
  }
  final String mask = value.toLowerCase().replaceAll(' ', '');
  if (_maskPattern.hasMatch(mask)) {
    final bool hasDigit = value.runes.any(
      (int rune) => rune >= 0x30 && rune <= 0x39,
    );
    final int separators = '.-/'
        .split('')
        .fold<int>(
          0,
          (int sum, String separator) => sum + mask.split(separator).length - 1,
        );
    if (hasDigit || separators >= 2) {
      return true;
    }
  }
  return false;
}

bool isHeadingLike(String text) {
  final String stripped = text.trim();
  if (!hasLetters(stripped)) {
    return false;
  }
  if (wordCount(stripped) > 5 || stripped.length > 70) {
    return false;
  }
  return !stripped.endsWith('.') && !stripped.endsWith(';');
}

/// Stable sort: equal comparisons keep input order (Python `sorted`).
void _stableSort<T>(List<T> values, int Function(T a, T b) compare) {
  final List<int> indices = List<int>.generate(values.length, (int i) => i);
  indices.sort((int a, int b) {
    final int result = compare(values[a], values[b]);
    return result != 0 ? result : a.compareTo(b);
  });
  final List<T> sorted = List<T>.generate(
    values.length,
    (int i) => values[indices[i]],
  );
  for (int i = 0; i < values.length; i++) {
    values[i] = sorted[i];
  }
}

double _roundTo(double value, int digits) {
  final double scale = math.pow(10, digits).toDouble();
  return (value * scale).round() / scale;
}

// ---------------------------------------------------------------------------
// Deterministic caption blocks (reference `assignment/blocks.py`).
// ---------------------------------------------------------------------------

const List<String> _softHyphens = <String>[
  '\u00ad',
  '-',
  '\u2010',
  '\u2011',
  '\u2012',
  '\u2013',
  '\u2014',
];
const List<String> _strongEndings = <String>[',', '/', '&', ':', ';'];
const String _bulletStarts = '-\u2013\u2014\u2022';
const String _quoteStarts = '\u201e\u201c\'"';
const double _weakGapRatio = 0.40;

final Set<String> _connectors = <String>{
  'und',
  'oder',
  'bzw.',
  'sowie',
  'der',
  'die',
  'das',
  'zur',
  'zum',
  'des',
  'den',
  'dem',
  'in',
  'im',
  'am',
  'an',
  'auf',
  'aus',
  'bei',
  'beim',
  'für',
  'von',
  'vom',
  'vor',
  'mit',
  'nach',
  'über',
  'unter',
  'zwischen',
  'durch',
  'gegen',
  'ohne',
  'um',
  'zu',
  'per',
};

double _boxOverlap(GraphBox first, GraphBox second) =>
    math.max(0.0, math.min(first.x1, second.x1) - math.max(first.x, second.x));

double _overlapRatio(GraphBox first, GraphBox second) {
  final double narrower = math.min(first.width, second.width);
  return narrower > 0 ? _boxOverlap(first, second) / narrower : 0.0;
}

bool _horizontallyContinuous(
  GraphBox upper,
  GraphBox lower,
  GraphBlockConfig config,
) {
  if (_overlapRatio(upper, lower) >= config.minOverlapRatio) {
    return true;
  }
  return (upper.x - lower.x).abs() <= config.indentTolerancePt &&
      _overlapRatio(upper, lower) >= 0.35 &&
      math.max(upper.width, lower.width) <=
          1.9 * math.min(upper.width, lower.width);
}

bool _shortCentredHeading(
  GraphLine upper,
  GraphLine lower,
  GraphBlockConfig config,
) {
  if (wordCount(upper.text) > config.maxHeadingWords) {
    return false;
  }
  if (lower.text.isEmpty || !_isUpperCaseRune(lower.text.runes.first)) {
    return false;
  }
  if (!(upper.box.x + 1.0 <= lower.box.x &&
      lower.box.x1 <= upper.box.x1 - 1.0)) {
    return false;
  }
  final double centreGap = (upper.box.cx - lower.box.cx).abs();
  return centreGap <=
      config.centreToleranceRatio * math.max(1.0, lower.box.width);
}

bool _strongContinuation(
  GraphLine upper,
  GraphLine lower,
  GraphBlockConfig config,
) {
  final String top = upper.text.trimRight();
  final String bottom = lower.text.trimLeft();
  if (top.isEmpty || bottom.isEmpty) {
    return false;
  }
  final String bottomFirst = bottom.substring(0, 1);
  final String topLast = top.substring(top.length - 1);
  if ((topLast == '?' || topLast == '.') && bottomFirst == '(') {
    return true;
  }
  if (topLast == '?' || topLast == '.' || topLast == '!') {
    return false;
  }
  if (_softHyphens.any((String suffix) => top.endsWith(suffix))) {
    return true;
  }
  if (_strongEndings.any((String suffix) => top.endsWith(suffix))) {
    return true;
  }
  final List<String> words = top
      .replaceAll('\u00ad', '')
      .trimRight()
      .split(RegExp(r'\s+'));
  if (words.isNotEmpty && _connectors.contains(words.last.toLowerCase())) {
    return true;
  }
  if (_bulletStarts.contains(bottomFirst) ||
      _quoteStarts.contains(bottomFirst)) {
    return true;
  }
  if (bottomFirst == '(') {
    return true;
  }
  return _shortCentredHeading(upper, lower, config);
}

bool _canContinue(GraphLine upper, GraphLine lower, GraphBlockConfig config) {
  if (!hasLetters(upper.text) || !hasLetters(lower.text)) {
    return false;
  }
  if (isValueLike(upper.text) || isValueLike(lower.text)) {
    return false;
  }
  final double upperHeight = math.max(1.0, upper.box.height);
  final double lowerHeight = math.max(1.0, lower.box.height);
  final double ratio =
      math.max(upperHeight, lowerHeight) / math.min(upperHeight, lowerHeight);
  if (ratio > config.maxHeightRatio) {
    return false;
  }
  final double gap = lower.box.y - upper.box.y1;
  if (gap < config.minGapPt) {
    return false;
  }
  if (gap >
      math.max(3.5, config.maxGapRatio * math.max(upperHeight, lowerHeight))) {
    return false;
  }
  if (!_horizontallyContinuous(upper.box, lower.box, config)) {
    return false;
  }
  if (_strongContinuation(upper, lower, config)) {
    return true;
  }
  final String bottom = lower.text.trimLeft();
  if (bottom.isEmpty || !_isLowerCaseRune(bottom.runes.first)) {
    return false;
  }
  if (wordCount(upper.text) < 2 || wordCount(bottom) < 2) {
    return false;
  }
  return gap <= _weakGapRatio * math.max(upperHeight, lowerHeight);
}

final class _TextBlock {
  const _TextBlock({
    required this.id,
    required this.pageIndex,
    required this.index,
    required this.text,
    required this.box,
    required this.confidence,
    required this.source,
    required this.lines,
  });

  final String id;
  final int pageIndex;
  final int index;
  final String text;
  final GraphBox box;
  final double confidence;
  final String source;
  final List<GraphLine> lines;

  GraphLine get anchor => lines.last;
}

_TextBlock _makeBlock(List<GraphLine> lines, int index) {
  final List<GraphBox> boxes = lines.map((GraphLine line) => line.box).toList();
  final double x0 = boxes.map((GraphBox box) => box.x).reduce(math.min);
  final double y0 = boxes.map((GraphBox box) => box.y).reduce(math.min);
  final double x1 = boxes.map((GraphBox box) => box.x1).reduce(math.max);
  final double y1 = boxes.map((GraphBox box) => box.y1).reduce(math.max);
  return _TextBlock(
    id: lines.last.id,
    pageIndex: lines.first.pageIndex,
    index: index,
    text: displayText(lines.map((GraphLine line) => line.text).toList()),
    box: GraphBox(x0, y0, x1 - x0, y1 - y0),
    confidence: lines.map((GraphLine line) => line.confidence).reduce(math.min),
    source: lines.first.source,
    lines: List<GraphLine>.unmodifiable(lines),
  );
}

List<_TextBlock> _buildBlocks(
  List<GraphLine> observations,
  GraphBlockConfig config,
) {
  final Map<int, List<GraphLine>> byPage = <int, List<GraphLine>>{};
  for (final GraphLine observation in observations) {
    if (observation.text.trim().isEmpty) {
      continue;
    }
    byPage
        .putIfAbsent(observation.pageIndex, () => <GraphLine>[])
        .add(observation);
  }
  final List<_TextBlock> blocks = <_TextBlock>[];
  final List<int> pageIndexes = byPage.keys.toList()..sort();
  for (final int pageIndex in pageIndexes) {
    final List<GraphLine> ordered = List<GraphLine>.of(byPage[pageIndex]!);
    _stableSort<GraphLine>(ordered, (GraphLine a, GraphLine b) {
      int result = _roundTo(a.box.y, 3).compareTo(_roundTo(b.box.y, 3));
      if (result != 0) {
        return result;
      }
      result = _roundTo(a.box.x, 3).compareTo(_roundTo(b.box.x, 3));
      if (result != 0) {
        return result;
      }
      return a.id.compareTo(b.id);
    });
    final List<List<GraphLine>> chains = <List<GraphLine>>[];
    for (final GraphLine line in ordered) {
      int? bestIndex;
      List<Object>? bestKey;
      for (int chainIndex = 0; chainIndex < chains.length; chainIndex++) {
        final List<GraphLine> chain = chains[chainIndex];
        if (!_canContinue(chain.last, line, config)) {
          continue;
        }
        final double gap = line.box.y - chain.last.box.y1;
        final List<Object> key = <Object>[
          _roundTo(gap, 3),
          -_roundTo(_overlapRatio(chain.last.box, line.box), 3),
          _roundTo(chain.last.box.y1, 3),
          chain.last.id,
        ];
        if (bestKey == null || _compareKeys(key, bestKey) < 0) {
          bestKey = key;
          bestIndex = chainIndex;
        }
      }
      if (bestIndex == null) {
        chains.add(<GraphLine>[line]);
      } else {
        chains[bestIndex].add(line);
      }
    }
    _stableSort<List<GraphLine>>(chains, (
      List<GraphLine> a,
      List<GraphLine> b,
    ) {
      int result = _roundTo(
        a.first.box.y,
        3,
      ).compareTo(_roundTo(b.first.box.y, 3));
      if (result != 0) {
        return result;
      }
      result = _roundTo(a.first.box.x, 3).compareTo(_roundTo(b.first.box.x, 3));
      if (result != 0) {
        return result;
      }
      return a.last.id.compareTo(b.last.id);
    });
    for (int index = 0; index < chains.length; index++) {
      blocks.add(_makeBlock(chains[index], index));
    }
  }
  return blocks;
}

int _compareKeys(List<Object> a, List<Object> b) {
  for (int i = 0; i < a.length; i++) {
    final Object left = a[i];
    final Object right = b[i];
    int result;
    if (left is num && right is num) {
      result = left.compareTo(right);
    } else {
      result = left.toString().compareTo(right.toString());
    }
    if (result != 0) {
      return result;
    }
  }
  return 0;
}

// ---------------------------------------------------------------------------
// Hierarchical page layout (reference `assignment/table_structure.py`).
// ---------------------------------------------------------------------------

double bandOverlap(List<double> first, List<double> second) {
  final double overlap =
      math.min(first[1], second[1]) - math.max(first[0], second[0]);
  final double narrower = math.min(first[1] - first[0], second[1] - second[0]);
  return narrower > 0 ? math.max(0.0, overlap) / narrower : 0.0;
}

List<double> _boxBand(GraphBox box) => <double>[box.x, box.x1];

final class _ColumnBand {
  const _ColumnBand({
    required this.index,
    required this.left,
    required this.right,
    required this.fieldIds,
    required this.rowIndexes,
  });

  final int index;
  final double left;
  final double right;
  final List<String> fieldIds;
  final List<int> rowIndexes;

  double get width => math.max(0.0, right - left);
  List<double> get band => <double>[left, right];

  bool contains(GraphBox box, {double minimum = 0.55}) =>
      bandOverlap(band, _boxBand(box)) >= minimum;

  double alignment(GraphBox box) {
    final double leftEdge = math.max(left, box.x);
    final double rightEdge = math.min(right, box.x1);
    final double intersection = math.max(0.0, rightEdge - leftEdge);
    final double union = math.max(right, box.x1) - math.min(left, box.x);
    return union > 0 ? intersection / union : 0.0;
  }
}

final class _RowBand {
  const _RowBand({
    required this.index,
    required this.top,
    required this.bottom,
    required this.center,
    required this.fieldIds,
  });

  final int index;
  final double top;
  final double bottom;
  final double center;
  final List<String> fieldIds;

  bool contains(GraphBox box, {double tolerance = 4.0}) =>
      box.y <= bottom + tolerance && box.y1 >= top - tolerance;
}

final class _Section {
  const _Section({
    required this.index,
    required this.top,
    required this.bottom,
    required this.fieldIds,
  });

  final int index;
  final double top;
  final double bottom;
  final List<String> fieldIds;

  bool contains(GraphBox box, {double tolerance = 2.0}) =>
      box.y >= top - tolerance && box.y1 <= bottom + tolerance;
}

final class _OptionRegion {
  const _OptionRegion({
    required this.id,
    required this.lines,
    required this.targetFieldIds,
  });

  final String id;
  final List<GraphLine> lines;
  final List<String> targetFieldIds;

  double get left => lines.map((GraphLine line) => line.box.x).reduce(math.min);
  double get right =>
      lines.map((GraphLine line) => line.box.x1).reduce(math.max);
  double get top => lines.map((GraphLine line) => line.box.y).reduce(math.min);
  double get bottom =>
      lines.map((GraphLine line) => line.box.y1).reduce(math.max);
  List<double> get band => <double>[left, right];
}

double _fieldHeightMedian(List<GraphField> fields) {
  final List<double> heights =
      fields.map((GraphField field) => math.max(1.0, field.box.height)).toList()
        ..sort();
  if (heights.isEmpty) {
    return 10.0;
  }
  return heights[heights.length ~/ 2];
}

List<_RowBand> _inferRows(List<GraphField> fields, GraphLayoutConfig config) {
  if (fields.isEmpty) {
    return <_RowBand>[];
  }
  final double tolerance = math.max(
    config.rowMinTolerancePt,
    config.rowToleranceRatio * _fieldHeightMedian(fields),
  );
  final List<GraphField> ordered = List<GraphField>.of(fields);
  _stableSort<GraphField>(ordered, (GraphField a, GraphField b) {
    int result = _roundTo(a.box.cy, 3).compareTo(_roundTo(b.box.cy, 3));
    if (result != 0) {
      return result;
    }
    result = _roundTo(a.box.x, 3).compareTo(_roundTo(b.box.x, 3));
    if (result != 0) {
      return result;
    }
    return a.id.compareTo(b.id);
  });
  final List<List<GraphField>> groups = <List<GraphField>>[];
  for (final GraphField field in ordered) {
    bool placed = false;
    for (final List<GraphField> group in groups) {
      final double center =
          group
              .map((GraphField member) => member.box.cy)
              .reduce((double a, double b) => a + b) /
          group.length;
      if ((field.box.cy - center).abs() <= tolerance) {
        group.add(field);
        placed = true;
        break;
      }
    }
    if (!placed) {
      groups.add(<GraphField>[field]);
    }
  }
  _stableSort<List<GraphField>>(groups, (
    List<GraphField> a,
    List<GraphField> b,
  ) {
    int result =
        _roundTo(
          a.map((GraphField member) => member.box.y).reduce(math.min),
          3,
        ).compareTo(
          _roundTo(
            b.map((GraphField member) => member.box.y).reduce(math.min),
            3,
          ),
        );
    if (result != 0) {
      return result;
    }
    return _roundTo(
      a.map((GraphField member) => member.box.x).reduce(math.min),
      3,
    ).compareTo(
      _roundTo(b.map((GraphField member) => member.box.x).reduce(math.min), 3),
    );
  });
  final List<_RowBand> rows = <_RowBand>[];
  for (int index = 0; index < groups.length; index++) {
    final List<GraphField> group = groups[index];
    final List<String> ids =
        group.map((GraphField member) => member.id).toList()..sort();
    rows.add(
      _RowBand(
        index: index,
        top: group.map((GraphField member) => member.box.y).reduce(math.min),
        bottom: group
            .map((GraphField member) => member.box.y1)
            .reduce(math.max),
        center:
            group
                .map((GraphField member) => member.box.cy)
                .reduce((double a, double b) => a + b) /
            group.length,
        fieldIds: ids,
      ),
    );
  }
  return rows;
}

List<_ColumnBand> _inferColumns(
  List<GraphField> fields,
  List<_RowBand> rows,
  GraphLayoutConfig config,
) {
  if (fields.isEmpty) {
    return <_ColumnBand>[];
  }
  final Map<String, int> rowOf = <String, int>{
    for (final _RowBand row in rows)
      for (final String fieldId in row.fieldIds) fieldId: row.index,
  };
  final List<GraphField> ordered = List<GraphField>.of(fields);
  _stableSort<GraphField>(ordered, (GraphField a, GraphField b) {
    int result = _roundTo(a.box.x, 3).compareTo(_roundTo(b.box.x, 3));
    if (result != 0) {
      return result;
    }
    result = _roundTo(a.box.cy, 3).compareTo(_roundTo(b.box.cy, 3));
    if (result != 0) {
      return result;
    }
    return a.id.compareTo(b.id);
  });
  final List<_ColumnCluster> clusters = <_ColumnCluster>[];
  for (final GraphField field in ordered) {
    _ColumnCluster? target;
    for (final _ColumnCluster cluster in clusters) {
      final double leftDistance = (field.box.x - cluster.left).abs();
      final double clusterWidth = math.max(1.0, cluster.right - cluster.left);
      final double itemWidth = math.max(1.0, field.box.width);
      final bool similarWidth =
          math.max(itemWidth, clusterWidth) <=
          1.4 * math.min(itemWidth, clusterWidth);
      final double clusterCenter = (cluster.left + cluster.right) / 2.0;
      final double centerDistance = (field.box.cx - clusterCenter).abs();
      if (leftDistance <= config.columnLeftTolerancePt ||
          (centerDistance <= 12.0 && similarWidth)) {
        target = cluster;
        break;
      }
    }
    if (target == null) {
      clusters.add(
        _ColumnCluster(
          left: field.box.x,
          right: field.box.x1,
          members: <GraphField>[field],
        ),
      );
    } else {
      target.members.add(field);
      target.left = math.min(target.left, field.box.x);
      target.right = math.max(target.right, field.box.x1);
    }
  }
  _stableSort<_ColumnCluster>(clusters, (_ColumnCluster a, _ColumnCluster b) {
    int result = _roundTo(a.left, 3).compareTo(_roundTo(b.left, 3));
    if (result != 0) {
      return result;
    }
    return _roundTo(a.right, 3).compareTo(_roundTo(b.right, 3));
  });
  final List<_ColumnBand> columns = <_ColumnBand>[];
  for (int index = 0; index < clusters.length; index++) {
    final _ColumnCluster cluster = clusters[index];
    final List<GraphField> members = List<GraphField>.of(cluster.members)
      ..sort((GraphField a, GraphField b) => a.id.compareTo(b.id));
    final List<int> rowIndexes = <int>{
      for (final GraphField member in members)
        if (rowOf.containsKey(member.id)) rowOf[member.id]!,
    }.toList()..sort();
    columns.add(
      _ColumnBand(
        index: index,
        left: cluster.left,
        right: cluster.right,
        fieldIds: members.map((GraphField member) => member.id).toList(),
        rowIndexes: rowIndexes,
      ),
    );
  }
  return columns;
}

final class _ColumnCluster {
  _ColumnCluster({
    required this.left,
    required this.right,
    required this.members,
  });

  double left;
  double right;
  final List<GraphField> members;
}

List<_Section> _inferSections(
  List<GraphField> fields,
  List<GraphLine> observations,
  List<_RowBand> rows,
  GraphLayoutConfig config,
) {
  final List<List<double>> boxes = <List<double>>[
    for (final GraphField field in fields) <double>[field.box.y, field.box.y1],
    for (final GraphLine observation in observations)
      if (observation.text.trim().isNotEmpty)
        <double>[observation.box.y, observation.box.y1],
  ];
  if (boxes.isEmpty) {
    return <_Section>[];
  }
  _stableSort<List<double>>(boxes, (List<double> a, List<double> b) {
    int result = a[0].compareTo(b[0]);
    if (result != 0) {
      return result;
    }
    return a[1].compareTo(b[1]);
  });
  final double threshold = config.sectionMinGapPt;
  final List<List<double>> spans = <List<double>>[];
  for (final List<double> box in boxes) {
    if (spans.isNotEmpty && box[0] <= spans.last[1] + threshold) {
      spans.last[1] = math.max(spans.last[1], box[1]);
    } else {
      spans.add(<double>[box[0], box[1]]);
    }
  }
  final List<_Section> sections = <_Section>[];
  for (int index = 0; index < spans.length; index++) {
    final double top = spans[index][0];
    final double bottom = spans[index][1];
    final List<String> ids = <String>[
      for (final GraphField field in fields)
        if (field.box.y >= top - 2.0 && field.box.y1 <= bottom + 2.0) field.id,
    ]..sort();
    sections.add(
      _Section(index: index, top: top, bottom: bottom, fieldIds: ids),
    );
  }
  return sections;
}

const List<String> _bulletChars = <String>[
  '-',
  '\u2013',
  '\u2014',
  '\u2022',
  '\u25aa',
  '\u25a1',
  '\u25cb',
  '\u25cf',
];
const List<String> _sentenceEndings = <String>['.', '!', '?', ';'];

bool _startsWithBullet(String text) {
  final String stripped = text.trim();
  return stripped.isNotEmpty && _bulletChars.contains(stripped.substring(0, 1));
}

bool _isOptionLine(String text) {
  final String stripped = text.trim();
  if (stripped.isEmpty) {
    return false;
  }
  if (_bulletChars.contains(stripped.substring(0, 1))) {
    return true;
  }
  final int words = wordCount(stripped);
  if (words <= 5 &&
      !_sentenceEndings.any((String suffix) => stripped.endsWith(suffix))) {
    return true;
  }
  return false;
}

bool _optionLikeRun(List<GraphLine> lines, GraphLayoutConfig config) {
  if (lines.length < config.optionMinLines) {
    return false;
  }
  final int bullets = lines
      .where((GraphLine line) => _startsWithBullet(line.text))
      .length;
  final int short = lines
      .where((GraphLine line) => _isOptionLine(line.text))
      .length;
  return bullets / lines.length >= config.optionMinBulletRatio ||
      short / lines.length >= config.optionMinShortRatio;
}

List<_OptionRegion> _inferOptionRegions(
  List<GraphField> fields,
  List<GraphLine> observations,
  List<_ColumnBand> columns,
  GraphLayoutConfig config,
) {
  if (fields.isEmpty || observations.isEmpty) {
    return <_OptionRegion>[];
  }
  final List<GraphLine> ordered = observations
      .where((GraphLine item) => item.box.width <= config.optionMaxLineWidthPt)
      .toList();
  _stableSort<GraphLine>(ordered, (GraphLine a, GraphLine b) {
    int result = _roundTo(a.box.x, 3).compareTo(_roundTo(b.box.x, 3));
    if (result != 0) {
      return result;
    }
    result = _roundTo(a.box.y, 3).compareTo(_roundTo(b.box.y, 3));
    if (result != 0) {
      return result;
    }
    return a.id.compareTo(b.id);
  });
  final List<_OptionRegion> regions = <_OptionRegion>[];
  final Set<String> used = <String>{};
  for (int index = 0; index < ordered.length; index++) {
    final GraphLine line = ordered[index];
    if (used.contains(line.id) || line.text.trim().isEmpty) {
      continue;
    }
    final List<GraphLine> run = <GraphLine>[line];
    for (final GraphLine candidate in ordered.skip(index + 1)) {
      if (used.contains(candidate.id)) {
        continue;
      }
      final GraphLine previous = run.last;
      final double gap = candidate.box.y - previous.box.y1;
      final double height = math.max(1.0, previous.box.height);
      final bool sameBand =
          bandOverlap(_boxBand(previous.box), _boxBand(candidate.box)) >= 0.55;
      if (!sameBand || gap < -2.0 || gap > config.optionMaxGapRatio * height) {
        continue;
      }
      run.add(candidate);
    }
    if (!_optionLikeRun(run, config)) {
      continue;
    }
    final double left = run
        .map((GraphLine item) => item.box.x)
        .reduce(math.min);
    final double right = run
        .map((GraphLine item) => item.box.x1)
        .reduce(math.max);
    final double bottom = run
        .map((GraphLine item) => item.box.y1)
        .reduce(math.max);
    final List<String> targets = <String>[];
    for (final GraphField field in fields) {
      if (field.fieldType == 'checkbox' || field.fieldType == 'radio') {
        continue;
      }
      if (bandOverlap(<double>[left, right], _boxBand(field.box)) < 0.55) {
        continue;
      }
      final double gap = field.box.y - bottom;
      if (gap >= -2.0 && gap <= config.optionMaxFieldGapPt) {
        targets.add(field.id);
      }
    }
    if (targets.isEmpty) {
      continue;
    }
    for (final GraphLine item in run) {
      used.add(item.id);
    }
    regions.add(
      _OptionRegion(
        id: 'opt-${run.first.id}',
        lines: List<GraphLine>.unmodifiable(run),
        targetFieldIds: targets.toList()..sort(),
      ),
    );
  }
  _stableSort<_OptionRegion>(regions, (_OptionRegion a, _OptionRegion b) {
    int result = _roundTo(a.top, 3).compareTo(_roundTo(b.top, 3));
    if (result != 0) {
      return result;
    }
    result = _roundTo(a.left, 3).compareTo(_roundTo(b.left, 3));
    if (result != 0) {
      return result;
    }
    return a.id.compareTo(b.id);
  });
  return regions;
}

List<List<GraphLine>> _splitRun(List<GraphLine> lines) {
  final List<List<GraphLine>> groups = <List<GraphLine>>[];
  for (final GraphLine line in lines) {
    final bool bullet = _startsWithBullet(line.text);
    if (groups.isEmpty) {
      groups.add(<GraphLine>[line]);
      continue;
    }
    final GraphLine previous = groups.last.last;
    final bool continues =
        !bullet &&
        (const <String>[
              '-',
              '\u00ad',
              '\u2010',
              '\u2011',
              ',',
              '/',
              '&',
              ':',
            ].any(
              (String suffix) => previous.text.trimRight().endsWith(suffix),
            ) ||
            (line.text.trimLeft().isNotEmpty &&
                _isLowerCaseRune(line.text.trimLeft().runes.first)));
    if (continues) {
      groups.last.add(line);
    } else {
      groups.add(<GraphLine>[line]);
    }
  }
  return groups;
}

List<List<GraphLine>> _regionUnits(_OptionRegion region) =>
    _splitRun(region.lines);

List<_TextBlock> _splitOptionBlocks(
  List<_TextBlock> blocks,
  GraphLayoutConfig config,
) {
  final List<_TextBlock> result = <_TextBlock>[];
  for (final _TextBlock block in blocks) {
    if (block.lines.length < 2) {
      result.add(block);
      continue;
    }
    final int bullets = block.lines
        .where((GraphLine line) => _startsWithBullet(line.text))
        .length;
    if (bullets < 2 && !_optionLikeRun(block.lines, config)) {
      result.add(block);
      continue;
    }
    final List<List<GraphLine>> groups = _splitRun(block.lines);
    if (groups.length < 2) {
      result.add(block);
      continue;
    }
    for (final List<GraphLine> group in groups) {
      final List<GraphBox> boxes = group
          .map((GraphLine line) => line.box)
          .toList();
      final double x0 = boxes.map((GraphBox box) => box.x).reduce(math.min);
      final double y0 = boxes.map((GraphBox box) => box.y).reduce(math.min);
      final double x1 = boxes.map((GraphBox box) => box.x1).reduce(math.max);
      final double y1 = boxes.map((GraphBox box) => box.y1).reduce(math.max);
      result.add(
        _TextBlock(
          id: group.last.id,
          pageIndex: group.first.pageIndex,
          index: block.index,
          text: group.map((GraphLine line) => line.text).join('\n'),
          box: GraphBox(x0, y0, x1 - x0, y1 - y0),
          confidence: group
              .map((GraphLine line) => line.confidence)
              .reduce(math.min),
          source: group.first.source,
          lines: List<GraphLine>.unmodifiable(group),
        ),
      );
    }
  }
  _stableSort<_TextBlock>(result, (_TextBlock a, _TextBlock b) {
    int result = a.pageIndex.compareTo(b.pageIndex);
    if (result != 0) {
      return result;
    }
    result = _roundTo(a.box.y, 3).compareTo(_roundTo(b.box.y, 3));
    if (result != 0) {
      return result;
    }
    result = _roundTo(a.box.x, 3).compareTo(_roundTo(b.box.x, 3));
    if (result != 0) {
      return result;
    }
    return a.id.compareTo(b.id);
  });
  return result;
}

final class _PageLayout {
  _PageLayout({
    required this.pageIndex,
    required this.fields,
    required this.columns,
    required this.rows,
    required this.sections,
    required this.optionRegions,
  }) {
    for (final GraphField field in fields) {
      _fieldById[field.id] = field;
    }
    for (final _ColumnBand column in columns) {
      for (final String fieldId in column.fieldIds) {
        _columnOf[fieldId] = column.index;
      }
    }
    for (final _RowBand row in rows) {
      for (final String fieldId in row.fieldIds) {
        _rowOf[fieldId] = row.index;
      }
    }
  }

  final int pageIndex;
  final List<GraphField> fields;
  final List<_ColumnBand> columns;
  final List<_RowBand> rows;
  final List<_Section> sections;
  final List<_OptionRegion> optionRegions;
  final Map<String, GraphField> _fieldById = <String, GraphField>{};
  final Map<String, int> _columnOf = <String, int>{};
  final Map<String, int> _rowOf = <String, int>{};

  GraphField? field(String fieldId) => _fieldById[fieldId];

  _ColumnBand? columnOf(String fieldId) {
    final int? index = _columnOf[fieldId];
    return index == null ? null : columns[index];
  }

  _RowBand? rowOf(String fieldId) {
    final int? index = _rowOf[fieldId];
    return index == null ? null : rows[index];
  }

  _Section? sectionOfBox(GraphBox box) {
    for (final _Section section in sections) {
      if (section.contains(box)) {
        return section;
      }
    }
    return null;
  }

  _Section? fieldSection(String fieldId) {
    final GraphField? field = this.field(fieldId);
    return field == null ? null : sectionOfBox(field.box);
  }

  Map<String, Object?> asMap() => <String, Object?>{
    'pageIndex': pageIndex,
    'sections': sections.length,
    'rows': rows.length,
    'columns': columns.length,
    'optionRegions': optionRegions.length,
    'repeatedRows': rows.length >= 3,
  };
}

_PageLayout _buildLayout(
  int pageIndex,
  List<GraphField> fields,
  List<GraphLine> observations,
  GraphLayoutConfig config,
) {
  final List<GraphField> pageFields = fields
      .where((GraphField item) => item.pageIndex == pageIndex)
      .toList();
  _stableSort<GraphField>(pageFields, (GraphField a, GraphField b) {
    int result = _roundTo(a.box.y, 3).compareTo(_roundTo(b.box.y, 3));
    if (result != 0) {
      return result;
    }
    result = _roundTo(a.box.x, 3).compareTo(_roundTo(b.box.x, 3));
    if (result != 0) {
      return result;
    }
    return a.id.compareTo(b.id);
  });
  final List<GraphLine> pageObservations = observations
      .where(
        (GraphLine item) =>
            item.pageIndex == pageIndex && item.text.trim().isNotEmpty,
      )
      .toList();
  _stableSort<GraphLine>(pageObservations, (GraphLine a, GraphLine b) {
    int result = _roundTo(a.box.y, 3).compareTo(_roundTo(b.box.y, 3));
    if (result != 0) {
      return result;
    }
    result = _roundTo(a.box.x, 3).compareTo(_roundTo(b.box.x, 3));
    if (result != 0) {
      return result;
    }
    return a.id.compareTo(b.id);
  });
  final List<_RowBand> rows = _inferRows(pageFields, config);
  final List<_ColumnBand> columns = _inferColumns(pageFields, rows, config);
  final List<_Section> sections = _inferSections(
    pageFields,
    pageObservations,
    rows,
    config,
  );
  final List<_OptionRegion> regions = _inferOptionRegions(
    pageFields,
    pageObservations,
    columns,
    config,
  );
  return _PageLayout(
    pageIndex: pageIndex,
    fields: List<GraphField>.unmodifiable(pageFields),
    columns: List<_ColumnBand>.unmodifiable(columns),
    rows: List<_RowBand>.unmodifiable(rows),
    sections: List<_Section>.unmodifiable(sections),
    optionRegions: List<_OptionRegion>.unmodifiable(regions),
  );
}

// ---------------------------------------------------------------------------
// Pair evidence and cost model (reference `assignment/cost.py`).
// ---------------------------------------------------------------------------

final class _PairEvidence {
  _PairEvidence({
    required this.relation,
    required this.gap,
    required this.horizontalOverlap,
    required this.verticalOverlap,
    required this.alignment,
    this.far = false,
    this.confidence = 1.0,
  });

  final String relation;
  final double gap;
  final double horizontalOverlap;
  final double verticalOverlap;
  final double alignment;
  bool far;
  bool ruleBetween = false;
  bool sameCell = false;
  bool columnHeader = false;
  bool otherColumn = false;
  bool valueLike = false;
  bool headingLike = false;
  final double confidence;

  Map<String, Object?> asMap() => <String, Object?>{
    'relation': relation,
    'gapPt': _roundTo(gap, 3),
    'horizontalOverlap': _roundTo(horizontalOverlap, 4),
    'verticalOverlap': _roundTo(verticalOverlap, 4),
    'alignment': _roundTo(alignment, 4),
    'far': far,
    'ruleBetween': ruleBetween,
    'sameCell': sameCell,
    'columnHeader': columnHeader,
    'otherColumn': otherColumn,
    'valueLike': valueLike,
    'headingLike': headingLike,
    'confidence': _roundTo(confidence, 4),
  };
}

const Map<String, Map<String, double>>
_relationBase = <String, Map<String, double>>{
  'right': <String, double>{'checkbox': 0.10, 'text': 0.26, 'multiline': 0.28},
  'left': <String, double>{'checkbox': 0.12, 'text': 0.10, 'multiline': 0.12},
  'above': <String, double>{'checkbox': 0.40, 'text': 0.14, 'multiline': 0.12},
  'group-header': <String, double>{
    'checkbox': 0.46,
    'text': 0.18,
    'multiline': 0.16,
  },
  'below': <String, double>{'checkbox': 0.34, 'text': 0.22, 'multiline': 0.24},
  'inside': <String, double>{'checkbox': 0.52, 'text': 0.50, 'multiline': 0.46},
};

double _gapScale(String relation, double unitHeight) {
  switch (relation) {
    case 'right':
    case 'left':
      return math.max(10.0, 0.9 * unitHeight);
    case 'above':
    case 'group-header':
      return math.max(18.0, 1.3 * unitHeight);
    case 'below':
      return math.max(10.0, 0.8 * unitHeight);
    case 'inside':
      return 1.0;
    default:
      return math.max(1.0, unitHeight);
  }
}

double _aboveAlignment(GraphBox unit, GraphBox box) {
  const double margin = 2.0;
  final bool contained = unit.x - margin <= box.x && box.x1 <= unit.x1 + margin;
  if (contained) {
    return 0.0;
  }
  final double distance = math.min(
    (unit.x - box.x).abs(),
    (unit.x1 - box.x1).abs(),
  );
  return distance / math.max(6.0, 0.35 * box.width);
}

_PairEvidence? _relationEvidenceBase(
  GraphBox unit,
  String text,
  double confidence,
  GraphField field,
) {
  final GraphBox box = field.box;
  final double uh = math.max(1.0, unit.height);
  final double fh = math.max(1.0, box.height);
  final double ox = _overlap1d(unit.x, unit.x1, box.x, box.x1);
  final double oy = _overlap1d(unit.y, unit.y1, box.y, box.y1);
  final double oxRatio = ox / math.max(1.0, math.min(unit.width, box.width));
  final double oyRatio = oy / math.max(1.0, math.min(uh, fh));
  final bool sameRow = oyRatio >= 0.45;

  if (unit.x >= box.x - 1.0 &&
      unit.y >= box.y - 1.0 &&
      unit.x1 <= box.x1 + 1.0 &&
      unit.y1 <= box.y1 + 1.0) {
    return _PairEvidence(
      relation: 'inside',
      gap: 0.0,
      horizontalOverlap: 1.0,
      verticalOverlap: 1.0,
      alignment: 0.0,
      confidence: confidence,
    );
  }
  if (unit.x >= box.x1 - 2.0 && sameRow) {
    final double gap = unit.x - box.x1;
    if (gap <= math.max(12.0, 0.45 * fh + 6.0)) {
      return _PairEvidence(
        relation: 'right',
        gap: math.max(0.0, gap),
        horizontalOverlap: oxRatio,
        verticalOverlap: oyRatio,
        alignment: (unit.cy - box.cy).abs() / math.max(4.0, 0.75 * uh),
        confidence: confidence,
      );
    }
  }
  if (unit.x1 <= box.x + 2.0 && sameRow) {
    final double gap = box.x - unit.x1;
    if (gap <= math.max(24.0, 0.65 * fh + 8.0)) {
      return _PairEvidence(
        relation: 'left',
        gap: math.max(0.0, gap),
        horizontalOverlap: oxRatio,
        verticalOverlap: oyRatio,
        alignment: (unit.cy - box.cy).abs() / math.max(4.0, 0.75 * uh),
        confidence: confidence,
      );
    }
  }
  final bool aboveOk =
      unit.y1 <= box.y + math.max(4.0, 0.6 * uh) && unit.cy < box.cy;
  if (aboveOk) {
    final double gap = math.max(0.0, box.y - unit.y1);
    final double nearLimit = math.max(28.0, 1.6 * math.max(fh, uh));
    final bool bandContained =
        unit.x >= box.x - 10.0 && unit.x1 <= box.x1 + 8.0;
    if (gap <= nearLimit && oxRatio >= 0.18) {
      return _PairEvidence(
        relation: 'above',
        gap: gap,
        horizontalOverlap: oxRatio,
        verticalOverlap: oyRatio,
        alignment: _aboveAlignment(unit, box),
        confidence: confidence,
      );
    }
    if (gap <= 320.0 && bandContained && oxRatio >= 0.35) {
      return _PairEvidence(
        relation: 'group-header',
        gap: gap,
        horizontalOverlap: oxRatio,
        verticalOverlap: oyRatio,
        alignment: _aboveAlignment(unit, box),
        far: true,
        confidence: confidence,
      );
    }
  }
  if (unit.y >= box.y1 - 2.0 && unit.cy > box.cy) {
    final double gap = unit.y - box.y1;
    if (gap <= math.max(10.0, 0.45 * fh) && oxRatio >= 0.30) {
      return _PairEvidence(
        relation: 'below',
        gap: math.max(0.0, gap),
        horizontalOverlap: oxRatio,
        verticalOverlap: oyRatio,
        alignment: _aboveAlignment(unit, box),
        confidence: confidence,
      );
    }
  }
  return null;
}

double _pairCost(
  GraphBox observationBox,
  String observationText,
  double observationConfidence,
  GraphField field,
  _PairEvidence evidence,
  GraphCostWeights weights, {
  bool hasRowOption = false,
  Map<String, double>? into,
}) {
  final String fieldType =
      (field.fieldType == 'text' || field.fieldType == 'multiline')
      ? field.fieldType
      : 'checkbox';
  final String relation = evidence.relation;
  final double uh = math.max(1.0, observationBox.height);
  final Map<String, double> terms = into ?? <String, double>{};
  terms.clear();

  final double? baseValue = _relationBase[relation]?[fieldType];
  final double base = baseValue ?? _relationBase[relation]?['text'] ?? 0.5;
  terms['base'] = base;

  final double scale = _gapScale(relation, uh);
  double gapTerm = math.min(1.6, math.max(0.0, evidence.gap) / scale);
  if (evidence.columnHeader) {
    gapTerm *= 0.35;
  }
  terms['gap'] = weights.gap * gapTerm;
  terms['alignment'] =
      weights.alignment * math.min(1.5, math.max(0.0, evidence.alignment));
  final double overlapTerm = (relation == 'right' || relation == 'left')
      ? 1.0 - math.min(1.0, evidence.verticalOverlap)
      : 1.0 - math.min(1.0, evidence.horizontalOverlap);
  terms['overlap'] = weights.overlap * math.max(0.0, overlapTerm);

  double shape = 0.0;
  if (isValueLike(observationText)) {
    shape += 1.0;
  }
  if (observationText.length > 110) {
    shape += 0.25;
  }
  if (observationText.trimRight().endsWith(':')) {
    shape -= 0.10;
  }
  if ((relation == 'above' || relation == 'group-header') &&
      isHeadingLike(observationText)) {
    shape -= 0.07;
  }
  terms['shape'] = weights.shape * shape;

  double structure = 0.0;
  if (evidence.columnHeader) {
    structure -= 0.50;
  }
  if (evidence.otherColumn) {
    structure += 1.0;
  }
  if (evidence.sameCell) {
    structure -= 0.25;
  }
  if ((relation == 'above' || relation == 'group-header') &&
      evidence.ruleBetween &&
      !evidence.columnHeader) {
    structure += 1.0;
  }
  if ((relation == 'right' || relation == 'left') && evidence.ruleBetween) {
    structure -= 0.25;
  }
  if (relation == 'group-header' && evidence.far && !evidence.columnHeader) {
    structure += 0.15;
  }
  terms['structure'] = weights.structure * structure;

  terms['confidence'] =
      weights.confidence * math.max(0.0, 1.0 - evidence.confidence);
  if (evidence.confidence < 0.55) {
    terms['confidence'] = terms['confidence']! + 0.08;
  }

  double uncertainty = 0.0;
  if (field.box.height < 4.0 || field.box.width < 4.0) {
    uncertainty += 0.6;
  }
  if (uh < 3.0 || uh > 22.0) {
    uncertainty += 0.4;
  }
  if (evidence.sameCell || evidence.relation == 'inside') {
    uncertainty += 0.2;
  }
  terms['uncertainty'] = weights.uncertainty * uncertainty;

  if (fieldType == 'checkbox') {
    if ((relation == 'above' || relation == 'group-header') && hasRowOption) {
      terms['type'] = weights.checkboxWithOptionAbovePenalty;
    } else if (relation == 'above' || relation == 'group-header') {
      terms['type'] = 0.02;
    } else if (relation == 'inside') {
      terms['type'] = 0.12;
    } else {
      terms['type'] = 0.0;
    }
    if (wordCount(observationText) > 9) {
      terms['type'] = terms['type']! + 0.06;
    }
  } else {
    if (relation == 'right') {
      terms['type'] = 0.10;
    } else if (relation == 'inside') {
      terms['type'] = 0.05;
    } else if ((relation == 'above' || relation == 'group-header') &&
        hasRowOption &&
        wordCount(observationText) <= 2) {
      terms['type'] = weights.textWithOptionAbovePenalty;
    } else {
      terms['type'] = 0.0;
    }
    if (evidence.far && evidence.gap > 200.0) {
      terms['type'] = terms['type']! + 0.05;
    }
  }

  double total = 0.0;
  for (final double value in terms.values) {
    total += value;
  }
  return math.max(0.0, math.min(1.4, total));
}

// ---------------------------------------------------------------------------
// Graph units, hierarchy terms and capacities (reference `graph_assignment`).
// ---------------------------------------------------------------------------

const List<String> _headerKinds = <String>[
  'column',
  'row-group',
  'group',
  'option-group',
];

final class _GraphUnit {
  const _GraphUnit({
    required this.id,
    required this.pageIndex,
    required this.text,
    required this.box,
    required this.confidence,
    required this.lines,
    this.kind = 'label',
    this.domain = const <String>[],
    this.regionId,
    this.isWindow = false,
  });

  final String id;
  final int pageIndex;
  final String text;
  final GraphBox box;
  final double confidence;
  final List<GraphLine> lines;
  final String kind;
  final List<String> domain;
  final String? regionId;
  final bool isWindow;

  GraphLine get anchor => lines.last;
}

_GraphUnit _unitFromBlock(_TextBlock block) => _GraphUnit(
  id: block.id,
  pageIndex: block.pageIndex,
  text: block.text,
  box: block.box,
  confidence: block.confidence,
  lines: block.lines,
);

_GraphUnit _windowUnit(
  String regionId,
  List<GraphLine> lines,
  List<String> domain,
) {
  final List<GraphBox> boxes = lines.map((GraphLine line) => line.box).toList();
  final double x0 = boxes.map((GraphBox box) => box.x).reduce(math.min);
  final double y0 = boxes.map((GraphBox box) => box.y).reduce(math.min);
  final double x1 = boxes.map((GraphBox box) => box.x1).reduce(math.max);
  final double y1 = boxes.map((GraphBox box) => box.y1).reduce(math.max);
  return _GraphUnit(
    id: 'win-$regionId-${lines.first.id}-${lines.last.id}',
    pageIndex: lines.first.pageIndex,
    text: lines.map((GraphLine line) => line.text).join('\n'),
    box: GraphBox(x0, y0, x1 - x0, y1 - y0),
    confidence: lines.map((GraphLine line) => line.confidence).reduce(math.min),
    lines: List<GraphLine>.unmodifiable(lines),
    kind: 'window',
    domain: List<String>.of(domain)..sort(),
    regionId: regionId,
    isWindow: true,
  );
}

List<_GraphUnit> _buildUnits(
  int pageIndex,
  List<GraphLine> observations,
  _PageLayout layout,
  GraphConfig config,
) {
  List<_TextBlock> blocks = _buildBlocks(
    observations
        .where((GraphLine item) => item.pageIndex == pageIndex)
        .toList(),
    config.block,
  );
  if (config.splitOptionBlocks) {
    blocks = _splitOptionBlocks(blocks, config.layout);
  }
  final List<_GraphUnit> units = blocks.map(_unitFromBlock).toList();
  if (config.useLayout && config.useOptionRegions) {
    final Map<String, GraphField> fields = <String, GraphField>{
      for (final GraphField item in layout.fields) item.id: item,
    };
    for (final _OptionRegion region in layout.optionRegions) {
      if (region.targetFieldIds.isEmpty) {
        continue;
      }
      final List<List<GraphLine>> optionGroups = _regionUnits(region);
      if (optionGroups.isEmpty) {
        continue;
      }
      for (final String fieldId in region.targetFieldIds) {
        final GraphField? target = fields[fieldId];
        if (target == null) {
          continue;
        }
        final List<List<GraphLine>> windows = _bestWindows(
          optionGroups,
          target,
          config,
        );
        units.addAll(
          windows.map(
            (List<GraphLine> window) =>
                _windowUnit(region.id, window, region.targetFieldIds),
          ),
        );
      }
    }
  }
  final Map<String, _GraphUnit> unique = <String, _GraphUnit>{};
  for (final _GraphUnit unit in units) {
    if (!hasLetters(unit.text)) {
      continue;
    }
    unique.putIfAbsent(unit.id, () => unit);
  }
  final List<_GraphUnit> result = unique.values.toList();
  _stableSort<_GraphUnit>(result, (_GraphUnit a, _GraphUnit b) {
    int result = _roundTo(a.box.y, 3).compareTo(_roundTo(b.box.y, 3));
    if (result != 0) {
      return result;
    }
    result = _roundTo(a.box.x, 3).compareTo(_roundTo(b.box.x, 3));
    if (result != 0) {
      return result;
    }
    return a.id.compareTo(b.id);
  });
  return result;
}

List<List<GraphLine>> _bestWindows(
  List<List<GraphLine>> groups,
  GraphField target,
  GraphConfig config, {
  int limit = 4,
}) {
  final List<_ScoredWindow> scored = <_ScoredWindow>[];
  final int maxLines = math.max(1, config.layout.optionWindowMaxLines);
  for (int end = 0; end < groups.length; end++) {
    for (int length = 1; length <= maxLines; length++) {
      final int start = end - length + 1;
      if (start < 0) {
        continue;
      }
      final List<GraphLine> window = <GraphLine>[
        for (final List<GraphLine> group in groups.sublist(start, end + 1))
          ...group,
      ];
      final List<GraphBox> boxes = window
          .map((GraphLine line) => line.box)
          .toList();
      final double x0 = boxes.map((GraphBox box) => box.x).reduce(math.min);
      final double x1 = boxes.map((GraphBox box) => box.x1).reduce(math.max);
      final double y1 = boxes.map((GraphBox box) => box.y1).reduce(math.max);
      final double gap = target.box.y - y1;
      if (gap < -2.0 || gap > config.layout.optionMaxFieldGapPt) {
        continue;
      }
      if (bandOverlap(<double>[x0, x1], _boxBand(target.box)) < 0.55) {
        continue;
      }
      final double height = math.max(
        1.0,
        y1 - boxes.map((GraphBox box) => box.y).reduce(math.min),
      );
      final double heightTerm =
          (height - math.max(1.0, target.box.height)).abs() /
          math.max(1.0, target.box.height);
      final double score = heightTerm + 0.002 * math.max(0.0, gap);
      scored.add(_ScoredWindow(score: _roundTo(score, 6), lines: window));
    }
  }
  scored.sort((_ScoredWindow a, _ScoredWindow b) {
    int result = a.score.compareTo(b.score);
    if (result != 0) {
      return result;
    }
    result = a.lines.first.id.compareTo(b.lines.first.id);
    if (result != 0) {
      return result;
    }
    return a.lines.last.id.compareTo(b.lines.last.id);
  });
  final List<List<GraphLine>> chosen = <List<GraphLine>>[];
  final Set<String> seen = <String>{};
  for (final _ScoredWindow entry in scored) {
    final String key = entry.lines
        .map((GraphLine line) => line.id)
        .join('\u001f');
    if (seen.contains(key)) {
      continue;
    }
    seen.add(key);
    chosen.add(entry.lines);
    if (chosen.length >= limit) {
      break;
    }
  }
  return chosen;
}

final class _ScoredWindow {
  const _ScoredWindow({required this.score, required this.lines});

  final double score;
  final List<GraphLine> lines;
}

bool _sameSection(_PageLayout layout, GraphBox unitBox, GraphField field) {
  final _Section? unitSection = layout.sectionOfBox(unitBox);
  final _Section? fieldSection = layout.fieldSection(field.id);
  if (unitSection == null || fieldSection == null) {
    return true;
  }
  return unitSection.index == fieldSection.index;
}

List<String> _headerDomain(
  _GraphUnit unit,
  _PageLayout layout,
  GraphConfig config,
) {
  final List<GraphField> candidates = <GraphField>[];
  for (final GraphField field in layout.fields) {
    final double gap = field.box.y - unit.box.y1;
    if (gap < -2.0 || gap > config.layout.headerMaxGapPt) {
      continue;
    }
    if (bandOverlap(_boxBand(unit.box), _boxBand(field.box)) <
        config.layout.headerMinBandOverlap) {
      continue;
    }
    if (config.useLayout &&
        config.useSections &&
        !_sameSection(layout, unit.box, field)) {
      continue;
    }
    candidates.add(field);
  }
  if (candidates.length < 2) {
    return <String>[];
  }
  if (!config.useLayout) {
    return (candidates.map((GraphField item) => item.id).toList()..sort());
  }

  final Map<int, List<GraphField>> columnCounts = <int, List<GraphField>>{};
  for (final GraphField field in candidates) {
    final _ColumnBand? column = layout.columnOf(field.id);
    final int key = column?.index ?? -1;
    columnCounts.putIfAbsent(key, () => <GraphField>[]).add(field);
  }
  int bestKey = -1;
  List<GraphField>? bestMembers;
  for (final MapEntry<int, List<GraphField>> entry in columnCounts.entries) {
    final List<GraphField> members = entry.value;
    if (bestMembers == null) {
      bestKey = entry.key;
      bestMembers = members;
      continue;
    }
    final double bestTop = bestMembers
        .map((GraphField member) => member.box.y)
        .reduce(math.min);
    final double top = members
        .map((GraphField member) => member.box.y)
        .reduce(math.min);
    final List<Object> key = <Object>[members.length, -top];
    final List<Object> bestKeyTuple = <Object>[bestMembers.length, -bestTop];
    if (_compareKeys(key, bestKeyTuple) > 0) {
      bestKey = entry.key;
      bestMembers = members;
    }
  }
  final List<GraphField> members = bestMembers ?? <GraphField>[];
  final _ColumnBand? column = bestKey >= 0 ? layout.columns[bestKey] : null;
  if (members.length >= 2) {
    if (column != null &&
        unit.box.width >
            config.layout.headerMaxWidthRatio * math.max(1.0, column.width)) {
      return <String>[];
    }
    return (members.map((GraphField item) => item.id).toList()..sort());
  }
  final Set<int> rowIndexes = <int>{
    for (final GraphField field in candidates)
      if (layout.rowOf(field.id) != null) layout.rowOf(field.id)!.index,
  };
  if (rowIndexes.length == 1 && columnCounts.length >= 2) {
    return (candidates.map((GraphField item) => item.id).toList()..sort());
  }
  return <String>[];
}

String? _classifyHeader(
  _GraphUnit unit,
  _PageLayout layout,
  List<String> domain,
  GraphConfig config,
) {
  if (domain.length < 2) {
    return null;
  }
  final List<GraphField> fields = <GraphField>[
    for (final String fieldId in domain)
      if (layout.field(fieldId) != null) layout.field(fieldId)!,
  ];
  if (fields.isEmpty) {
    return null;
  }
  final Set<int> rows = <int>{
    for (final GraphField field in fields)
      if (layout.rowOf(field.id) != null) layout.rowOf(field.id)!.index,
  };
  final Set<int> columns = <int>{
    for (final GraphField field in fields)
      if (layout.columnOf(field.id) != null) layout.columnOf(field.id)!.index,
  };
  final GraphField nearest = fields.reduce((GraphField a, GraphField b) {
    final List<Object> keyA = <Object>[
      _roundTo(math.max(0.0, a.box.y - unit.box.y1), 3),
      a.id,
    ];
    final List<Object> keyB = <Object>[
      _roundTo(math.max(0.0, b.box.y - unit.box.y1), 3),
      b.id,
    ];
    return _compareKeys(keyA, keyB) <= 0 ? a : b;
  });
  if (config.useTypeCompat &&
      (nearest.fieldType == 'checkbox' || nearest.fieldType == 'radio')) {
    return 'option-group';
  }
  if (columns.length == 1) {
    return 'column';
  }
  if (rows.length == 1) {
    return 'row-group';
  }
  return 'group';
}

bool _isRowOptionText(_GraphUnit unit, _PageLayout layout) {
  for (final GraphField field in layout.fields) {
    if (field.fieldType != 'checkbox' && field.fieldType != 'radio') {
      continue;
    }
    final double vertical =
        math.min(unit.box.y1, field.box.y1) - math.max(unit.box.y, field.box.y);
    final double shorter = math.min(
      math.max(1.0, unit.box.height),
      math.max(1.0, field.box.height),
    );
    if (shorter <= 0 || vertical < 0.5 * shorter) {
      continue;
    }
    final double gap = unit.box.x - field.box.x1;
    if (gap >= -2.0 && gap <= 20.0) {
      return true;
    }
  }
  return false;
}

Map<String, String> _primaryHeaders(
  List<_GraphUnit> units,
  Map<String, _HeaderInfo> headerInfo,
  _PageLayout layout,
  GraphConfig config,
) {
  final Map<String, List<Object>> best = <String, List<Object>>{};
  for (final _GraphUnit unit in units) {
    final _HeaderInfo? info = headerInfo[unit.id];
    if (info == null) {
      continue;
    }
    if (!_headerKinds.contains(info.kind)) {
      continue;
    }
    if (info.kind == 'option-group') {
      continue;
    }
    for (final String fieldId in info.domain) {
      final GraphField? field = layout.field(fieldId);
      if (field == null) {
        continue;
      }
      if (field.fieldType == 'checkbox' || field.fieldType == 'radio') {
        continue;
      }
      final _ColumnBand? column = layout.columnOf(fieldId);
      final double alignment = column != null
          ? bandOverlap(_boxBand(unit.box), column.band)
          : 0.0;
      if (alignment < 0.85) {
        continue;
      }
      final double gap = math.max(0.0, field.box.y - unit.box.y1);
      final double columnWidth = math.max(
        1.0,
        column != null ? column.width : unit.box.width,
      );
      if (unit.box.width > 1.35 * columnWidth) {
        continue;
      }
      final double score = alignment - 0.012 * gap;
      final List<Object> key = <Object>[
        _roundTo(score, 6),
        -_roundTo(gap, 3),
        -_roundTo(unit.box.y, 3),
        unit.id,
      ];
      final List<Object>? previous = best[fieldId];
      if (previous == null || _compareKeys(key, previous) > 0) {
        best[fieldId] = key;
      }
    }
  }
  return <String, String>{
    for (final MapEntry<String, List<Object>> entry in best.entries)
      entry.key: entry.value.last as String,
  };
}

bool _fieldHasLocalLabel(
  _GraphUnit unit,
  GraphField field,
  GraphCostWeights weights,
) {
  final _PairEvidence? evidence = _relationEvidenceBase(
    unit.box,
    unit.text,
    unit.confidence,
    field,
  );
  if (evidence == null) {
    return false;
  }
  if (!<String>[
    'right',
    'left',
    'inside',
    'below',
  ].contains(evidence.relation)) {
    return false;
  }
  final double cost = _pairCost(
    unit.box,
    unit.text,
    unit.confidence,
    field,
    evidence,
    weights,
  );
  return cost <= 0.60;
}

Map<String, double> _hierarchyTerms(
  _GraphUnit unit,
  GraphField field,
  _PairEvidence evidence,
  _PageLayout layout,
  Map<String, _HeaderInfo> headerInfo,
  Map<String, String> primaryHeaders,
  GraphConfig config,
  bool hasLocalLabel,
) {
  final Map<String, double> terms = <String, double>{};
  if (!config.useLayout) {
    return terms;
  }
  double sectionTerm = 0.0;
  if (config.useSections && !_sameSection(layout, unit.box, field)) {
    sectionTerm += config.sectionCrossPenalty;
  }
  terms['section'] = sectionTerm;

  double columnTerm = 0.0;
  final _ColumnBand? column = layout.columnOf(field.id);
  if (column != null &&
      bandOverlap(_boxBand(unit.box), column.band) >=
          config.layout.headerMinBandOverlap) {
    if (_headerKinds.contains(unit.kind)) {
      columnTerm -= 0.04;
    }
  }
  if ((evidence.relation == 'above' || evidence.relation == 'group-header') &&
      _headerKinds.contains(unit.kind)) {
    if (evidence.gap > 90.0 &&
        column != null &&
        column.alignment(unit.box) < 0.35) {
      columnTerm += 0.10;
    }
  }
  terms['column'] = columnTerm;

  double headerTerm = 0.0;
  final _HeaderInfo? info = headerInfo[unit.id];
  if (info != null && _headerKinds.contains(info.kind)) {
    headerTerm -= 0.03;
    if (config.useHeaders && info.domain.length >= 2) {
      headerTerm -= config.headerReusePenalty;
    }
    if (hasLocalLabel &&
        field.fieldType != 'checkbox' &&
        field.fieldType != 'radio') {
      headerTerm += config.localLabelHeaderPenalty;
    }
    if (config.useTypeCompat) {
      if ((field.fieldType == 'checkbox' || field.fieldType == 'radio') &&
          (evidence.relation == 'right' || evidence.relation == 'left')) {
        headerTerm -= 0.02;
      }
      if (info.kind == 'option-group' &&
          field.fieldType != 'checkbox' &&
          field.fieldType != 'radio') {
        headerTerm += 0.35;
      }
    }
    final String? primary = primaryHeaders[field.id];
    if (config.useTypeCompat &&
        field.fieldType != 'checkbox' &&
        field.fieldType != 'radio' &&
        primary != null &&
        primary != unit.id) {
      headerTerm += 0.80;
    }
  }
  terms['header'] = headerTerm;

  double readingTerm = 0.0;
  if (evidence.relation == 'below') {
    readingTerm += (field.fieldType == 'checkbox' || field.fieldType == 'radio')
        ? 0.10
        : 0.20;
  }
  terms['reading'] = readingTerm;

  double windowTerm = 0.0;
  if (unit.isWindow) {
    final double heightDelta =
        (unit.box.height - math.max(1.0, field.box.height)).abs() /
        math.max(1.0, field.box.height);
    windowTerm += config.windowHeightWeight * math.min(2.0, heightDelta);
    if (evidence.gap <= 8.0) {
      windowTerm -= config.windowNearBonus;
    }
  }
  terms['window'] = windowTerm;

  // `cell` follows `column` in the reference insertion order.
  double cellTerm = 0.0;
  if (!_headerKinds.contains(unit.kind) &&
      <String>['above', 'group-header', 'inside'].contains(evidence.relation)) {
    // `layout.cell_for` is structural evidence from reconstructed rules; the
    // reference graph solve is called with `structures=None`, so this term is
    // zero in every frozen golden. A caller-supplied cell model can be added
    // without changing the decision model (see the TODO in the report).
    cellTerm = 0.0;
  }
  // Re-insert in reference order: section, column, cell, header, reading, window.
  final Map<String, double> ordered = <String, double>{
    'section': terms['section']!,
    'column': terms['column']!,
    'cell': cellTerm,
    'header': terms['header']!,
    'reading': terms['reading']!,
    'window': terms['window']!,
  };
  return ordered;
}

double _annotatedCost(
  _GraphUnit unit,
  GraphField field,
  _PairEvidence evidence,
  _PageLayout layout,
  Map<String, _HeaderInfo> headerInfo,
  Map<String, String> primaryHeaders,
  GraphConfig config,
  bool hasLocalLabel,
  bool hasRowOption,
  Map<String, double> mergedOut,
) {
  final Map<String, double> baseTerms = <String, double>{};
  final double base = _pairCost(
    unit.box,
    unit.text,
    unit.confidence,
    field,
    evidence,
    config.weights,
    hasRowOption: hasRowOption,
    into: baseTerms,
  );
  final Map<String, double> extra = _hierarchyTerms(
    unit,
    field,
    evidence,
    layout,
    headerInfo,
    primaryHeaders,
    config,
    hasLocalLabel,
  );
  double total = base;
  for (final double value in extra.values) {
    total += value;
  }
  final Map<String, double> merged = <String, double>{...baseTerms, ...extra};
  for (final MapEntry<String, double> entry in merged.entries) {
    mergedOut[entry.key] = _roundTo(entry.value, 6);
  }
  return math.max(0.0, math.min(1.4, total));
}

Map<String, int> _capacities(
  List<_GraphUnit> units,
  Map<String, _HeaderInfo> headerInfo,
  GraphConfig config,
) {
  final Map<String, int> capacities = <String, int>{};
  for (final _GraphUnit unit in units) {
    final _HeaderInfo? info = headerInfo[unit.id];
    int capacity = 1;
    if (config.useHeaders &&
        info != null &&
        _headerKinds.contains(info.kind) &&
        info.domain.length >= 2) {
      capacity = math.min(config.maxHeaderCapacity, info.domain.length);
    } else if (unit.isWindow && config.useOptionRegions) {
      final int regionCapacity = math.max(2, unit.domain.length);
      capacity = math.min(config.maxHeaderCapacity, regionCapacity);
    }
    capacities[unit.id] = capacity;
  }
  return capacities;
}

final class _HeaderInfo {
  const _HeaderInfo(this.kind, this.domain);

  final String kind;
  final List<String> domain;
}

final class _GraphPair {
  const _GraphPair({
    required this.fieldId,
    required this.unitId,
    required this.cost,
    required this.evidence,
    required this.terms,
    this.headerKind,
  });

  final String fieldId;
  final String unitId;
  final double cost;
  final _PairEvidence evidence;
  final Map<String, double> terms;
  final String? headerKind;
}

// ---------------------------------------------------------------------------
// Deterministic capacitated assignment.
// ---------------------------------------------------------------------------

const double _primaryScale = 1.0e9;
const double _big = 1.0e6;
const double _secondaryRange = 18446744073709551616.0; // 2^64

double _stableEdgeRank(String first, String second) {
  final List<int> digest = sha256
      .convert(utf8.encode('$first\u001f$second'))
      .bytes;
  int value = 0;
  for (int i = 0; i < 8; i++) {
    value = (value << 8) | digest[i];
  }
  // Dart ints are 64-bit signed; the reference divides an unsigned 64-bit
  // integer. Reconstruct the unsigned value when the top bit is set.
  final double unsigned = value < 0
      ? value + _secondaryRange
      : value.toDouble();
  return unsigned / _secondaryRange;
}

/// Rectangular Hungarian assignment (rows <= columns), 1-based potentials.
List<int> _hungarian(List<List<double>> cost) {
  final int n = cost.length;
  if (n == 0) {
    return <int>[];
  }
  final int m = cost.first.length;
  final List<double> u = List<double>.filled(n + 1, 0.0);
  final List<double> v = List<double>.filled(m + 1, 0.0);
  final List<int> p = List<int>.filled(m + 1, 0);
  final List<int> way = List<int>.filled(m + 1, 0);
  for (int i = 1; i <= n; i++) {
    p[0] = i;
    int j0 = 0;
    final List<double> minv = List<double>.filled(m + 1, double.infinity);
    final List<bool> used = List<bool>.filled(m + 1, false);
    do {
      used[j0] = true;
      final int i0 = p[j0];
      double delta = double.infinity;
      int j1 = 0;
      for (int j = 1; j <= m; j++) {
        if (used[j]) {
          continue;
        }
        final double cur = cost[i0 - 1][j - 1] - u[i0] - v[j];
        if (cur < minv[j]) {
          minv[j] = cur;
          way[j] = j0;
        }
        if (minv[j] < delta) {
          delta = minv[j];
          j1 = j;
        }
      }
      for (int j = 0; j <= m; j++) {
        if (used[j]) {
          u[p[j]] += delta;
          v[j] -= delta;
        } else {
          minv[j] -= delta;
        }
      }
      j0 = j1;
    } while (p[j0] != 0);
    do {
      final int j1 = way[j0];
      p[j0] = p[j1];
      j0 = j1;
    } while (j0 != 0);
  }
  final List<int> assignment = List<int>.filled(n, -1);
  for (int j = 1; j <= m; j++) {
    if (p[j] != 0 && p[j] - 1 < n) {
      assignment[p[j] - 1] = j - 1;
    }
  }
  return assignment;
}

final class _SolvePageResult {
  const _SolvePageResult({required this.chosen, required this.detail});

  final Map<String, _ChosenPair> chosen;
  final Map<String, Map<String, int>> detail;
}

final class _ChosenPair {
  const _ChosenPair(this.unit, this.pair);

  final _GraphUnit? unit;
  final _GraphPair? pair;
}

_SolvePageResult _solvePage(
  List<GraphField> fields,
  List<_GraphUnit> units,
  Map<String, _GraphPair> costs,
  Map<String, int> capacities,
  double unresolvedPenalty,
  Set<String> banned,
) {
  final Set<String> usedUnitIds = <String>{
    for (final String key in costs.keys) key.split('\u001f').last,
  };
  final List<_GraphUnit> activeUnits = <_GraphUnit>[
    for (final _GraphUnit unit in units)
      if (usedUnitIds.contains(unit.id)) unit,
  ];
  final List<_UnitSlot> slots = <_UnitSlot>[];
  for (final _GraphUnit unit in activeUnits) {
    final int capacity = capacities[unit.id] ?? 1;
    for (int index = 0; index < capacity; index++) {
      slots.add(_UnitSlot(unit: unit, index: index));
    }
  }
  final int nFields = fields.length;
  final int nSlots = slots.length;
  final double forbidden = _big * _primaryScale;
  final List<List<double>> matrix = List<List<double>>.generate(nFields, (
    int row,
  ) {
    final GraphField field = fields[row];
    final List<double> values = List<double>.filled(
      nSlots + nFields,
      forbidden,
    );
    for (int column = 0; column < nSlots; column++) {
      final _UnitSlot slot = slots[column];
      if (banned.contains('${field.id}\u001f${slot.unit.id}')) {
        continue;
      }
      final _GraphPair? pair = costs['${field.id}\u001f${slot.unit.id}'];
      if (pair == null) {
        continue;
      }
      values[column] =
          pair.cost * _primaryScale +
          _stableEdgeRank(field.id, '${slot.unit.id}:${slot.index}');
    }
    values[nSlots + row] =
        unresolvedPenalty * _primaryScale +
        _stableEdgeRank(field.id, '__unresolved__');
    return values;
  });
  final List<int> assignment = _hungarian(matrix);
  final Map<String, _ChosenPair> chosen = <String, _ChosenPair>{};
  final Map<String, Map<String, int>> detail = <String, Map<String, int>>{};
  for (int row = 0; row < nFields; row++) {
    final GraphField field = fields[row];
    final int column = assignment[row];
    if (column < 0 || column >= nSlots) {
      chosen[field.id] = const _ChosenPair(null, null);
      continue;
    }
    final _UnitSlot slot = slots[column];
    chosen[field.id] = _ChosenPair(
      slot.unit,
      costs['${field.id}\u001f${slot.unit.id}'],
    );
    detail[field.id] = <String, int>{
      'slotIndex': slot.index,
      'capacity': capacities[slot.unit.id] ?? 1,
    };
  }
  return _SolvePageResult(chosen: chosen, detail: detail);
}

final class _UnitSlot {
  const _UnitSlot({required this.unit, required this.index});

  final _GraphUnit unit;
  final int index;
}

// ---------------------------------------------------------------------------
// Public result model.
// ---------------------------------------------------------------------------

/// One final assignment of one field.
final class GraphAssignment {
  const GraphAssignment({
    required this.fieldId,
    required this.pageIndex,
    required this.fieldType,
    required this.box,
    required this.status,
    this.sourceType,
    this.label,
    this.canonicalLabel,
    this.observationId,
    this.cost,
    this.margin,
    this.runnerUp,
    this.sharedWith = const <String>[],
    this.evidence = const <String, Object?>{},
  });

  final String fieldId;
  final int pageIndex;

  /// Normalised graph type (`text`, `multiline`, `checkbox`).
  final String fieldType;

  /// Original mapped suggestion type before graph normalisation
  /// (`date`, `number`, `signature` stay text-like for geometry evidence).
  final String? sourceType;
  final GraphBox box;

  /// `assigned`, `ambiguous` or `unresolved`.
  final String status;
  final String? label;
  final String? canonicalLabel;
  final String? observationId;
  final double? cost;
  final double? margin;
  final Map<String, Object?>? runnerUp;
  final List<String> sharedWith;
  final Map<String, Object?> evidence;

  GraphAssignment copyWith({
    String? status,
    String? sourceType,
    String? label,
    String? canonicalLabel,
    String? observationId,
    Map<String, Object?>? evidence,
  }) {
    return GraphAssignment(
      fieldId: fieldId,
      pageIndex: pageIndex,
      fieldType: fieldType,
      sourceType: sourceType ?? this.sourceType,
      box: box,
      status: status ?? this.status,
      label: label ?? this.label,
      canonicalLabel: canonicalLabel ?? this.canonicalLabel,
      observationId: observationId ?? this.observationId,
      cost: cost,
      margin: margin,
      runnerUp: runnerUp,
      sharedWith: sharedWith,
      evidence: evidence ?? this.evidence,
    );
  }

  Map<String, Object?> toMap() => <String, Object?>{
    'fieldId': fieldId,
    'pageIndex': pageIndex,
    'fieldType': fieldType,
    'sourceType': sourceType,
    'box': box.asMap(),
    'status': status,
    'label': label,
    'canonicalLabel': canonicalLabel,
    'observationId': observationId,
    'cost': cost,
    'margin': margin,
    'runnerUp': runnerUp,
    'sharedWith': sharedWith,
    'evidence': evidence,
  };
}

/// One page's assignments.
final class GraphPageResult {
  const GraphPageResult({
    required this.pageIndex,
    required this.assignments,
    required this.observations,
    required this.candidates,
    required this.sharedLabels,
  });

  final int pageIndex;
  final List<GraphAssignment> assignments;
  final int observations;
  final int candidates;
  final int sharedLabels;
}

/// Document result.
final class GraphAssignmentResult {
  const GraphAssignmentResult({
    required this.documentId,
    required this.textSource,
    required this.pages,
    required this.config,
  });

  final String documentId;
  final String textSource;
  final List<GraphPageResult> pages;
  final Map<String, Object?> config;
}

// ---------------------------------------------------------------------------
// Document solve (reference `solve_graph_document`).
// ---------------------------------------------------------------------------

String _pairKey(String fieldId, String unitId) => '$fieldId\u001f$unitId';

double _boxGap(GraphBox first, GraphBox second) {
  final double dx = math.max(
    0.0,
    math.max(first.x - second.x1, second.x - first.x1),
  );
  final double dy = math.max(
    0.0,
    math.max(first.y - second.y1, second.y - first.y1),
  );
  return math.sqrt(dx * dx + dy * dy);
}

GraphLine _anchorLine(_GraphUnit unit, GraphField field) {
  GraphLine best = unit.lines.first;
  List<Object> bestKey = <Object>[
    _roundTo(_boxGap(best.box, field.box), 3),
    best.id,
  ];
  for (final GraphLine line in unit.lines.skip(1)) {
    final List<Object> key = <Object>[
      _roundTo(_boxGap(line.box, field.box), 3),
      line.id,
    ];
    if (_compareKeys(key, bestKey) < 0) {
      best = line;
      bestKey = key;
    }
  }
  return best;
}

(double, Map<String, Object?>?) _runnerUp(
  GraphField field,
  Map<String, _GraphPair> costs,
  Map<String, String> assignedOwner,
  Map<String, _GraphUnit> unitsById,
  String? excludeUnitId,
  Set<String> banned,
  double unresolvedPenalty,
) {
  double bestCost = unresolvedPenalty;
  Map<String, Object?>? best;
  final List<_CandidatePair> pairs =
      <_CandidatePair>[
        for (final MapEntry<String, _GraphPair> entry in costs.entries)
          _CandidatePair(entry.value, entry.key),
      ]..sort((_CandidatePair a, _CandidatePair b) {
        int result = a.pair.fieldId.compareTo(b.pair.fieldId);
        if (result != 0) {
          return result;
        }
        return a.pair.unitId.compareTo(b.pair.unitId);
      });
  for (final _CandidatePair candidate in pairs) {
    final _GraphPair pair = candidate.pair;
    if (pair.fieldId != field.id || pair.unitId == excludeUnitId) {
      continue;
    }
    if (banned.contains(_pairKey(pair.fieldId, pair.unitId))) {
      continue;
    }
    final String? owner = assignedOwner[pair.unitId];
    if (owner != null && owner != field.id) {
      continue;
    }
    if (pair.cost < bestCost) {
      bestCost = pair.cost;
      final _GraphUnit? unit = unitsById[pair.unitId];
      best = <String, Object?>{
        'unitId': pair.unitId,
        'observationId': unit?.anchor.id,
        'text': unit?.text,
        'cost': _roundTo(pair.cost, 4),
        'relation': pair.evidence.relation,
        'gapPt': _roundTo(pair.evidence.gap, 3),
        'kind': pair.headerKind,
      };
    }
  }
  return (bestCost, best);
}

final class _CandidatePair {
  const _CandidatePair(this.pair, this.key);

  final _GraphPair pair;
  final String key;
}

/// The graph assignment engine.
abstract final class GraphAssignmentEngine {
  /// Solves every page of one document with one joint capacitated assignment.
  static GraphAssignmentResult solveDocument({
    required String documentId,
    required List<GraphField> fields,
    required List<GraphLine> observations,
    String textSource = 'text-layer',
    GraphConfig config = const GraphConfig(),
  }) {
    final List<GraphField> fieldsSorted = List<GraphField>.of(fields);
    _stableSort<GraphField>(fieldsSorted, (GraphField a, GraphField b) {
      int result = a.pageIndex.compareTo(b.pageIndex);
      if (result != 0) {
        return result;
      }
      return a.id.compareTo(b.id);
    });
    final List<GraphLine> observationsSorted = List<GraphLine>.of(observations);
    _stableSort<GraphLine>(observationsSorted, (GraphLine a, GraphLine b) {
      int result = a.pageIndex.compareTo(b.pageIndex);
      if (result != 0) {
        return result;
      }
      result = _roundTo(a.box.y, 3).compareTo(_roundTo(b.box.y, 3));
      if (result != 0) {
        return result;
      }
      result = _roundTo(a.box.x, 3).compareTo(_roundTo(b.box.x, 3));
      if (result != 0) {
        return result;
      }
      result = a.text.compareTo(b.text);
      if (result != 0) {
        return result;
      }
      return a.id.compareTo(b.id);
    });
    final Map<int, List<GraphField>> fieldsByPage = <int, List<GraphField>>{};
    for (final GraphField field in fieldsSorted) {
      fieldsByPage
          .putIfAbsent(field.pageIndex, () => <GraphField>[])
          .add(field);
    }
    final Map<int, List<GraphLine>> observationsByPage =
        <int, List<GraphLine>>{};
    for (final GraphLine observation in observationsSorted) {
      observationsByPage
          .putIfAbsent(observation.pageIndex, () => <GraphLine>[])
          .add(observation);
    }
    final Set<int> pageIndexes = <int>{
      ...fieldsByPage.keys,
      ...observationsByPage.keys,
    };
    final List<int> sortedPages = pageIndexes.toList()..sort();
    final List<GraphPageResult> pages = <GraphPageResult>[];
    for (final int pageIndex in sortedPages) {
      final List<GraphField> pageFields =
          fieldsByPage[pageIndex] ?? <GraphField>[];
      final List<GraphLine> pageObservations =
          observationsByPage[pageIndex] ?? <GraphLine>[];
      final _PageLayout layout = _buildLayout(
        pageIndex,
        pageFields,
        pageObservations,
        config.layout,
      );
      final List<_GraphUnit> units = _buildUnits(
        pageIndex,
        pageObservations,
        layout,
        config,
      );

      final Map<String, _HeaderInfo> headerInfo = <String, _HeaderInfo>{};
      if (config.useHeaders && config.useLayout) {
        for (final _GraphUnit unit in units) {
          if (unit.isWindow) {
            continue;
          }
          if (_isRowOptionText(unit, layout)) {
            continue;
          }
          final List<String> domain = _headerDomain(unit, layout, config);
          if (domain.isEmpty) {
            continue;
          }
          final String? kind = _classifyHeader(unit, layout, domain, config);
          if (kind != null) {
            headerInfo[unit.id] = _HeaderInfo(kind, domain);
          }
        }
        // A lower header over option controls is a sub-header when an earlier
        // header above it covers the same column and a text field.
        for (final _GraphUnit unit in units) {
          final _HeaderInfo? info = headerInfo[unit.id];
          if (info == null ||
              !<String>['column', 'row-group', 'group'].contains(info.kind)) {
            continue;
          }
          final Set<String> domain = info.domain.toSet();
          final List<GraphField?> domainFields = <GraphField?>[
            for (final String fieldId in domain) layout.field(fieldId),
          ];
          if (!domainFields.any(
            (GraphField? field) =>
                field != null &&
                (field.fieldType == 'checkbox' || field.fieldType == 'radio'),
          )) {
            continue;
          }
          final Set<String> textDomain = <String>{
            for (final GraphField? field in domainFields)
              if (field != null &&
                  field.fieldType != 'checkbox' &&
                  field.fieldType != 'radio')
                field.id,
          };
          if (textDomain.isEmpty) {
            continue;
          }
          for (final _GraphUnit other in units) {
            if (other.id == unit.id) {
              continue;
            }
            final _HeaderInfo? otherInfo = headerInfo[other.id];
            if (otherInfo == null) {
              continue;
            }
            if (other.box.y1 > unit.box.y + 1.0) {
              continue;
            }
            if (bandOverlap(_boxBand(other.box), _boxBand(unit.box)) < 0.50) {
              continue;
            }
            if (textDomain.any(otherInfo.domain.contains)) {
              headerInfo[unit.id] = _HeaderInfo('option-group', info.domain);
              break;
            }
          }
        }
      }
      final Map<String, String> primaryHeaders = _primaryHeaders(
        units,
        headerInfo,
        layout,
        config,
      );

      // Two-pass row-option detection for checkbox cost.
      final Map<String, _PairEvidence> raw = <String, _PairEvidence>{};
      final Map<String, bool> hasRowOption = <String, bool>{
        for (final GraphField field in pageFields) field.id: false,
      };
      for (final GraphField field in pageFields) {
        for (final _GraphUnit unit in units) {
          final _HeaderInfo? info = headerInfo[unit.id];
          if (unit.isWindow && !unit.domain.contains(field.id)) {
            continue;
          }
          final _PairEvidence? evidence = _relationEvidenceBase(
            unit.box,
            unit.text,
            unit.confidence,
            field,
          );
          if (evidence == null) {
            continue;
          }
          evidence.valueLike = isValueLike(unit.text);
          evidence.headingLike = isHeadingLike(unit.text);
          if (info != null) {
            evidence.columnHeader =
                info.kind == 'column' && info.domain.contains(field.id);
          }
          raw[_pairKey(field.id, unit.id)] = evidence;
        }
      }
      for (final GraphField field in pageFields) {
        for (final MapEntry<String, _PairEvidence> entry in raw.entries) {
          if (!entry.key.startsWith('${field.id}\u001f')) {
            continue;
          }
          final _PairEvidence evidence = entry.value;
          if ((evidence.relation == 'right' || evidence.relation == 'left') &&
              evidence.gap <= 14.0) {
            hasRowOption[field.id] = true;
          }
        }
      }

      final Map<String, bool> localLabel = <String, bool>{
        for (final GraphField field in pageFields) field.id: false,
      };
      for (final GraphField field in pageFields) {
        for (final _GraphUnit unit in units) {
          final _PairEvidence? evidence = raw[_pairKey(field.id, unit.id)];
          if (evidence == null) {
            continue;
          }
          if (!<String>[
            'right',
            'left',
            'inside',
            'below',
          ].contains(evidence.relation)) {
            continue;
          }
          if (_fieldHasLocalLabel(unit, field, config.weights)) {
            localLabel[field.id] = true;
          }
        }
      }

      final Map<String, _GraphPair> costs = <String, _GraphPair>{};
      for (final GraphField field in pageFields) {
        for (final _GraphUnit unit in units) {
          final _PairEvidence? evidence = raw[_pairKey(field.id, unit.id)];
          if (evidence == null) {
            continue;
          }
          final Map<String, double> merged = <String, double>{};
          final double cost = _annotatedCost(
            unit,
            field,
            evidence,
            layout,
            headerInfo,
            primaryHeaders,
            config,
            localLabel[field.id] ?? false,
            hasRowOption[field.id] ?? false,
            merged,
          );
          final _HeaderInfo? info = headerInfo[unit.id];
          costs[_pairKey(field.id, unit.id)] = _GraphPair(
            fieldId: field.id,
            unitId: unit.id,
            cost: cost,
            evidence: evidence,
            terms: merged,
            headerKind: info?.kind,
          );
        }
      }

      final Map<String, int> capacities = _capacities(
        units,
        headerInfo,
        config,
      );

      Set<String> banned = <String>{};
      _SolvePageResult solved = _solvePage(
        pageFields,
        units,
        costs,
        capacities,
        config.weights.unresolvedPenalty,
        banned,
      );
      for (int pass = 0; pass <= config.maxStabilisePasses; pass++) {
        solved = _solvePage(
          pageFields,
          units,
          costs,
          capacities,
          config.weights.unresolvedPenalty,
          banned,
        );
        int violations = 0;
        final Map<String, List<String>> owners = <String, List<String>>{};
        for (final GraphField field in pageFields) {
          final _GraphUnit? unit = solved.chosen[field.id]?.unit;
          if (unit == null) {
            continue;
          }
          final _HeaderInfo? info = headerInfo[unit.id];
          if (info != null &&
              _headerKinds.contains(info.kind) &&
              info.domain.length >= 2) {
            owners.putIfAbsent(unit.id, () => <String>[]).add(field.id);
          }
        }
        for (final MapEntry<String, List<String>> entry in owners.entries) {
          if (entry.value.length == 1) {
            banned.add(_pairKey(entry.value.single, entry.key));
            violations++;
          }
        }
        if (violations == 0) {
          break;
        }
      }

      final Map<String, String> assignedOwner = <String, String>{};
      for (final GraphField field in pageFields) {
        final _GraphUnit? unit = solved.chosen[field.id]?.unit;
        if (unit != null) {
          assignedOwner[unit.id] = field.id;
        }
      }
      final Map<String, _GraphUnit> unitsById = <String, _GraphUnit>{
        for (final _GraphUnit unit in units) unit.id: unit,
      };

      final List<GraphAssignment> assignments = <GraphAssignment>[];
      for (final GraphField field in pageFields) {
        final _ChosenPair chosen =
            solved.chosen[field.id] ?? const _ChosenPair(null, null);
        final _GraphUnit? unit = chosen.unit;
        final _GraphPair? pair = chosen.pair;
        final String fieldType =
            (field.fieldType == 'text' || field.fieldType == 'multiline')
            ? field.fieldType
            : 'checkbox';
        if (unit == null) {
          final List<_GraphPair> fieldPairs = <_GraphPair>[
            for (final _GraphPair candidate in costs.values)
              if (candidate.fieldId == field.id) candidate,
          ];
          if (fieldPairs.isEmpty) {
            assignments.add(
              GraphAssignment(
                fieldId: field.id,
                pageIndex: field.pageIndex,
                fieldType: fieldType,
                sourceType: field.fieldType,
                box: field.box,
                status: 'unresolved',
                evidence: <String, Object?>{
                  'decision': 'no admissible pair',
                  'graph': layout.asMap(),
                },
              ),
            );
            continue;
          }
          final (double _, Map<String, Object?>? runnerUp) = _runnerUp(
            field,
            costs,
            assignedOwner,
            unitsById,
            null,
            banned,
            config.weights.unresolvedPenalty,
          );
          final List<double> available = <double>[
            for (final _GraphPair candidate in fieldPairs)
              if (!banned.contains(_pairKey(field.id, candidate.unitId)))
                candidate.cost,
          ];
          final double actual = available.isNotEmpty
              ? available.reduce(math.min)
              : config.weights.unresolvedPenalty;
          final bool near =
              actual <=
              config.weights.unresolvedPenalty + config.weights.ambiguityMargin;
          assignments.add(
            GraphAssignment(
              fieldId: field.id,
              pageIndex: field.pageIndex,
              fieldType: fieldType,
              sourceType: field.fieldType,
              box: field.box,
              status: near ? 'ambiguous' : 'unresolved',
              runnerUp: runnerUp,
              margin: _roundTo(actual - config.weights.unresolvedPenalty, 4),
              evidence: <String, Object?>{
                'decision': actual > config.weights.unresolvedPenalty
                    ? 'no admissible pair above the unresolved penalty'
                    : 'capacity consumed by competing fields',
                'graph': layout.asMap(),
              },
            ),
          );
          continue;
        }
        final (double marginCost, Map<String, Object?>? runnerUp) = _runnerUp(
          field,
          costs,
          assignedOwner,
          unitsById,
          unit.id,
          banned,
          config.weights.unresolvedPenalty,
        );
        final double? margin = pair != null ? marginCost - pair.cost : null;
        final String status =
            (pair != null &&
                pair.cost <= config.weights.ambiguousCost &&
                (margin ?? 0.0) >= config.weights.ambiguityMargin)
            ? 'assigned'
            : 'ambiguous';
        final GraphLine anchor = _anchorLine(unit, field);
        final bool sideRelation =
            pair != null &&
            <String>[
              'right',
              'left',
              'below',
              'inside',
            ].contains(pair.evidence.relation);
        final String labelText = sideRelation ? anchor.text : unit.text;
        final _HeaderInfo? info = headerInfo[unit.id];
        final _ColumnBand? column = layout.columnOf(field.id);
        final _RowBand? row = layout.rowOf(field.id);
        final _Section? section = layout.fieldSection(field.id);
        assignments.add(
          GraphAssignment(
            fieldId: field.id,
            pageIndex: field.pageIndex,
            fieldType: fieldType,
            sourceType: field.fieldType,
            box: field.box,
            status: status,
            label: labelText,
            canonicalLabel: canonicalText(labelText),
            observationId: anchor.id,
            cost: pair?.cost,
            margin: margin,
            runnerUp: runnerUp,
            evidence: <String, Object?>{
              'decision': 'joint hierarchical assignment',
              'blockId': unit.id,
              'lineCount': unit.lines.length,
              'headerKind': info?.kind,
              'headerDomain': info?.domain.length ?? 0,
              'window': unit.isWindow,
              'regionId': unit.regionId,
              'pair': pair?.evidence.asMap(),
              'terms': pair?.terms,
              'columnIndex': column?.index,
              'rowIndex': row?.index,
              'sectionIndex': section?.index,
              'graph': layout.asMap(),
              ...?solved.detail[field.id],
            },
          ),
        );
      }
      final Map<String, List<String>> byLabel = <String, List<String>>{};
      for (final GraphAssignment assignment in assignments) {
        if (assignment.canonicalLabel != null &&
            assignment.canonicalLabel!.isNotEmpty) {
          byLabel
              .putIfAbsent(assignment.canonicalLabel!, () => <String>[])
              .add(assignment.fieldId);
        }
      }
      final List<GraphAssignment> shared = <GraphAssignment>[];
      for (final GraphAssignment assignment in assignments) {
        final String? canonical = assignment.canonicalLabel;
        final List<String>? group = canonical == null
            ? null
            : byLabel[canonical];
        if (canonical != null &&
            canonical.isNotEmpty &&
            group != null &&
            group.length > 1) {
          shared.add(
            GraphAssignment(
              fieldId: assignment.fieldId,
              pageIndex: assignment.pageIndex,
              fieldType: assignment.fieldType,
              sourceType: assignment.sourceType,
              box: assignment.box,
              status: assignment.status,
              label: assignment.label,
              canonicalLabel: assignment.canonicalLabel,
              observationId: assignment.observationId,
              cost: assignment.cost,
              margin: assignment.margin,
              runnerUp: assignment.runnerUp,
              sharedWith: <String>[
                for (final String fieldId in group)
                  if (fieldId != assignment.fieldId) fieldId,
              ],
              evidence: assignment.evidence,
            ),
          );
        } else {
          shared.add(assignment);
        }
      }
      shared.sort(
        (GraphAssignment a, GraphAssignment b) =>
            a.fieldId.compareTo(b.fieldId),
      );
      pages.add(
        GraphPageResult(
          pageIndex: pageIndex,
          assignments: List<GraphAssignment>.unmodifiable(shared),
          observations: pageObservations.length,
          candidates: costs.length,
          sharedLabels:
              shared
                  .where((GraphAssignment item) => item.sharedWith.isNotEmpty)
                  .length ~/
              2,
        ),
      );
    }
    return GraphAssignmentResult(
      documentId: documentId,
      textSource: textSource,
      pages: List<GraphPageResult>.unmodifiable(pages),
      config: <String, Object?>{
        'solverName':
            'deterministic rectangular Hungarian on a hierarchical page graph',
        'graph': config.asMap(),
        'blocks': <String, Object?>{
          'maxGapRatio': config.block.maxGapRatio,
          'minOverlapRatio': config.block.minOverlapRatio,
          'maxHeightRatio': config.block.maxHeightRatio,
        },
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Gated geometry header-fill (reference geometry/table_label_evidence.py).
// ---------------------------------------------------------------------------

/// One reconstructed ruled cell supplied by a vector-geometry adapter.
///
/// [measuredSides] is the number of sides the adapter measured (3 or 4 for a
/// usable cell). Callers without PDF vector rules pass no cells and the fill
/// below is a no-op.
final class GraphCell {
  const GraphCell({required this.box, required this.measuredSides});

  final GraphBox box;
  final int measuredSides;
}

/// Compact-header tolerances (reference `HeaderConfig`).
final class GraphHeaderConfig {
  const GraphHeaderConfig({
    this.maxAbovePt = 200.0,
    this.minGapAboveCellPt = 10.0,
    this.maxLineGapPt = 16.0,
    this.maxHeaderLines = 4,
    this.maxHeaderHeightPt = 45.0,
    this.widthFactor = 1.6,
    this.xMarginPt = 8.0,
    this.dropParentheticalLines = true,
    this.minCellSides = 3,
  });

  final double maxAbovePt;
  final double minGapAboveCellPt;
  final double maxLineGapPt;
  final int maxHeaderLines;
  final double maxHeaderHeightPt;
  final double widthFactor;
  final double xMarginPt;
  final bool dropParentheticalLines;
  final int minCellSides;
}

/// Result of one gated geometry fill pass.
final class GraphGeometryFillResult {
  const GraphGeometryFillResult({
    required this.assignments,
    required this.applied,
    required this.candidates,
    required this.changes,
    required this.rejected,
  });

  final List<GraphAssignment> assignments;
  final bool applied;
  final int candidates;
  final List<Map<String, Object?>> changes;
  final List<Map<String, Object?>> rejected;
}

String _normalizeLabel(String? text) {
  if (text == null || text.isEmpty) {
    return '';
  }
  String value = text.toLowerCase();
  value = value
      .replaceAll('ß', 'ss')
      .replaceAll('ä', 'ae')
      .replaceAll('ö', 'oe')
      .replaceAll('ü', 'ue');
  value = value.replaceAll(RegExp(r'[\s\u00a0]+'), ' ');
  value = value.replaceAll(RegExp(r'[‐-―\-–—/_,;:().\[\]{}]+'), ' ');
  return value.replaceAll(RegExp(r'\s+'), ' ').trim();
}

(bool, String) headerLabelSupported(String label) {
  final String text = label.trim();
  if (text.isEmpty) {
    return (false, 'empty');
  }
  final List<int> letters = <int>[
    for (final int rune in text.runes)
      if (_isLetterRune(rune)) rune,
  ];
  if (letters.isEmpty) {
    return (false, 'no_letters');
  }
  if (_isLowerCaseRune(letters.first)) {
    return (false, 'lowercase_start');
  }
  if ('('.allMatches(text).length < ')'.allMatches(text).length) {
    return (false, 'unbalanced_parenthesis');
  }
  final RegExp edgePunctuation = RegExp(
    r'''^[.,;:!?()\[\]{}"'`]+|[.,;:!?()\[\]{}"'`]+$''',
  );
  final List<String> tokens = text
      .split(RegExp(r'\s+'))
      .map(
        (String token) => token.replaceAll(edgePunctuation, '').toLowerCase(),
      )
      .where((String token) => token.isNotEmpty)
      .toList();
  if (tokens.isNotEmpty &&
      tokens.every((String token) => token == 'ja' || token == 'nein')) {
    return (false, 'option_row');
  }
  final String folded = ' ${text.toLowerCase()} ';
  if (folded.contains(' ja nein ') || folded.contains(' nein ja ')) {
    return (false, 'option_row');
  }
  return (true, 'ok');
}

GraphCell? _cellFor(GraphBox box, List<GraphCell> cells) {
  final List<GraphCell> containing = <GraphCell>[
    for (final GraphCell cell in cells)
      if (cell.box.containsBox(box)) cell,
  ];
  if (containing.isNotEmpty) {
    containing.sort(
      (GraphCell a, GraphCell b) =>
          (a.box.width * a.box.height).compareTo(b.box.width * b.box.height),
    );
    return containing.first;
  }
  for (final GraphCell cell in cells) {
    if (box.iou(cell.box) >= 0.5) {
      return cell;
    }
  }
  const double snap = 18.0;
  final List<GraphCell> left = <GraphCell>[
    for (final GraphCell cell in cells)
      if (cell.box.x <= box.x + 2.0 && cell.box.x >= box.x - snap) cell,
  ];
  final List<GraphCell> right = <GraphCell>[
    for (final GraphCell cell in cells)
      if (cell.box.x1 >= box.x1 - 2.0 && cell.box.x1 <= box.x1 + snap) cell,
  ];
  final List<GraphCell> top = <GraphCell>[
    for (final GraphCell cell in cells)
      if (cell.box.y <= box.y + 2.0 && cell.box.y >= box.y - snap) cell,
  ];
  final List<GraphCell> bottom = <GraphCell>[
    for (final GraphCell cell in cells)
      if (cell.box.y1 >= box.y1 - 2.0 && cell.box.y1 <= box.y1 + snap) cell,
  ];
  if (left.isNotEmpty &&
      right.isNotEmpty &&
      top.isNotEmpty &&
      bottom.isNotEmpty) {
    final double x = left.map((GraphCell cell) => cell.box.x).reduce(math.max);
    final double y = top.map((GraphCell cell) => cell.box.y).reduce(math.max);
    final double x1 = right
        .map((GraphCell cell) => cell.box.x1)
        .reduce(math.min);
    final double y1 = bottom
        .map((GraphCell cell) => cell.box.y1)
        .reduce(math.min);
    if (x1 - x > 2.0 && y1 - y > 2.0) {
      return GraphCell(box: GraphBox(x, y, x1 - x, y1 - y), measuredSides: 4);
    }
  }
  return null;
}

String _joinHeaderLines(List<String> lines) {
  String result = '';
  for (final String raw in lines) {
    final String text = raw.trim();
    if (text.isEmpty) {
      continue;
    }
    if (result.isEmpty) {
      result = text;
    } else if ((result.endsWith('\u00ad') || result.endsWith('-')) &&
        text.isNotEmpty &&
        _isLowerCaseRune(text.runes.first)) {
      result = result.substring(0, result.length - 1) + text;
    } else {
      result = '$result $text';
    }
  }
  return result;
}

final class _HeaderEvidence {
  const _HeaderEvidence({
    required this.label,
    required this.lines,
    required this.cell,
    required this.topPt,
    required this.bottomPt,
  });

  final String label;
  final List<String> lines;
  final GraphCell cell;
  final double topPt;
  final double bottomPt;
}

_HeaderEvidence? _resolveColumnHeader(
  GraphAssignment assignment,
  List<GraphLine> observations,
  List<GraphCell> cells,
  GraphHeaderConfig config,
) {
  final GraphCell? cell = _cellFor(assignment.box, cells);
  if (cell == null) {
    return null;
  }
  final List<GraphLine> candidates = <GraphLine>[];
  for (final GraphLine observation in observations) {
    if (observation.pageIndex != assignment.pageIndex) {
      continue;
    }
    final GraphBox box = observation.box;
    if (box.y + box.height > cell.box.y - config.minGapAboveCellPt) {
      continue;
    }
    if (box.y < cell.box.y - config.maxAbovePt) {
      continue;
    }
    if (box.width > cell.box.width * config.widthFactor) {
      continue;
    }
    if (box.x < cell.box.x - config.xMarginPt) {
      continue;
    }
    if (box.x + box.width > cell.box.x1 + config.xMarginPt) {
      continue;
    }
    if (!hasLetters(observation.text) || isValueLike(observation.text)) {
      continue;
    }
    candidates.add(observation);
  }
  if (candidates.isEmpty) {
    return null;
  }
  _stableSort<GraphLine>(candidates, (GraphLine a, GraphLine b) {
    int result = _roundTo(a.box.y, 3).compareTo(_roundTo(b.box.y, 3));
    if (result != 0) {
      return result;
    }
    return _roundTo(a.box.x, 3).compareTo(_roundTo(b.box.x, 3));
  });
  final List<List<GraphLine>> clusters = <List<GraphLine>>[];
  List<GraphLine> current = <GraphLine>[candidates.first];
  for (final GraphLine observation in candidates.skip(1)) {
    final GraphLine previous = current.last;
    if (observation.box.y - (previous.box.y + previous.box.height) <=
        config.maxLineGapPt) {
      current.add(observation);
    } else {
      clusters.add(current);
      current = <GraphLine>[observation];
    }
  }
  clusters.add(current);
  clusters.sort((List<GraphLine> a, List<GraphLine> b) {
    final double aTop = a.map((GraphLine line) => line.box.y).reduce(math.min);
    final double bTop = b.map((GraphLine line) => line.box.y).reduce(math.min);
    return aTop.compareTo(bTop);
  });
  final List<GraphLine> block = clusters.first;
  final List<String> texts = <String>[
    for (final GraphLine line in block)
      if (!(config.dropParentheticalLines && line.text.trim().startsWith('(')))
        line.text,
  ];
  if (texts.isEmpty) {
    return null;
  }
  final double top = block.map((GraphLine line) => line.box.y).reduce(math.min);
  final double bottom = block
      .map((GraphLine line) => line.box.y + line.box.height)
      .reduce(math.max);
  if (texts.length > config.maxHeaderLines ||
      bottom - top > config.maxHeaderHeightPt) {
    return null;
  }
  final String label = _joinHeaderLines(texts);
  if (label.isEmpty || !hasLetters(label) || isValueLike(label)) {
    return null;
  }
  return _HeaderEvidence(
    label: label,
    lines: texts,
    cell: cell,
    topPt: top,
    bottomPt: bottom,
  );
}

/// Gated geometry header-fill.
///
/// Applies only when [cellsByPage] contains reconstructed cells (from PDF
/// vector rules) with at least [GraphHeaderConfig.minCellSides] measured
/// sides. With no cells the input list is returned unchanged and
/// `applied` is false.
abstract final class GraphGeometryHeaderFill {
  static GraphGeometryFillResult fill({
    required List<GraphAssignment> assignments,
    required List<GraphLine> observations,
    required Map<int, List<GraphCell>> cellsByPage,
    GraphHeaderConfig config = const GraphHeaderConfig(),
  }) {
    final Map<int, List<GraphCell>> supported = <int, List<GraphCell>>{
      for (final MapEntry<int, List<GraphCell>> entry in cellsByPage.entries)
        if (entry.value.any(
          (GraphCell cell) => cell.measuredSides >= config.minCellSides,
        ))
          entry.key: <GraphCell>[
            for (final GraphCell cell in entry.value)
              if (cell.measuredSides >= config.minCellSides) cell,
          ],
    };
    if (supported.isEmpty) {
      return GraphGeometryFillResult(
        assignments: assignments,
        applied: false,
        candidates: 0,
        changes: const <Map<String, Object?>>[],
        rejected: const <Map<String, Object?>>[],
      );
    }
    final List<GraphAssignment> updated = <GraphAssignment>[];
    final List<Map<String, Object?>> changes = <Map<String, Object?>>[];
    final List<Map<String, Object?>> rejected = <Map<String, Object?>>[];
    for (final GraphAssignment assignment in assignments) {
      const Set<String> textSuggestionTypes = <String>{
        'text',
        'multiline',
        'date',
        'number',
        'signature',
      };
      final bool textLike = textSuggestionTypes.contains(
        assignment.sourceType ?? assignment.fieldType,
      );
      final List<GraphCell>? cells = supported[assignment.pageIndex];
      if (!textLike || cells == null) {
        updated.add(assignment);
        continue;
      }
      final _HeaderEvidence? evidence = _resolveColumnHeader(
        assignment,
        observations,
        cells,
        config,
      );
      if (evidence == null) {
        updated.add(assignment);
        continue;
      }
      final String? current = assignment.label;
      if (current != null &&
          _normalizeLabel(current) == _normalizeLabel(evidence.label)) {
        updated.add(assignment);
        continue;
      }
      if (current != null) {
        final String currentNorm = _normalizeLabel(current);
        final String headerNorm = _normalizeLabel(evidence.label);
        if (currentNorm.isEmpty || !headerNorm.contains(currentNorm)) {
          updated.add(assignment);
          continue;
        }
      }
      final (bool supportedLabel, String reason) = headerLabelSupported(
        evidence.label,
      );
      if (!supportedLabel) {
        rejected.add(<String, Object?>{
          'fieldId': assignment.fieldId,
          'label': evidence.label,
          'reason': reason,
        });
        updated.add(assignment);
        continue;
      }
      changes.add(<String, Object?>{
        'fieldId': assignment.fieldId,
        'previous': current,
        'label': evidence.label,
        'lines': evidence.lines.length,
        'cellWidthPt': _roundTo(evidence.cell.box.width, 2),
      });
      updated.add(
        assignment.copyWith(
          status: 'assigned',
          label: evidence.label,
          canonicalLabel: canonicalText(evidence.label),
          evidence: <String, Object?>{
            ...assignment.evidence,
            'postPass': 'geometry-header-fill',
            'previousLabel': current,
            'previousStatus': assignment.status,
          },
        ),
      );
    }
    return GraphGeometryFillResult(
      assignments: List<GraphAssignment>.unmodifiable(updated),
      applied: true,
      candidates: changes.length + rejected.length,
      changes: List<Map<String, Object?>>.unmodifiable(changes),
      rejected: List<Map<String, Object?>>.unmodifiable(rejected),
    );
  }
}
