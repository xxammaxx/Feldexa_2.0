// T403 Wohngeld qualification scorer (host-only).
//
// The scorer reads the run file written by
// `integration_test/android_wohngeld_qualification_test.dart`, the official
// 8-page form's PDF text layer (`pdftotext -bbox`), and a vector-derived
// checkbox ground truth (`mutool draw -F trace`, produced by
// `tools/metrics/pdf_vector_boxes.py`). It never runs OCR, never invents text,
// and never upgrades a non-EMULATOR run.
//
// Metric families (declared before the first run, never tuned afterwards):
//   * coverage: every page analyzed, no analysis failure, suggestion count;
//   * labels: how many suggestions carry a label and how many of those match a
//     real text-layer line near the field (independent of the production
//     lexicon). The default association accepts the legacy nearest-line match
//     and otherwise the field's row/column caption block; the legacy
//     nearest-line-only metric stays reproducible with --legacy-label-match;
//   * types: strong label-type expectations (date/number/signature/checkbox)
//     versus the proposed type;
//   * checkboxes: vector-square recall and precision at IoU >= 0.5;
//   * OCR control: character error rate of the production ML Kit adapter on
//     page 0's full-page gray8 render versus the PDF text layer;
//   * export: artifact verification flags, page count, filled legs and the
//     source hash unchanged;
//   * extended (additive, never part of the verdict): per-page and per-class
//     label/type breakdown, per-page checkbox TP/FN/FP, per-leg position/IoU,
//     analysis/export latency, memory and correction effort (explicit NOT_RUN
//     when the run has no such field), and the OCR line-pairing report.
//
// Privacy: the report contains counts, ids, page indexes, stable type names and
// aggregate rates. It never contains a recognized label, a field value, or a
// document path.
//
// Usage:
//   dart run tools/metrics/wohngeld_qualification.dart \
//     --run <wohngeld-run.json> --pdf <Wohngeldantrag.pdf> \
//     --checkbox-gt <checkbox-gt.json> \
//     --output <report.json> [--markdown <report.md>]
//
// Exit codes: 0 PASS, 1 FAIL, 2 usage or unreadable input.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

const int _expectedPageCount = 8;

const double _maxCer = 0.12;
const double _minLabelCoverage = 0.80;
const double _minLabelAccuracy = 0.90;
const double _minCheckboxRecall = 0.95;
const double _minCheckboxPrecision = 0.95;
const double _maxTypeMismatchRate = 0.05;
const int _minSuggestions = 60;

const Set<String> _types = <String>{
  'text',
  'number',
  'date',
  'checkbox',
  'multiline',
  'signature',
};

// Extended metrics are additive: they never feed the verdict, never change a
// threshold, and are emitted under the separate `extendedMetrics` key.
const int _extendedSchemaVersion = 1;
const double _positionIouThreshold = 0.5;
const List<String> _typeOrder = <String>[
  'text',
  'number',
  'date',
  'checkbox',
  'multiline',
  'signature',
];
const Map<String, String> _legTypes = <String, String>{
  'textLeg': 'text',
  'dateLeg': 'date',
  'numberLeg': 'number',
  'checkboxLeg': 'checkbox',
  'multilineLeg': 'multiline',
  'signatureLeg': 'signature',
};

Future<void> main(List<String> arguments) async {
  final _Options options;
  try {
    options = _Options.parse(arguments);
  } on _UsageError catch (error) {
    stderr.writeln(error.message);
    stderr.writeln(_usage);
    exit(2);
  }
  if (options.help) {
    stdout.write(_usage);
    return;
  }

  try {
    final Map<String, Object?> run = _readJsonObject(options.run);
    final _TextLayer textLayer = _readTextLayer(options.pdf);
    final List<_Box> checkboxGroundTruth = _readCheckboxGroundTruth(
      options.checkboxGroundTruth,
    );
    final _Report report = _score(
      run,
      textLayer,
      checkboxGroundTruth,
      legacyLabelMatch: options.legacyLabelMatch,
    );
    File(options.output).writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(report.toJson())}\n',
    );
    final String? markdownPath = options.markdown;
    if (markdownPath != null) {
      File(markdownPath).writeAsStringSync(report.toMarkdown());
    }
    stdout.writeln(
      'T403 verdict=${report.verdict} '
      'suggestions=${report.suggestions} labels=${report.labelAccuracy.toStringAsFixed(3)} '
      'checkboxes=${report.checkboxRecall.toStringAsFixed(3)} '
      'cer=${report.ocrCer.toStringAsFixed(3)}',
    );
    exit(report.verdict == 'PASS' ? 0 : 1);
  } on _InputError catch (error) {
    stderr.writeln('T403 scorer: ${error.message}');
    exit(2);
  }
}

// ---------------------------------------------------------------------------
// Scoring.
// ---------------------------------------------------------------------------

_Report _score(
  Map<String, Object?> run,
  _TextLayer textLayer,
  List<_Box> checkboxGroundTruth, {
  bool legacyLabelMatch = false,
}) {
  final List<_SourceLine> sourceLines = textLayer.lines;
  final List<String> failures = <String>[];
  final List<String> violations = <String>[];

  final String evidenceClass = _string(run['evidenceClass'], 'evidenceClass');
  if (evidenceClass != 'EMULATOR') {
    failures.add('evidenceClass is $evidenceClass, expected EMULATOR');
  }
  final Map<String, Object?> content = _map(run['content'], 'content');
  final List<Object?> pages = _list(content['pages'], 'content.pages');
  if (pages.length != _expectedPageCount) {
    failures.add('page count ${pages.length}, expected $_expectedPageCount');
  }
  final List<Object?> rawSuggestions = _list(
    content['suggestions'],
    'content.suggestions',
  );

  final List<_Suggestion> suggestions = <_Suggestion>[];
  final Set<String> ids = <String>{};
  for (int index = 0; index < rawSuggestions.length; index++) {
    final Map<String, Object?> raw = _map(
      rawSuggestions[index],
      'content.suggestions[$index]',
    );
    try {
      final _Suggestion suggestion = _Suggestion.fromJson(raw);
      suggestions.add(suggestion);
      if (!ids.add(suggestion.id)) {
        violations.add('duplicate suggestion id ${suggestion.id}');
      }
      if (suggestion.pageIndex < 0 ||
          suggestion.pageIndex >= _expectedPageCount) {
        violations.add('suggestion ${suggestion.id} page out of range');
      }
      if (!_types.contains(suggestion.proposedType)) {
        violations.add('suggestion ${suggestion.id} unknown type');
      }
    } on _InputError catch (error) {
      violations.add(error.message);
    }
  }

  final Map<String, int> pageAnalysis = <String, int>{};
  for (final Object? entry in pages) {
    final Map<String, Object?> page = _map(entry, 'content.pages[]');
    final int index = _int(page['index'], 'page.index');
    final String analysis = _string(page['analysis'], 'page.analysis');
    pageAnalysis[analysis] = (pageAnalysis[analysis] ?? 0) + 1;
    if (analysis == 'failed') {
      failures.add('page ${index + 1} analysis failed');
    }
  }
  if ((pageAnalysis['complete'] ?? 0) != _expectedPageCount) {
    failures.add(
      'only ${pageAnalysis['complete'] ?? 0} pages completed analysis',
    );
  }

  final int suggestionCount = suggestions.length;
  if (suggestionCount < _minSuggestions) {
    failures.add(
      'only $suggestionCount suggestions (minimum $_minSuggestions)',
    );
  }
  final int labeled = suggestions
      .where((_Suggestion suggestion) => suggestion.labelText != null)
      .length;
  final int ocrUsed = suggestions
      .where((_Suggestion suggestion) => suggestion.ocrUsed)
      .length;

  // Labels: independent association against the PDF text layer.
  int labelMatched = 0;
  int labelNoSource = 0;
  int labelMismatched = 0;
  final List<_LabelMatch> labelMatches = <_LabelMatch>[];
  for (final _Suggestion suggestion in suggestions) {
    final String? label = suggestion.labelText;
    final _LabelMatch match = label == null
        ? _LabelMatch.notLabeled
        : _matchLabel(
            suggestion,
            label,
            textLayer,
            legacyLabelMatch: legacyLabelMatch,
          );
    labelMatches.add(match);
    switch (match) {
      case _LabelMatch.matched:
        labelMatched++;
      case _LabelMatch.noSource:
        labelNoSource++;
      case _LabelMatch.mismatched:
        labelMismatched++;
      case _LabelMatch.notLabeled:
        break;
    }
  }
  final double labelCoverage = suggestionCount == 0
      ? 0
      : labeled / suggestionCount;
  final double labelAccuracy = labeled == 0 ? 0 : labelMatched / labeled;
  if (labelCoverage < _minLabelCoverage) {
    failures.add(
      'label coverage ${labelCoverage.toStringAsFixed(3)} '
      'below $_minLabelCoverage',
    );
  }
  if (labelAccuracy < _minLabelAccuracy) {
    failures.add(
      'label accuracy ${labelAccuracy.toStringAsFixed(3)} '
      'below $_minLabelAccuracy',
    );
  }

  // Types: strong expectations from the label, independent of the production
  // keyword cues.
  final Map<String, int> typeCounts = <String, int>{};
  for (final _Suggestion suggestion in suggestions) {
    typeCounts[suggestion.proposedType] =
        (typeCounts[suggestion.proposedType] ?? 0) + 1;
  }
  final List<Map<String, Object?>> typeMismatches = <Map<String, Object?>>[];
  final List<String?> expectedTypes = <String?>[];
  int strongTypes = 0;
  for (final _Suggestion suggestion in suggestions) {
    final String? expected = _expectedType(suggestion);
    expectedTypes.add(expected);
    if (expected == null) {
      continue;
    }
    strongTypes++;
    if (!_typeCompatible(expected, suggestion.proposedType)) {
      typeMismatches.add(<String, Object?>{
        'id': suggestion.id,
        'page': suggestion.pageIndex + 1,
        'expected': expected,
        'actual': suggestion.proposedType,
      });
    }
  }
  final double typeMismatchRate = strongTypes == 0
      ? 0
      : typeMismatches.length / strongTypes;
  if (typeMismatchRate > _maxTypeMismatchRate) {
    failures.add(
      'type mismatch rate ${typeMismatchRate.toStringAsFixed(3)} '
      'above $_maxTypeMismatchRate',
    );
  }

  // Checkboxes: vector-square recall/precision.
  int checkboxTp = 0;
  int checkboxFn = 0;
  int checkboxFp = 0;
  final List<_Box> matchedBoxes = <_Box>[];
  final Map<int, _CheckboxBreakdown> checkboxPages =
      <int, _CheckboxBreakdown>{};
  for (final _Box box in checkboxGroundTruth) {
    final _Suggestion? match = _bestSuggestion(
      suggestions,
      box,
      page: box.page,
      type: 'checkbox',
    );
    final _CheckboxBreakdown page = checkboxPages.putIfAbsent(
      box.page,
      () => _CheckboxBreakdown(),
    );
    page.groundTruth++;
    if (match == null) {
      checkboxFn++;
      page.fn++;
    } else {
      checkboxTp++;
      matchedBoxes.add(box);
      page.tp++;
    }
  }
  for (final _Suggestion suggestion in suggestions) {
    if (suggestion.proposedType != 'checkbox') {
      continue;
    }
    final bool matched = matchedBoxes.any(
      (_Box box) =>
          box.page == suggestion.pageIndex && _iou(box, suggestion.box) >= 0.5,
    );
    if (!matched) {
      checkboxFp++;
      checkboxPages
          .putIfAbsent(suggestion.pageIndex, () => _CheckboxBreakdown())
          .fp++;
    }
  }
  final int checkboxGt = checkboxGroundTruth.length;
  final double checkboxRecall = checkboxGt == 0 ? 0 : checkboxTp / checkboxGt;
  final int checkboxPredicted = checkboxTp + checkboxFp;
  final double checkboxPrecision = checkboxPredicted == 0
      ? 0
      : checkboxTp / checkboxPredicted;
  // The supplied vector ground truth is the count source: recall divides by
  // the squares in that file. A versioned GT is evidence, not a code
  // constant, so adopting a corrected GT never needs a scorer edit.
  if (checkboxRecall < _minCheckboxRecall) {
    failures.add(
      'checkbox recall ${checkboxRecall.toStringAsFixed(3)} '
      'below $_minCheckboxRecall',
    );
  }
  if (checkboxPrecision < _minCheckboxPrecision) {
    failures.add(
      'checkbox precision ${checkboxPrecision.toStringAsFixed(3)} '
      'below $_minCheckboxPrecision',
    );
  }

  // OCR control CER on page 0.
  final _OcrScore ocr = _scoreOcrControl(run, sourceLines);
  if (ocr.lines < 20) {
    failures.add('OCR control read only ${ocr.lines} lines');
  }
  if (ocr.cer > _maxCer) {
    failures.add(
      'OCR control CER ${ocr.cer.toStringAsFixed(3)} above $_maxCer',
    );
  }

  // Export.
  final Map<String, Object?> export = _map(run['export'], 'export');
  final int exportPages = _int(export['pageCount'], 'export.pageCount');
  final Map<String, Object?> verification = _map(
    export['verification'],
    'export.verification',
  );
  final bool exportVerified =
      verification['allChecksPassed'] == true &&
      verification['pageCountMatches'] == true &&
      verification['mediaBoxesMatch'] == true &&
      verification['fontGlyphsPresent'] == true &&
      verification['noInteractiveFields'] == true &&
      verification['overlayBoundsWithinPage'] == true;
  if (!exportVerified) {
    failures.add('export verification did not pass');
  }
  if (exportPages != _expectedPageCount) {
    failures.add(
      'export page count $exportPages, expected $_expectedPageCount',
    );
  }
  final String? artifactSha = export['artifactSha256'] as String?;
  if (artifactSha == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(artifactSha)) {
    failures.add('export artifact sha256 missing or malformed');
  }
  final List<Object?> filledTypes = _list(
    run['filledTypes'] ?? const <Object?>[],
    'filledTypes',
  );
  for (final String required in <String>['text', 'date']) {
    if (!filledTypes.contains(required)) {
      failures.add('mandatory filled type $required is missing');
    }
  }
  final Map<String, Object?> source = _map(run['source'], 'source');
  final String? sourceSha = source['sourceSha256'] as String?;
  final String fixtureSha = _string(run['fixtureSha256'], 'fixtureSha256');
  if (sourceSha != fixtureSha) {
    failures.add('stored source hash differs from the fixture hash');
  }
  if (filledTypes.contains('number') && !_filledLegExists(run, 'numberLeg')) {
    failures.add('number leg is listed but missing');
  }

  final Map<String, Object?> extendedMetrics = _buildExtendedMetrics(
    run: run,
    suggestions: suggestions,
    labelMatches: labelMatches,
    expectedTypes: expectedTypes,
    pageCount: pages.length,
    checkboxPages: checkboxPages,
    checkboxGroundTruth: checkboxGroundTruth,
    ocrPairing: ocr.pairing,
  );

  final String verdict = failures.isEmpty ? 'PASS' : 'FAIL';
  return _Report(
    verdict: verdict,
    evidenceClass: evidenceClass,
    pages: pages.length,
    pageAnalysis: pageAnalysis,
    suggestions: suggestionCount,
    labeled: labeled,
    ocrUsed: ocrUsed,
    labelCoverage: labelCoverage,
    labelAccuracy: labelAccuracy,
    labelMatched: labelMatched,
    labelMismatched: labelMismatched,
    labelNoSource: labelNoSource,
    typeCounts: typeCounts,
    strongTypes: strongTypes,
    typeMismatches: typeMismatches,
    typeMismatchRate: typeMismatchRate,
    checkboxGt: checkboxGt,
    checkboxTp: checkboxTp,
    checkboxFn: checkboxFn,
    checkboxFp: checkboxFp,
    checkboxRecall: checkboxRecall,
    checkboxPrecision: checkboxPrecision,
    ocrLines: ocr.lines,
    ocrCer: ocr.cer,
    ocrSubstitutions: ocr.substitutions,
    ocrDeletions: ocr.deletions,
    ocrInsertions: ocr.insertions,
    exportVerified: exportVerified,
    exportPages: exportPages,
    artifactSha256: artifactSha,
    filledTypes: <String>[
      for (final Object? value in filledTypes) value! as String,
    ],
    violations: violations,
    failures: failures,
    extendedMetrics: extendedMetrics,
  );
}

enum _LabelMatch { matched, mismatched, noSource, notLabeled }

_LabelMatch _matchLabel(
  _Suggestion suggestion,
  String label,
  _TextLayer textLayer, {
  bool legacyLabelMatch = false,
}) {
  final _LabelMatch nearest = _nearestLineMatch(
    suggestion,
    label,
    textLayer.lines,
  );
  if (nearest == _LabelMatch.matched || legacyLabelMatch) {
    return nearest;
  }
  final List<_SourceLine>? block = _captionBlock(suggestion, textLayer);
  if (block == null || block.isEmpty) {
    return nearest;
  }
  final String caption = _normalizeCaption(_captionBlockText(block));
  final String folded = _normalizeCaption(label);
  if (caption.isNotEmpty && folded.isNotEmpty && caption == folded) {
    return _LabelMatch.matched;
  }
  return nearest;
}

_LabelMatch _nearestLineMatch(
  _Suggestion suggestion,
  String label,
  List<_SourceLine> lines,
) {
  final String folded = _fold(label).trim();
  if (folded.isEmpty) {
    return _LabelMatch.notLabeled;
  }
  _SourceLine? nearest;
  double nearestDistance = double.infinity;
  for (final _SourceLine line in lines) {
    if (line.page != suggestion.pageIndex) {
      continue;
    }
    final double distance = _labelDistance(suggestion.box, line);
    if (distance < nearestDistance) {
      nearestDistance = distance;
      nearest = line;
    }
  }
  if (nearest == null || nearestDistance > 140) {
    return _LabelMatch.noSource;
  }
  final String source = _fold(nearest.text).trim();
  if (source == folded ||
      (source.length >= 3 && folded.contains(source)) ||
      (folded.length >= 3 && source.contains(folded))) {
    return _LabelMatch.matched;
  }
  // Adjacent text-layer lines may have been split by the PDF text extractor.
  final String joined = _fold(
    lines
        .where(
          (_SourceLine line) =>
              line.page == suggestion.pageIndex &&
              (line.y0 - nearest!.y1).abs() < 6 &&
              line.x0 <= nearest.x1 + 4 &&
              line.x1 >= nearest.x0 - 4,
        )
        .map((_SourceLine line) => line.text)
        .join(' '),
  ).trim();
  if (joined == folded ||
      (joined.length >= 3 && folded.contains(joined)) ||
      (folded.length >= 3 && joined.contains(folded))) {
    return _LabelMatch.matched;
  }
  return _LabelMatch.mismatched;
}

double _labelDistance(_Box field, _SourceLine line) {
  final bool overlapsVertically =
      line.y1 >= field.y0 - 4 && line.y0 <= field.y1 + 4;
  final bool overlapsHorizontally =
      line.x1 >= field.x0 - 4 && line.x0 <= field.x1 + 4;
  if (overlapsVertically && overlapsHorizontally) {
    return 0; // own label inside the cell
  }
  if (line.y1 <= field.y0 + 4) {
    final double gapY = math.max(0, field.y0 - line.y1);
    final double gapX = line.x1 < field.x0
        ? field.x0 - line.x1
        : (line.x0 > field.x1 ? line.x0 - field.x1 : 0);
    return gapY + gapX * 0.25;
  }
  if (line.x1 <= field.x0 + 4) {
    final double gapX = math.max(0, field.x0 - line.x1);
    final double gapY = line.y1 < field.y0
        ? field.y0 - line.y1
        : (line.y0 > field.y1 ? line.y0 - field.y1 : 0);
    return gapX + gapY * 0.25;
  }
  final double dx = math.max(
    0,
    math.max(field.x0 - line.x1, line.x0 - field.x1),
  );
  final double dy = math.max(
    0,
    math.max(field.y0 - line.y1, line.y0 - field.y1),
  );
  return math.sqrt(dx * dx + dy * dy);
}

// Caption-block association. The legacy rule compares the product label with
// the single Euclidean-nearest text line. On forms with stacked column
// headers, same-row option words and inline captions, that nearest line is
// often a value, a unit or another field's option. The fallback below selects
// the field's own caption block by row/column geometry and compares it with the
// product label. It only ever upgrades a legacy mismatch; every legacy match
// stays a match, so the correction cannot widen acceptance beyond a real
// caption block.
List<_SourceLine>? _captionBlock(_Suggestion suggestion, _TextLayer textLayer) {
  final _Box field = suggestion.box;
  final int page = suggestion.pageIndex;
  final List<_SourceLine> lines = textLayer.lines
      .where((_SourceLine line) => line.page == page)
      .toList(growable: false);
  final double pageWidth = textLayer.pageWidths[page] ?? 0;

  if (suggestion.proposedType == 'checkbox') {
    final List<_SourceLine> row = lines
        .where((_SourceLine line) => _sameRow(field, line))
        .toList();
    final List<_SourceLine> right = row
        .where(
          (_SourceLine line) =>
              line.x0 >= field.x1 - 2 &&
              !_isGroupHeading(line, pageWidth) &&
              !_isNonOptionValueLine(line),
        )
        .toList();
    if (right.isNotEmpty) {
      right.sort(
        (_SourceLine a, _SourceLine b) =>
            (a.x0 - field.x1).compareTo(b.x0 - field.x1),
      );
      return <_SourceLine>[right.first];
    }
    final List<_SourceLine> left = row
        .where(
          (_SourceLine line) =>
              line.x1 <= field.x0 + 2 &&
              !_isGroupHeading(line, pageWidth) &&
              !_isNonOptionValueLine(line),
        )
        .toList();
    if (left.isNotEmpty) {
      left.sort((_SourceLine a, _SourceLine b) => b.x1.compareTo(a.x1));
      return <_SourceLine>[left.first];
    }
    return null;
  }

  final List<_SourceLine> inline = lines
      .where(
        (_SourceLine line) =>
            _inside(field, line) &&
            !_isValueLine(line) &&
            !_isGroupHeading(line, pageWidth),
      )
      .toList();
  if (inline.isNotEmpty) {
    inline.sort(
      (_SourceLine a, _SourceLine b) =>
          _overlapArea(field, b).compareTo(_overlapArea(field, a)),
    );
    return _buildInlineStack(inline.first, inline, pageWidth);
  }

  final List<_SourceLine> above = lines
      .where(
        (_SourceLine line) =>
            _aboveAligned(field, line) &&
            !_isGroupHeading(line, pageWidth) &&
            !_isValueLine(line),
      )
      .toList();
  if (above.isNotEmpty) {
    above.sort(
      (_SourceLine a, _SourceLine b) =>
          _verticalGap(field, a).compareTo(_verticalGap(field, b)),
    );
    if (_verticalGap(field, above.first) <= 140) {
      return _buildStackUp(above.first, lines, pageWidth);
    }
  }

  final List<_SourceLine> left = lines
      .where(
        (_SourceLine line) =>
            _leftAligned(field, line) &&
            !_isValueLine(line) &&
            !_isGroupHeading(line, pageWidth),
      )
      .toList();
  if (left.isNotEmpty) {
    left.sort((_SourceLine a, _SourceLine b) => b.x1.compareTo(a.x1));
    return _buildLeftStack(left.first, left, pageWidth);
  }
  return null;
}

List<_SourceLine> _buildInlineStack(
  _SourceLine anchor,
  List<_SourceLine> inline,
  double pageWidth,
) {
  final List<_SourceLine> stack = <_SourceLine>[anchor];
  _SourceLine current = anchor;
  while (true) {
    final List<_SourceLine> next = inline
        .where(
          (_SourceLine line) =>
              !stack.contains(line) &&
              (line.y0 - current.y1).abs() <= 6 &&
              line.x1 >= current.x0 - 4 &&
              line.x0 <= current.x1 + 4 &&
              !_isGroupHeading(line, pageWidth) &&
              !_isValueLine(line),
        )
        .toList();
    if (next.isEmpty) {
      break;
    }
    next.sort(
      (_SourceLine a, _SourceLine b) =>
          (a.y0 - current.y1).abs().compareTo((b.y0 - current.y1).abs()),
    );
    current = next.first;
    stack.add(current);
  }
  return stack;
}

List<_SourceLine> _buildStackUp(
  _SourceLine anchor,
  List<_SourceLine> lines,
  double pageWidth,
) {
  final List<_SourceLine> stack = <_SourceLine>[anchor];
  _SourceLine current = anchor;
  while (true) {
    final List<_SourceLine> next = lines
        .where(
          (_SourceLine line) =>
              !stack.contains(line) &&
              line.y1 <= current.y0 + 4 &&
              current.y0 - line.y1 >= 0 &&
              current.y0 - line.y1 <= 12 &&
              line.x1 >= current.x0 - 4 &&
              line.x0 <= current.x1 + 4 &&
              !_isGroupHeading(line, pageWidth) &&
              !_isValueLine(line),
        )
        .toList();
    if (next.isEmpty) {
      break;
    }
    next.sort(
      (_SourceLine a, _SourceLine b) =>
          (current.y0 - a.y1).compareTo(current.y0 - b.y1),
    );
    current = next.first;
    stack.add(current);
  }
  return stack;
}

List<_SourceLine> _buildLeftStack(
  _SourceLine anchor,
  List<_SourceLine> left,
  double pageWidth,
) {
  final List<_SourceLine> stack = <_SourceLine>[anchor];
  _SourceLine current = anchor;
  while (true) {
    final List<_SourceLine> next = left
        .where(
          (_SourceLine line) =>
              !stack.contains(line) &&
              line.y1 <= current.y0 + 4 &&
              current.y0 - line.y1 >= 0 &&
              current.y0 - line.y1 <= 8 &&
              line.x1 >= current.x0 - 4 &&
              line.x0 <= current.x1 + 4 &&
              !_isGroupHeading(line, pageWidth) &&
              !_isValueLine(line),
        )
        .toList();
    if (next.isEmpty) {
      break;
    }
    next.sort(
      (_SourceLine a, _SourceLine b) =>
          (current.y0 - a.y1).compareTo(current.y0 - b.y1),
    );
    current = next.first;
    stack.add(current);
  }
  return stack;
}

String _captionBlockText(List<_SourceLine> block) {
  final List<_SourceLine> sorted = <_SourceLine>[...block]
    ..sort((_SourceLine a, _SourceLine b) {
      final int byY = a.y0.compareTo(b.y0);
      return byY != 0 ? byY : a.x0.compareTo(b.x0);
    });
  final List<String> parts = <String>[];
  for (final _SourceLine line in sorted) {
    final String text = line.text.trim();
    if (parts.isNotEmpty && parts.last.endsWith('-')) {
      parts[parts.length - 1] =
          parts.last.substring(0, parts.last.length - 1) + text;
    } else {
      parts.add(text);
    }
  }
  return parts.join(' ');
}

String _normalizeCaption(String value) {
  final String folded = _fold(value);
  final StringBuffer buffer = StringBuffer();
  for (final int rune in folded.runes) {
    if (rune == 0x00AD) {
      continue; // soft hyphen
    }
    if ((rune >= 0xE000 && rune <= 0xF8FF) || rune == 0x2022) {
      buffer.write(' '); // private-use glyph or bullet
      continue;
    }
    buffer.writeCharCode(rune);
  }
  return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}

// A numeric or unit token is never a checkbox option word. Option words such
// as ja/nein/k.A. stay valid same-row checkbox labels.
const Set<String> _nonOptionValueTokens = <String>{'m 2', 'm2', 'euro', 'cent'};

bool _isNonOptionValueLine(_SourceLine line) {
  final String text = _normalizeCaption(line.text);
  if (text.isEmpty) {
    return true;
  }
  if (_nonOptionValueTokens.contains(text)) {
    return true;
  }
  return RegExp(r'^[0-9 .,;:()\-]+$').hasMatch(text);
}

const Set<String> _valueTokens = <String>{
  'ja',
  'nein',
  'm 2',
  'm2',
  'euro',
  'cent',
  'k a',
  'k.a.',
  'k.a',
  '21',
};

bool _isValueLine(_SourceLine line) {
  final String text = _normalizeCaption(line.text);
  if (text.isEmpty || _valueTokens.contains(text)) {
    return true;
  }
  return _isNonOptionValueLine(line);
}

bool _isGroupHeading(_SourceLine line, double pageWidth) {
  return pageWidth > 0 && (line.x1 - line.x0) > 0.4 * pageWidth;
}

bool _inside(_Box field, _SourceLine line) {
  return line.x1 > field.x0 + 2 &&
      line.x0 < field.x1 - 2 &&
      line.y1 > field.y0 + 2 &&
      line.y0 < field.y1 - 2;
}

bool _sameRow(_Box field, _SourceLine line) {
  return line.y1 >= field.y0 - 2 && line.y0 <= field.y1 + 2;
}

bool _aboveAligned(_Box field, _SourceLine line) {
  return line.y1 <= field.y0 + 4 &&
      line.x1 >= field.x0 - 4 &&
      line.x0 <= field.x1 + 4;
}

bool _leftAligned(_Box field, _SourceLine line) {
  return line.x1 <= field.x0 + 4 &&
      line.y1 >= field.y0 - 4 &&
      line.y0 <= field.y1 + 4;
}

double _verticalGap(_Box field, _SourceLine line) {
  return math.max(0, field.y0 - line.y1);
}

double _overlapArea(_Box field, _SourceLine line) {
  final double width =
      math.min(field.x1, line.x1) - math.max(field.x0, line.x0);
  final double height =
      math.min(field.y1, line.y1) - math.max(field.y0, line.y0);
  return math.max(0, width) * math.max(0, height);
}

String? _expectedType(_Suggestion suggestion) {
  final String? label = suggestion.labelText;
  if (label == null) {
    return null;
  }
  final String folded = _fold(label).replaceAll(RegExp(r'[^a-z0-9äöüß ]'), ' ');
  final String compact = folded.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (compact.contains('unterschrift')) {
    return 'signature';
  }
  if (compact.contains('datum') ||
      compact.contains('geburtstag') ||
      compact.contains('ab wann') ||
      compact == 'wann') {
    return 'date';
  }
  if (_isNumberLabel(label, compact)) {
    return 'number';
  }
  if (_checkboxLabels.contains(compact) ||
      compact == 'ja' ||
      compact == 'nein' ||
      compact.startsWith('ja,') ||
      compact.startsWith('nein,')) {
    return 'checkbox';
  }
  return null;
}

// Labels that are sentences, questions or option paragraphs rather than a
// value field. They can contain a number word by accident ("Zahl der ...",
// "in Höhe") without asking for a numeric entry.
const Set<String> _proseLabelHeads = <String>{
  'wird',
  'werden',
  'ist',
  'sind',
  'haben',
  'hat',
  'wurde',
  'wurden',
  'falls',
  'wenn',
  'bitte',
  'ja',
  'nein',
  'wer',
  'wie',
  'was',
  'wo',
  'wann',
  'kann',
  'koennen',
};

const int _maxValueLabelTokens = 8;

// A value noun has to be a whole word (or a compound ending in one): the
// prose and option labels of the form are full of "Hauptmieter",
// "Untermieter", "Quadratmeter", "gemietet" and "erhöhen", none of which are
// money fields. Measurement units are matched separately because their labels
// are often written as an instruction sentence.
bool _isValueToken(String token) {
  return token == 'hoehe' ||
      token == 'zahl' ||
      token == 'anzahl' ||
      token == 'cent' ||
      token.endsWith('miete') ||
      token.endsWith('zahlung') ||
      token.endsWith('betrag') ||
      token.endsWith('einkommen') ||
      token.endsWith('summe');
}

bool _isMeasurementLabel(String label, String compact) {
  final String folded = _fold(label);
  if (folded.contains('m²') || folded.contains('m³')) {
    return true;
  }
  final List<String> tokens = compact
      .split(' ')
      .where((String token) => token.isNotEmpty)
      .toList();
  if (tokens.contains('quadratmeter') ||
      tokens.contains('qm') ||
      tokens.contains('m2') ||
      tokens.any((String token) => token.endsWith('flaeche'))) {
    return true;
  }
  return RegExp(r'(^| )m 2( |$)').hasMatch(compact);
}

bool _isNumberLabel(String label, String compact) {
  // A printed measurement unit is the value cue even when the label is a
  // prose instruction ("... nur die Quadratmeter der Räume an ...").
  if (_isMeasurementLabel(label, compact)) {
    return true;
  }
  // Comma/verb structures belong to prose or option rows, not to a field
  // label. A question-marked amount caption ("In welcher Höhe?") is still a
  // value field.
  if (RegExp(r'[,.!;:]').hasMatch(label)) {
    return false;
  }
  final List<String> tokens = compact
      .split(' ')
      .where((String token) => token.isNotEmpty)
      .toList();
  if (tokens.isEmpty || tokens.length > _maxValueLabelTokens) {
    return false;
  }
  if (_proseLabelHeads.contains(tokens.first)) {
    return false;
  }
  // A nominalization that governs a genitive is an option row
  // ("Erhöhung der Miete"), not a value field. A payment noun such as
  // "Zahlung" is itself a value token and stays numeric.
  for (int index = 0; index + 1 < tokens.length; index++) {
    if (tokens[index].endsWith('ung') &&
        !_isValueToken(tokens[index]) &&
        (tokens[index + 1] == 'der' || tokens[index + 1] == 'des')) {
      return false;
    }
  }
  final List<int> valueTokens = <int>[
    for (int index = 0; index < tokens.length; index++)
      if (_isValueToken(tokens[index])) index,
  ];
  if (valueTokens.isEmpty) {
    return false;
  }
  // A trailing "in Höhe" is only a value field when a value noun introduces
  // it ("Betrag in Höhe"). "Verletztengeld in Höhe" is a checkbox option with
  // the amount caption of the adjacent column attached to it.
  for (final int index in valueTokens) {
    if (tokens[index] == 'hoehe' &&
        index > 0 &&
        tokens[index - 1] == 'in' &&
        !tokens.take(index - 1).any(_isValueToken)) {
      return false;
    }
  }
  return true;
}

const Set<String> _checkboxLabels = <String>{
  'weiblich',
  'männlich',
  'maennlich',
  'divers',
  'k.a.',
  'ka',
  'ledig',
  'verheiratet',
  'getrennt lebend',
  'geschieden',
  'verwitwet',
  'eingetragene lebenspartnerschaft',
  'nichteheliche lebensgemeinschaft',
  'arbeitnehmer/in',
  'selbständige/r',
  'selbstaendige/r',
  'beamter/beamtin',
  'student/in oder auszubildende/r',
  'rentner/in oder pensionär/in',
  'rentner/in oder pensionaer/in',
  'arbeitslos',
  'aus sonstigen gründen nicht erwerbstätig',
  'aus sonstigen gruenden nicht erwerbstaetig',
  'erstantrag',
  'weiterleistungsantrag',
  'erhöhungsantrag',
  'erhoehungsantrag',
  'erhöhung der personenzahl',
  'erhoehung der personenzahl',
  'verringerung des einkommens',
  'erhöhung der miete',
  'erhoehung der miete',
};

bool _typeCompatible(String expected, String actual) {
  if (expected == actual) {
    return true;
  }
  if (expected == 'text' && actual == 'multiline') {
    return true;
  }
  if (expected == 'number' && actual == 'text') {
    return false;
  }
  return false;
}

_Suggestion? _bestSuggestion(
  List<_Suggestion> suggestions,
  _Box box, {
  required int page,
  required String type,
}) {
  _Suggestion? best;
  double bestIou = 0;
  for (final _Suggestion suggestion in suggestions) {
    if (suggestion.pageIndex != page || suggestion.proposedType != type) {
      continue;
    }
    final double iou = _iou(box, suggestion.box);
    if (iou > bestIou) {
      bestIou = iou;
      best = suggestion;
    }
  }
  return bestIou >= 0.5 ? best : null;
}

double _iou(_Box a, _Box b) {
  final double x0 = math.max(a.x0, b.x0);
  final double y0 = math.max(a.y0, b.y0);
  final double x1 = math.min(a.x1, b.x1);
  final double y1 = math.min(a.y1, b.y1);
  final double intersection = math.max(0, x1 - x0) * math.max(0, y1 - y0);
  if (intersection <= 0) {
    return 0;
  }
  final double union = a.area + b.area - intersection;
  return union <= 0 ? 0 : intersection / union;
}

// Two lines share a row when their vertical extents overlap by at least half
// of the shorter line. This tolerates baseline and font-metric differences
// without reaching into an adjacent row.
bool _sharesRow(_SourceLine a, _SourceLine b) {
  final double overlap = math.min(a.y1, b.y1) - math.max(a.y0, b.y0);
  final double minHeight = math.min(a.y1 - a.y0, b.y1 - b.y0);
  return minHeight > 0 && overlap >= 0.5 * minHeight;
}

// Two lines share a column when their horizontal extents overlap at all.
// Touching or disjoint columns must stay separate, so no tolerance is added.
bool _sharesColumn(_SourceLine a, _SourceLine b) {
  return math.min(a.x1, b.x1) - math.max(a.x0, b.x0) > 0;
}

int _find(List<int> parent, int index) {
  int root = index;
  while (parent[root] != root) {
    root = parent[root];
  }
  while (parent[index] != root) {
    final int next = parent[index];
    parent[index] = root;
    index = next;
  }
  return root;
}

void _union(List<int> parent, int a, int b) {
  final int rootA = _find(parent, a);
  final int rootB = _find(parent, b);
  if (rootA != rootB) {
    parent[rootB] = rootA;
  }
}

_OcrScore _scoreOcrControl(
  Map<String, Object?> run,
  List<_SourceLine> sourceLines,
) {
  final Map<String, Object?> control = _map(run['ocrControl'], 'ocrControl');
  final int pageIndex = _int(control['pageIndex'], 'ocrControl.pageIndex');
  final List<Object?> rawLines = _list(control['lines'], 'ocrControl.lines');
  final List<_SourceLine> ocrLines = <_SourceLine>[];
  for (int index = 0; index < rawLines.length; index++) {
    final Map<String, Object?> raw = _map(
      rawLines[index],
      'ocrControl.lines[$index]',
    );
    final Map<String, Object?> rect = _map(raw['rect'], 'ocrControl.rect');
    ocrLines.add(
      _SourceLine(
        page: pageIndex,
        x0: _num(rect['x'], 'rect.x'),
        y0: _num(rect['y'], 'rect.y'),
        x1: _num(rect['x'], 'rect.x') + _num(rect['width'], 'rect.width'),
        y1: _num(rect['y'], 'rect.y') + _num(rect['height'], 'rect.height'),
        text: _string(raw['text'], 'ocrControl.text'),
      ),
    );
  }
  final List<_SourceLine> gtLines = sourceLines
      .where((_SourceLine line) => line.page == pageIndex)
      .toList(growable: false);
  // ML Kit emits line segments, while pdftotext splits a visual row into one
  // line per column or cell. Pair by geometry, never by line index: the
  // vertical overlap selects the row band and the horizontal overlap selects
  // its columns. Connected components of overlapping GT and OCR lines are
  // alignment units, so an OCR line that spans several text-layer lines
  // merges them, and several OCR lines that cover one text-layer line merge
  // too. Line segmentation therefore stops counting as character
  // deletions/insertions.
  final int gtCount = gtLines.length;
  final int ocrCount = ocrLines.length;
  final List<int> parent = List<int>.generate(gtCount + ocrCount, (int i) => i);
  for (int oi = 0; oi < ocrCount; oi++) {
    for (int gi = 0; gi < gtCount; gi++) {
      if (_sharesRow(ocrLines[oi], gtLines[gi]) &&
          _sharesColumn(ocrLines[oi], gtLines[gi])) {
        _union(parent, gi, gtCount + oi);
      }
    }
  }
  final Map<int, List<int>> gtComponents = <int, List<int>>{};
  for (int gi = 0; gi < gtCount; gi++) {
    gtComponents.putIfAbsent(_find(parent, gi), () => <int>[]).add(gi);
  }
  final Map<int, List<int>> ocrComponents = <int, List<int>>{};
  for (int oi = 0; oi < ocrCount; oi++) {
    ocrComponents
        .putIfAbsent(_find(parent, gtCount + oi), () => <int>[])
        .add(oi);
  }
  int substitutions = 0;
  int deletions = 0;
  int insertions = 0;
  int gtChars = 0;
  for (final _SourceLine gt in gtLines) {
    gtChars += _codepoints(gt.text);
  }
  for (final MapEntry<int, List<int>> entry in gtComponents.entries) {
    final List<int> matchedOcr = ocrComponents[entry.key] ?? const <int>[];
    if (matchedOcr.isEmpty) {
      for (final int gi in entry.value) {
        deletions += _codepoints(gtLines[gi].text);
      }
      continue;
    }
    final String gtText = entry.value
        .map((int gi) => gtLines[gi].text)
        .join(' ');
    final String ocrText = matchedOcr
        .map((int oi) => ocrLines[oi].text)
        .join(' ');
    final _Align align = _align(gtText, ocrText);
    substitutions += align.substitutions;
    deletions += align.deletions;
    insertions += align.insertions;
  }
  for (final MapEntry<int, List<int>> entry in ocrComponents.entries) {
    if (gtComponents.containsKey(entry.key)) {
      continue;
    }
    for (final int oi in entry.value) {
      insertions += _codepoints(ocrLines[oi].text);
    }
  }
  final int denominator = math.max(1, gtChars);
  // Line-pairing report: the same connected components, classified by how
  // many GT and OCR lines they bind. It explains the CER granularity without
  // changing the CER value or its denominator.
  int matchedComponents = 0;
  int splitComponents = 0;
  int mergedComponents = 0;
  int mixedComponents = 0;
  int gapGtLines = 0;
  for (final MapEntry<int, List<int>> entry in gtComponents.entries) {
    final List<int> matchedOcr = ocrComponents[entry.key] ?? const <int>[];
    final int gtLinesInComponent = entry.value.length;
    final int ocrLinesInComponent = matchedOcr.length;
    if (ocrLinesInComponent == 0) {
      gapGtLines += gtLinesInComponent;
    } else if (gtLinesInComponent == 1 && ocrLinesInComponent == 1) {
      matchedComponents++;
    } else if (gtLinesInComponent == 1) {
      splitComponents++;
    } else if (ocrLinesInComponent == 1) {
      mergedComponents++;
    } else {
      mixedComponents++;
    }
  }
  int extraOcrLines = 0;
  for (final MapEntry<int, List<int>> entry in ocrComponents.entries) {
    if (!gtComponents.containsKey(entry.key)) {
      extraOcrLines += entry.value.length;
    }
  }
  final _OcrPairing pairing = _OcrPairing(
    gtLines: gtCount,
    ocrLines: ocrCount,
    matched: matchedComponents,
    split: splitComponents,
    merged: mergedComponents,
    mixed: mixedComponents,
    gapGtLines: gapGtLines,
    extraOcrLines: extraOcrLines,
  );
  return _OcrScore(
    lines: ocrLines.length,
    cer: (substitutions + deletions + insertions) / denominator,
    substitutions: substitutions,
    deletions: deletions,
    insertions: insertions,
    pairing: pairing,
  );
}

_Align _align(String a, String b) {
  final List<int> left = a.runes.toList(growable: false);
  final List<int> right = b.runes.toList(growable: false);
  final List<List<int>> matrix = List<List<int>>.generate(
    left.length + 1,
    (_) => List<int>.filled(right.length + 1, 0),
  );
  for (int i = 0; i <= left.length; i++) {
    matrix[i][0] = i;
  }
  for (int j = 0; j <= right.length; j++) {
    matrix[0][j] = j;
  }
  for (int i = 1; i <= left.length; i++) {
    for (int j = 1; j <= right.length; j++) {
      final int cost = left[i - 1] == right[j - 1] ? 0 : 1;
      matrix[i][j] = math.min(
        math.min(matrix[i - 1][j] + 1, matrix[i][j - 1] + 1),
        matrix[i - 1][j - 1] + cost,
      );
    }
  }
  int i = left.length;
  int j = right.length;
  int substitutions = 0;
  int deletions = 0;
  int insertions = 0;
  while (i > 0 || j > 0) {
    if (i > 0 &&
        j > 0 &&
        matrix[i][j] ==
            matrix[i - 1][j - 1] + (left[i - 1] == right[j - 1] ? 0 : 1)) {
      if (left[i - 1] != right[j - 1]) {
        substitutions++;
      }
      i--;
      j--;
    } else if (i > 0 && matrix[i][j] == matrix[i - 1][j] + 1) {
      deletions++;
      i--;
    } else {
      insertions++;
      j--;
    }
  }
  return _Align(
    substitutions: substitutions,
    deletions: deletions,
    insertions: insertions,
  );
}

int _codepoints(String value) => value.runes.length;

String _fold(String value) {
  return value
      .toLowerCase()
      .replaceAll('ä', 'ae')
      .replaceAll('ö', 'oe')
      .replaceAll('ü', 'ue')
      .replaceAll('ß', 'ss');
}

bool _filledLegExists(Map<String, Object?> run, String key) {
  final Object? leg = run[key];
  return leg is Map<String, Object?> && leg.isNotEmpty;
}

// ---------------------------------------------------------------------------
// Extended metrics (additive; never part of the verdict).
// ---------------------------------------------------------------------------

Map<String, Object?> _buildExtendedMetrics({
  required Map<String, Object?> run,
  required List<_Suggestion> suggestions,
  required List<_LabelMatch> labelMatches,
  required List<String?> expectedTypes,
  required int pageCount,
  required Map<int, _CheckboxBreakdown> checkboxPages,
  required List<_Box> checkboxGroundTruth,
  required _OcrPairing ocrPairing,
}) {
  return <String, Object?>{
    'schemaVersion': _extendedSchemaVersion,
    'breakdown': _buildBreakdown(
      suggestions: suggestions,
      labelMatches: labelMatches,
      expectedTypes: expectedTypes,
      pageCount: pageCount,
      checkboxPages: checkboxPages,
    ),
    'positions': _buildPositions(
      run: run,
      suggestions: suggestions,
      checkboxGroundTruth: checkboxGroundTruth,
    ),
    'timing': _buildTiming(run),
    'memory': _buildMemory(run),
    'correctionEffort': _buildCorrectionEffort(run),
    'ocrPairing': ocrPairing.toJson(),
  };
}

Map<String, Object?> _buildBreakdown({
  required List<_Suggestion> suggestions,
  required List<_LabelMatch> labelMatches,
  required List<String?> expectedTypes,
  required int pageCount,
  required Map<int, _CheckboxBreakdown> checkboxPages,
}) {
  final Map<int, List<int>> byPage = <int, List<int>>{};
  for (int index = 0; index < suggestions.length; index++) {
    byPage.putIfAbsent(suggestions[index].pageIndex, () => <int>[]).add(index);
  }
  final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
  for (int pageIndex = 0; pageIndex < pageCount; pageIndex++) {
    final Map<String, Object?> group = _groupMetrics(
      indexes: byPage[pageIndex] ?? const <int>[],
      suggestions: suggestions,
      labelMatches: labelMatches,
      expectedTypes: expectedTypes,
    );
    pages.add(<String, Object?>{
      'page': pageIndex + 1,
      ...group,
      'checkboxes': (checkboxPages[pageIndex] ?? _CheckboxBreakdown()).toJson(),
    });
  }

  final Map<String, List<int>> byClass = <String, List<int>>{};
  for (int index = 0; index < suggestions.length; index++) {
    byClass
        .putIfAbsent(suggestions[index].proposedType, () => <int>[])
        .add(index);
  }
  final List<String> unknownClasses =
      byClass.keys.where((String type) => !_types.contains(type)).toList()
        ..sort();
  final List<String> classOrder = <String>[
    for (final String type in _typeOrder)
      if (byClass.containsKey(type)) type,
    ...unknownClasses,
  ];
  final List<Map<String, Object?>> classes = <Map<String, Object?>>[];
  for (final String type in classOrder) {
    classes.add(<String, Object?>{
      'class': type,
      ..._groupMetrics(
        indexes: byClass[type]!,
        suggestions: suggestions,
        labelMatches: labelMatches,
        expectedTypes: expectedTypes,
      ),
    });
  }
  return <String, Object?>{'pages': pages, 'classes': classes};
}

Map<String, Object?> _groupMetrics({
  required List<int> indexes,
  required List<_Suggestion> suggestions,
  required List<_LabelMatch> labelMatches,
  required List<String?> expectedTypes,
}) {
  int labeled = 0;
  int matched = 0;
  int mismatched = 0;
  int noSource = 0;
  int strong = 0;
  int typeMismatches = 0;
  for (final int index in indexes) {
    final _Suggestion suggestion = suggestions[index];
    if (suggestion.labelText != null) {
      labeled++;
    }
    switch (labelMatches[index]) {
      case _LabelMatch.matched:
        matched++;
      case _LabelMatch.mismatched:
        mismatched++;
      case _LabelMatch.noSource:
        noSource++;
      case _LabelMatch.notLabeled:
        break;
    }
    final String? expected = expectedTypes[index];
    if (expected != null) {
      strong++;
      if (!_typeCompatible(expected, suggestion.proposedType)) {
        typeMismatches++;
      }
    }
  }
  return <String, Object?>{
    'suggestions': indexes.length,
    'labeled': labeled,
    'labels': <String, Object?>{
      'coverage': indexes.isEmpty ? 0 : labeled / indexes.length,
      'accuracy': labeled == 0 ? 0 : matched / labeled,
      'matched': matched,
      'mismatched': mismatched,
      'noSource': noSource,
    },
    'types': <String, Object?>{
      'strong': strong,
      'mismatches': typeMismatches,
      'mismatchRate': strong == 0 ? 0 : typeMismatches / strong,
    },
  };
}

Map<String, Object?> _buildPositions({
  required Map<String, Object?> run,
  required List<_Suggestion> suggestions,
  required List<_Box> checkboxGroundTruth,
}) {
  final List<Map<String, Object?>> legs = <Map<String, Object?>>[];
  int matchedLegs = 0;
  double iouSum = 0;
  for (final MapEntry<String, String> definition in _legTypes.entries) {
    final Object? rawLeg = run[definition.key];
    if (rawLeg is! Map) {
      continue;
    }
    final Map<String, Object?> leg = rawLeg.cast<String, Object?>();
    if (leg.isEmpty) {
      continue;
    }
    final int pageIndex = _int(leg['pageIndex'], '${definition.key}.pageIndex');
    final Map<String, Object?> rect = _map(
      leg['rect'],
      '${definition.key}.rect',
    );
    final double x = _num(rect['x'], '${definition.key}.rect.x');
    final double y = _num(rect['y'], '${definition.key}.rect.y');
    final _Box box = _Box(
      page: pageIndex,
      x0: x,
      y0: y,
      x1: x + _num(rect['width'], '${definition.key}.rect.width'),
      y1: y + _num(rect['height'], '${definition.key}.rect.height'),
    );
    double bestIou = 0;
    String? referenceId;
    String? referenceType;
    int? referenceIndex;
    if (definition.value == 'checkbox') {
      for (int index = 0; index < checkboxGroundTruth.length; index++) {
        final _Box candidate = checkboxGroundTruth[index];
        if (candidate.page != pageIndex) {
          continue;
        }
        final double iou = _iou(box, candidate);
        if (iou > bestIou) {
          bestIou = iou;
          referenceIndex = index;
        }
      }
    } else {
      for (final _Suggestion suggestion in suggestions) {
        if (suggestion.pageIndex != pageIndex) {
          continue;
        }
        final double iou = _iou(box, suggestion.box);
        if (iou > bestIou) {
          bestIou = iou;
          referenceId = suggestion.id;
          referenceType = suggestion.proposedType;
        }
      }
    }
    final bool matched = bestIou >= _positionIouThreshold;
    if (matched) {
      matchedLegs++;
    }
    iouSum += bestIou;
    legs.add(<String, Object?>{
      'leg': definition.key,
      'type': definition.value,
      'page': pageIndex + 1,
      'rect': <double>[box.x0, box.y0, box.x1, box.y1],
      'reference': definition.value == 'checkbox'
          ? 'checkbox-gt-v2'
          : 'run-suggestion',
      'referenceId': referenceId,
      'referenceType': referenceType,
      'referenceIndex': referenceIndex,
      'iou': bestIou,
      'matched': matched,
    });
  }
  return <String, Object?>{
    'iouThreshold': _positionIouThreshold,
    'legs': legs,
    'summary': <String, Object?>{
      'legs': legs.length,
      'matched': matchedLegs,
      'meanIou': legs.isEmpty ? 0 : iouSum / legs.length,
    },
  };
}

Map<String, Object?> _buildTiming(Map<String, Object?> run) {
  final List<double> analysisSamples = <double>[];
  final Object? content = run['content'];
  if (content is Map) {
    final Object? pages = content['pages'];
    if (pages is List) {
      for (final Object? page in pages) {
        if (page is! Map) {
          continue;
        }
        final Object? timing = page['timing'];
        if (timing is! Map) {
          continue;
        }
        final Object? value = timing['analysisMs'];
        if (value is num) {
          analysisSamples.add(value.toDouble());
        }
      }
    }
  }
  final List<double> exportSamples = <double>[];
  final Object? export = run['export'];
  if (export is Map) {
    final Object? timing = export['timing'];
    if (timing is Map) {
      final Object? pageMs = timing['pageMs'];
      if (pageMs is List) {
        for (final Object? value in pageMs) {
          if (value is num) {
            exportSamples.add(value.toDouble());
          }
        }
      }
      if (exportSamples.isEmpty) {
        final Object? totalMs = timing['totalMs'];
        if (totalMs is num) {
          exportSamples.add(totalMs.toDouble());
        }
      }
    }
  }
  return <String, Object?>{
    'analysisMs': _latency(
      analysisSamples,
      'content.pages[].timing.analysisMs',
    ),
    'exportMs': _latency(
      exportSamples,
      'export.timing.pageMs[] or export.timing.totalMs',
    ),
  };
}

Map<String, Object?> _latency(List<double> samples, String missingInput) {
  if (samples.isEmpty) {
    return <String, Object?>{
      'status': 'NOT_RUN',
      'samples': 0,
      'p50Ms': null,
      'p95Ms': null,
      'missingInput': missingInput,
    };
  }
  final List<double> sorted = List<double>.of(samples)..sort();
  return <String, Object?>{
    'status': 'RUN',
    'samples': sorted.length,
    'p50Ms': _percentile(sorted, 0.5),
    'p95Ms': _percentile(sorted, 0.95),
    'minMs': sorted.first,
    'maxMs': sorted.last,
    'missingInput': null,
  };
}

// Linear interpolation between the closest ranks (R-7 / PERCENTILE.INC).
double _percentile(List<double> sorted, double fraction) {
  if (sorted.length == 1) {
    return sorted.first;
  }
  final double rank = (sorted.length - 1) * fraction;
  final int lower = rank.floor();
  final int upper = rank.ceil();
  if (lower == upper) {
    return sorted[lower];
  }
  final double weight = rank - lower;
  return sorted[lower] * (1 - weight) + sorted[upper] * weight;
}

Map<String, Object?> _buildMemory(Map<String, Object?> run) {
  final Object? memory = run['memory'];
  if (memory is Map) {
    final Object? peakBytes = memory['peakBytes'];
    if (peakBytes is num) {
      return <String, Object?>{
        'status': 'RUN',
        'peakBytes': peakBytes,
        'missingInput': null,
      };
    }
  }
  return <String, Object?>{
    'status': 'NOT_RUN',
    'peakBytes': null,
    'missingInput': 'run.memory.peakBytes',
  };
}

Map<String, Object?> _buildCorrectionEffort(Map<String, Object?> run) {
  final Map<String, Object?> result = <String, Object?>{
    'status': 'NOT_RUN',
    'fieldsTouched': null,
    'charactersEdited': null,
    'seconds': null,
    'missingInput':
        'run.correctionEffort {fieldsTouched, charactersEdited, seconds}',
  };
  final Object? effort = run['correctionEffort'];
  if (effort is Map) {
    bool recorded = false;
    for (final String key in <String>[
      'fieldsTouched',
      'charactersEdited',
      'seconds',
    ]) {
      final Object? value = effort[key];
      if (value is num) {
        result[key] = value;
        recorded = true;
      }
    }
    if (recorded) {
      result['status'] = 'RUN';
      result['missingInput'] = null;
    }
  }
  return result;
}

// ---------------------------------------------------------------------------
// Input readers.
// ---------------------------------------------------------------------------

_TextLayer _readTextLayer(String pdfPath) {
  final ProcessResult result;
  try {
    result = Process.runSync('pdftotext', <String>[
      '-bbox-layout',
      '-enc',
      'UTF-8',
      pdfPath,
      '-',
    ]);
  } on ProcessException catch (error) {
    throw _InputError('cannot run pdftotext: ${error.message}');
  }
  if (result.exitCode != 0) {
    throw _InputError('pdftotext failed with exit ${result.exitCode}');
  }
  final String xml = result.stdout as String;
  final List<_SourceLine> lines = <_SourceLine>[];
  final Map<int, double> pageWidths = <int, double>{};
  final RegExp pagePattern = RegExp(
    r'<page width="([0-9.]+)" height="([0-9.]+)">(.*?)</page>',
    dotAll: true,
  );
  int pageIndex = 0;
  for (final RegExpMatch page in pagePattern.allMatches(xml)) {
    pageWidths[pageIndex] = double.parse(page.group(1)!);
    final String body = page.group(3)!;
    final RegExp linePattern = RegExp(
      r'<line xMin="([0-9.]+)" yMin="([0-9.]+)" xMax="([0-9.]+)" yMax="([0-9.]+)">(.*?)</line>',
      dotAll: true,
    );
    for (final RegExpMatch line in linePattern.allMatches(body)) {
      final String text = RegExp(r'<word[^>]*>(.*?)</word>', dotAll: true)
          .allMatches(line.group(5)!)
          .map((RegExpMatch word) => _unescape(word.group(1)!))
          .join(' ')
          .trim();
      if (text.isEmpty) {
        continue;
      }
      lines.add(
        _SourceLine(
          page: pageIndex,
          x0: double.parse(line.group(1)!),
          y0: double.parse(line.group(2)!),
          x1: double.parse(line.group(3)!),
          y1: double.parse(line.group(4)!),
          text: text,
        ),
      );
    }
    pageIndex++;
  }
  if (lines.isEmpty) {
    throw const _InputError('the PDF text layer is empty');
  }
  return _TextLayer(lines, pageWidths);
}

List<_Box> _readCheckboxGroundTruth(String path) {
  final Object? decoded = _readJson(path);
  if (decoded is! List<Object?>) {
    throw const _InputError('checkbox ground truth must be a JSON array');
  }
  final List<_Box> boxes = <_Box>[];
  for (int index = 0; index < decoded.length; index++) {
    final Map<String, Object?> raw = _map(decoded[index], 'checkbox[$index]');
    final List<Object?> bbox = _list(raw['bbox'], 'checkbox.bbox');
    if (bbox.length != 4) {
      throw const _InputError('checkbox bbox must have four numbers');
    }
    boxes.add(
      _Box(
        page: _int(raw['page'], 'checkbox.page') - 1,
        x0: _num(bbox[0], 'bbox'),
        y0: _num(bbox[1], 'bbox'),
        x1: _num(bbox[2], 'bbox'),
        y1: _num(bbox[3], 'bbox'),
      ),
    );
  }
  return boxes;
}

Object? _readJson(String path) {
  try {
    return jsonDecode(File(path).readAsStringSync());
  } on FileSystemException catch (error) {
    throw _InputError('cannot read $path: ${error.message}');
  } on FormatException catch (error) {
    throw _InputError('$path is not valid JSON: ${error.message}');
  }
}

Map<String, Object?> _readJsonObject(String path) {
  final Object? decoded = _readJson(path);
  if (decoded is! Map<String, Object?>) {
    throw const _InputError('run file must be a JSON object');
  }
  return decoded;
}

String _unescape(String value) {
  return value
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'");
}

Map<String, Object?> _map(Object? value, String name) {
  if (value is Map<String, Object?>) {
    return value;
  }
  if (value is Map) {
    return value.cast<String, Object?>();
  }
  throw _InputError('$name is not an object');
}

List<Object?> _list(Object? value, String name) {
  if (value is List<Object?>) {
    return value;
  }
  if (value is List) {
    return value.cast<Object?>();
  }
  throw _InputError('$name is not a list');
}

String _string(Object? value, String name) {
  if (value is String) {
    return value;
  }
  throw _InputError('$name is not a string');
}

int _int(Object? value, String name) {
  if (value is int) {
    return value;
  }
  throw _InputError('$name is not an integer');
}

double _num(Object? value, String name) {
  if (value is num) {
    return value.toDouble();
  }
  throw _InputError('$name is not a number');
}

// ---------------------------------------------------------------------------
// Models.
// ---------------------------------------------------------------------------

final class _Options {
  const _Options({
    required this.run,
    required this.pdf,
    required this.checkboxGroundTruth,
    required this.output,
    required this.markdown,
    required this.help,
    this.legacyLabelMatch = false,
  });

  final String run;
  final String pdf;
  final String checkboxGroundTruth;
  final String output;
  final String? markdown;
  final bool help;
  final bool legacyLabelMatch;

  static _Options parse(List<String> arguments) {
    String? run;
    String? pdf;
    String? checkboxGt;
    String? output;
    String? markdown;
    bool help = false;
    bool legacyLabelMatch = false;
    for (int index = 0; index < arguments.length; index++) {
      final String argument = arguments[index];
      String next() {
        if (index + 1 >= arguments.length) {
          throw _UsageError('missing value for $argument');
        }
        return arguments[++index];
      }

      switch (argument) {
        case '--run':
          run = next();
        case '--pdf':
          pdf = next();
        case '--checkbox-gt':
          checkboxGt = next();
        case '--output':
          output = next();
        case '--markdown':
          markdown = next();
        case '--legacy-label-match':
          legacyLabelMatch = true;
        case '-h':
        case '--help':
          help = true;
        default:
          throw _UsageError('unknown argument $argument');
      }
    }
    if (help) {
      return const _Options(
        run: '',
        pdf: '',
        checkboxGroundTruth: '',
        output: '',
        markdown: null,
        help: true,
      );
    }
    if (run == null || pdf == null || checkboxGt == null || output == null) {
      throw const _UsageError(
        '--run, --pdf, --checkbox-gt and --output are required',
      );
    }
    return _Options(
      run: run,
      pdf: pdf,
      checkboxGroundTruth: checkboxGt,
      output: output,
      markdown: markdown,
      help: false,
      legacyLabelMatch: legacyLabelMatch,
    );
  }
}

final class _Suggestion {
  const _Suggestion({
    required this.id,
    required this.pageIndex,
    required this.box,
    required this.proposedType,
    required this.labelText,
    required this.ocrUsed,
  });

  factory _Suggestion.fromJson(Map<String, Object?> json) {
    final Map<String, Object?> rect = _map(json['rect'], 'suggestion.rect');
    final Map<String, Object?> evidence = _map(
      json['evidence'],
      'suggestion.evidence',
    );
    return _Suggestion(
      id: _string(json['id'], 'suggestion.id'),
      pageIndex: _int(json['pageIndex'], 'suggestion.pageIndex'),
      box: _Box(
        page: _int(json['pageIndex'], 'suggestion.pageIndex'),
        x0: _num(rect['x'], 'rect.x'),
        y0: _num(rect['y'], 'rect.y'),
        x1: _num(rect['x'], 'rect.x') + _num(rect['width'], 'rect.width'),
        y1: _num(rect['y'], 'rect.y') + _num(rect['height'], 'rect.height'),
      ),
      proposedType: _string(json['proposedType'], 'suggestion.proposedType'),
      labelText: json['labelText'] is String
          ? json['labelText']! as String
          : null,
      ocrUsed: evidence['ocrUsed'] == true,
    );
  }

  final String id;
  final int pageIndex;
  final _Box box;
  final String proposedType;
  final String? labelText;
  final bool ocrUsed;
}

final class _Box {
  const _Box({
    required this.page,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  });

  final int page;
  final double x0;
  final double y0;
  final double x1;
  final double y1;

  double get area => math.max(0, x1 - x0) * math.max(0, y1 - y0);
}

final class _SourceLine {
  const _SourceLine({
    required this.page,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
    required this.text,
  });

  final int page;
  final double x0;
  final double y0;
  final double x1;
  final double y1;
  final String text;
}

final class _TextLayer {
  const _TextLayer(this.lines, this.pageWidths);

  final List<_SourceLine> lines;
  final Map<int, double> pageWidths;
}

final class _CheckboxBreakdown {
  int groundTruth = 0;
  int tp = 0;
  int fn = 0;
  int fp = 0;

  double get recall => groundTruth == 0 ? 0 : tp / groundTruth;

  double get precision => (tp + fp) == 0 ? 0 : tp / (tp + fp);

  Map<String, Object?> toJson() => <String, Object?>{
    'groundTruth': groundTruth,
    'tp': tp,
    'fn': fn,
    'fp': fp,
    'recall': recall,
    'precision': precision,
  };
}

final class _OcrPairing {
  const _OcrPairing({
    required this.gtLines,
    required this.ocrLines,
    required this.matched,
    required this.split,
    required this.merged,
    required this.mixed,
    required this.gapGtLines,
    required this.extraOcrLines,
  });

  final int gtLines;
  final int ocrLines;
  final int matched;
  final int split;
  final int merged;
  final int mixed;
  final int gapGtLines;
  final int extraOcrLines;

  Map<String, Object?> toJson() => <String, Object?>{
    'gtLines': gtLines,
    'ocrLines': ocrLines,
    'matched': matched,
    'split': split,
    'merged': merged,
    'mixed': mixed,
    'gapGtLines': gapGtLines,
    'extraOcrLines': extraOcrLines,
  };
}

final class _OcrScore {
  const _OcrScore({
    required this.lines,
    required this.cer,
    required this.substitutions,
    required this.deletions,
    required this.insertions,
    required this.pairing,
  });

  final int lines;
  final double cer;
  final int substitutions;
  final int deletions;
  final int insertions;
  final _OcrPairing pairing;
}

final class _Align {
  const _Align({
    required this.substitutions,
    required this.deletions,
    required this.insertions,
  });

  final int substitutions;
  final int deletions;
  final int insertions;
}

final class _Report {
  const _Report({
    required this.verdict,
    required this.evidenceClass,
    required this.pages,
    required this.pageAnalysis,
    required this.suggestions,
    required this.labeled,
    required this.ocrUsed,
    required this.labelCoverage,
    required this.labelAccuracy,
    required this.labelMatched,
    required this.labelMismatched,
    required this.labelNoSource,
    required this.typeCounts,
    required this.strongTypes,
    required this.typeMismatches,
    required this.typeMismatchRate,
    required this.checkboxGt,
    required this.checkboxTp,
    required this.checkboxFn,
    required this.checkboxFp,
    required this.checkboxRecall,
    required this.checkboxPrecision,
    required this.ocrLines,
    required this.ocrCer,
    required this.ocrSubstitutions,
    required this.ocrDeletions,
    required this.ocrInsertions,
    required this.exportVerified,
    required this.exportPages,
    required this.artifactSha256,
    required this.filledTypes,
    required this.violations,
    required this.failures,
    required this.extendedMetrics,
  });

  final String verdict;
  final String evidenceClass;
  final int pages;
  final Map<String, int> pageAnalysis;
  final int suggestions;
  final int labeled;
  final int ocrUsed;
  final double labelCoverage;
  final double labelAccuracy;
  final int labelMatched;
  final int labelMismatched;
  final int labelNoSource;
  final Map<String, int> typeCounts;
  final int strongTypes;
  final List<Map<String, Object?>> typeMismatches;
  final double typeMismatchRate;
  final int checkboxGt;
  final int checkboxTp;
  final int checkboxFn;
  final int checkboxFp;
  final double checkboxRecall;
  final double checkboxPrecision;
  final int ocrLines;
  final double ocrCer;
  final int ocrSubstitutions;
  final int ocrDeletions;
  final int ocrInsertions;
  final bool exportVerified;
  final int exportPages;
  final String? artifactSha256;
  final List<String> filledTypes;
  final List<String> violations;
  final List<String> failures;
  final Map<String, Object?> extendedMetrics;

  Map<String, Object?> toJson() => <String, Object?>{
    'suiteId': 'wohngeld-mz-2023',
    'verdict': verdict,
    'evidenceClass': evidenceClass,
    'thresholds': <String, Object?>{
      'pages': _expectedPageCount,
      'minSuggestions': _minSuggestions,
      'minLabelCoverage': _minLabelCoverage,
      'minLabelAccuracy': _minLabelAccuracy,
      'minCheckboxRecall': _minCheckboxRecall,
      'minCheckboxPrecision': _minCheckboxPrecision,
      'maxTypeMismatchRate': _maxTypeMismatchRate,
      'maxCer': _maxCer,
    },
    'pages': pages,
    'pageAnalysis': pageAnalysis,
    'suggestions': suggestions,
    'labeled': labeled,
    'ocrUsed': ocrUsed,
    'labels': <String, Object?>{
      'coverage': labelCoverage,
      'accuracy': labelAccuracy,
      'matched': labelMatched,
      'mismatched': labelMismatched,
      'noSource': labelNoSource,
    },
    'types': <String, Object?>{
      'counts': typeCounts,
      'strong': strongTypes,
      'mismatches': typeMismatches,
      'mismatchRate': typeMismatchRate,
    },
    'checkboxes': <String, Object?>{
      'groundTruth': checkboxGt,
      'tp': checkboxTp,
      'fn': checkboxFn,
      'fp': checkboxFp,
      'recall': checkboxRecall,
      'precision': checkboxPrecision,
    },
    'ocrControl': <String, Object?>{
      'lines': ocrLines,
      'cer': ocrCer,
      'substitutions': ocrSubstitutions,
      'deletions': ocrDeletions,
      'insertions': ocrInsertions,
    },
    'export': <String, Object?>{
      'verified': exportVerified,
      'pages': exportPages,
      'artifactSha256': artifactSha256,
      'filledTypes': filledTypes,
    },
    'violations': violations,
    'failures': failures,
    'extendedMetrics': extendedMetrics,
  };

  String toMarkdown() {
    final StringBuffer buffer = StringBuffer()
      ..writeln('# T403 Wohngeld-Qualifikation')
      ..writeln()
      ..writeln('- **Verdikt**: `$verdict`')
      ..writeln('- **Evidenzklasse**: `$evidenceClass`')
      ..writeln('- **Seiten**: $pages')
      ..writeln(
        '- **Vorschläge**: $suggestions ($labeled mit Label, $ocrUsed mit OCR)',
      )
      ..writeln('- **Label-Coverage**: ${_percent(labelCoverage)}')
      ..writeln(
        '- **Label-Genauigkeit**: ${_percent(labelAccuracy)} '
        '($labelMatched gematcht, $labelMismatched abweichend, '
        '$labelNoSource ohne Quelle)',
      )
      ..writeln(
        '- **Typen**: ${typeCounts.entries.map((MapEntry<String, int> e) => '${e.key} ${e.value}').join(', ')}',
      )
      ..writeln(
        '- **Starke Typ-Erwartungen**: $strongTypes, '
        'Abweichungen ${typeMismatches.length} '
        '(${_percent(typeMismatchRate)})',
      )
      ..writeln(
        '- **Checkboxen**: GT $checkboxGt, TP $checkboxTp, '
        'FN $checkboxFn, FP $checkboxFp; Recall ${_percent(checkboxRecall)}, '
        'Precision ${_percent(checkboxPrecision)}',
      )
      ..writeln(
        '- **ML-Kit-Kontrolle**: $ocrLines Zeilen, CER '
        '${_percent(ocrCer)} (S $ocrSubstitutions, D $ocrDeletions, '
        'I $ocrInsertions)',
      )
      ..writeln(
        '- **Export**: ${exportVerified ? 'verifiziert' : 'nicht verifiziert'}, '
        '$exportPages Seiten, gefüllte Typen: ${filledTypes.join(', ')}',
      )
      ..writeln()
      ..writeln('## Befunde')
      ..writeln();
    if (failures.isEmpty) {
      buffer.writeln('- Keine Abweichung.');
    } else {
      for (final String failure in failures) {
        buffer.writeln('- $failure');
      }
    }
    if (violations.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('## Schema-Verletzungen')
        ..writeln();
      for (final String violation in violations) {
        buffer.writeln('- $violation');
      }
    }
    return buffer.toString();
  }
}

String _percent(double value) => '${(value * 100).toStringAsFixed(1)} %';

final class _UsageError implements Exception {
  const _UsageError(this.message);
  final String message;
}

final class _InputError implements Exception {
  const _InputError(this.message);
  final String message;
}

const String _usage = '''
Usage: dart run tools/metrics/wohngeld_qualification.dart \\
  --run <wohngeld-run.json> --pdf <Wohngeldantrag.pdf> \\
  --checkbox-gt <checkbox-gt.json> --output <report.json> \\
  [--markdown <report.md>] [--legacy-label-match]

  --legacy-label-match  Reproduce the pre-fix nearest-line-only label metric.

Exit codes: 0 PASS, 1 FAIL, 2 usage or unreadable input.
''';
