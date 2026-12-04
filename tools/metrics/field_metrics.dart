// FEX-DE-METRICS separated field metrics (host-only).
//
// This tool scores a recognition run against an explicit ground-truth file.
// It is additive: the Wohngeld qualification scorer, its verdict and its
// thresholds are untouched.
//
// Metric families (all emitted with numerator and denominator where a rate is
// printed):
//   1. label accuracy over matched claims that have GT label text,
//   2. label coverage over detected (matched) label-required GT fields,
//   3. end-to-end label recall over all label-required GT fields,
//   4. label precision over every prediction that makes a label claim,
//   5. label F1 from families 3 and 4,
//   6. exact label match (whitespace-collapsed, case-sensitive),
//   7. normalized label match (see tools/metrics/field_metrics.md),
//   8. field detection precision/recall/F1, type-agnostic and same-type,
//   9. geometric agreement on matched pairs (mean/median),
//  10. field type accuracy and a confusion matrix on matched pairs,
//  11. missing/false/duplicate counts and ambiguous label claims,
//  12. OCR CER (unchanged definition) and WER from the run's OCR control,
//  13. fully correct fields (detection + type + required label).
//
// A per-field transition matrix against a frozen baseline run is emitted when
// `--baseline` is given.
//
// Privacy: the report contains ids, page indexes, type names and aggregate
// rates. It never contains a recognized value or a document path.
//
// Usage:
//   dart run tools/metrics/field_metrics.dart \
//     --run <run.json> --gt <field-gt.json> --output <metrics.json> \
//     [--baseline <baseline-run.json>] [--gt-format auto|field-gt|checkbox-gt-v2]
//
// Exit codes: 0 metrics written, 2 usage or unreadable/invalid input.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

const int _metricsSchemaVersion = 1;
const double _iouThreshold = 0.5;

const List<String> _typeOrder = <String>[
  'text',
  'number',
  'date',
  'checkbox',
  'multiline',
  'signature',
];
const Set<String> _gtTypes = <String>{
  'text',
  'number',
  'date',
  'checkbox',
  'multiline',
  'signature',
};
const Set<String> _verificationStates = <String>{'verified', 'unverified'};
const Set<String> _verificationMethods = <String>{
  'manual',
  'vector',
  'synthetic',
};
const Set<String> _provenanceKinds = <String>{'manual', 'vector', 'synthetic'};

// Closed key sets for field GT v1, mirroring
// `tools/metrics/gt/field-gt.v1.schema.json` (`additionalProperties: false`).
// The runtime validator must reject unknown keys on every GT object so an
// embedded product prediction can never pass as ground truth.
const Set<String> _gtRootKeys = <String>{
  'schemaVersion',
  'suiteId',
  'document',
  'provenance',
  'pages',
  'fields',
  'textLines',
};
const Set<String> _gtDocumentKeys = <String>{
  'family',
  'split',
  'sourceSha256',
  'fixtureSha256',
  'note',
};
const Set<String> _gtProvenanceKeys = <String>{'kind', 'note'};
const Set<String> _gtPageKeys = <String>{'index', 'width', 'height'};
const Set<String> _gtTextLineKeys = <String>{'pageIndex', 'rect', 'text'};
const Set<String> _gtFieldKeys = <String>{
  'id',
  'pageIndex',
  'rect',
  'type',
  'labelRequired',
  'label',
  'labelRect',
  'labelSpans',
  'rowGroup',
  'verification',
};
const Set<String> _gtVerificationKeys = <String>{'state', 'method', 'note'};
const Set<String> _gtLabelSpanKeys = <String>{'text', 'rect'};
const Set<String> _gtRectKeys = <String>{'x', 'y', 'width', 'height'};

const List<String> _transitionCells = <String>[
  'correct->correct',
  'correct->wrong',
  'correct->missing',
  'wrong->correct',
  'wrong->wrong',
  'wrong->missing',
  'missing->correct',
  'missing->wrong',
  'missing->missing',
];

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
    final _GtDocument gt = _readGroundTruth(options);
    final _RunInput current = _readRun(options.run);
    final _RunInput? baseline = options.baseline == null
        ? null
        : _readRun(options.baseline!);
    final Map<String, Object?> report = _analyse(
      gt: gt,
      current: current,
      baseline: baseline,
    );
    File(options.output).writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(report)}\n',
    );
    stdout.writeln(
      'field_metrics suite=${gt.suiteId} gtFields=${gt.fields.length} '
      'predictions=${current.predictions.length} '
      'matched=${(report['matching']! as Map<String, Object?>)['matchedPairs']}',
    );
    exit(0);
  } on _InputError catch (error) {
    stderr.writeln('field_metrics: ${error.message}');
    exit(2);
  }
}

// ---------------------------------------------------------------------------
// Analysis.
// ---------------------------------------------------------------------------

Map<String, Object?> _analyse({
  required _GtDocument gt,
  required _RunInput current,
  required _RunInput? baseline,
}) {
  final List<_GtField> fields = gt.fields;
  final List<_Prediction> predictions = current.predictions;
  final List<_Pair> pairs = _match(fields, predictions);
  final Map<int, _Pair> pairByGt = <int, _Pair>{
    for (final _Pair pair in pairs) pair.gtIndex: pair,
  };

  final List<String> rowGroups = _rowGroups(fields);
  final _LabelMetrics labels = _labelMetrics(
    fields: fields,
    predictions: predictions,
    pairs: pairs,
    rowGroups: rowGroups,
  );
  final _DetectionMetrics typeAgnostic = _detectionMetrics(
    fields: fields,
    predictions: predictions,
    pairs: pairs,
    sameType: false,
  );
  final _DetectionMetrics sameType = _detectionMetrics(
    fields: fields,
    predictions: predictions,
    pairs: pairs,
    sameType: true,
  );
  final Map<String, Object?> geometry = _geometryMetrics(
    fields,
    predictions,
    pairs,
  );
  final _TypeMetrics types = _typeMetrics(fields, predictions, pairs);
  final int fullyCorrect = _countFullyCorrect(fields, predictions, pairByGt);
  final int missing = fields.length - pairs.length;
  final int missingLabelRequired = fields
      .where(
        (_GtField field) =>
            field.labelRequired && !pairByGt.containsKey(field.index),
      )
      .length;
  final int falsePredictions = predictions.length - pairs.length;
  final _DuplicateMetrics duplicates = _duplicateMetrics(
    fields: fields,
    predictions: predictions,
  );

  final int predictionClaims = predictions
      .where((_Prediction prediction) => _claim(prediction) != null)
      .length;
  final int matchedClaims = pairs
      .where((_Pair pair) => _claim(predictions[pair.predIndex]) != null)
      .length;

  return <String, Object?>{
    'metricsSchemaVersion': _metricsSchemaVersion,
    'suiteId': gt.suiteId,
    'gt': gt.describe(),
    'predictions': <String, Object?>{
      'count': predictions.length,
      'labeled': predictionClaims,
      'pages': predictions.map((_Prediction p) => p.pageIndex).toSet().length,
    },
    'matching': <String, Object?>{
      'iouThreshold': _iouThreshold,
      'gtFields': fields.length,
      'predictions': predictions.length,
      'matchedPairs': pairs.length,
      'unmatchedGt': missing,
      'unmatchedPredictions': falsePredictions,
      'duplicateAssociations': duplicates.toJson(),
    },
    'labels': labels.toJson(),
    'detection': <String, Object?>{
      'iouThreshold': _iouThreshold,
      'typeAgnostic': typeAgnostic.toJson(),
      'sameType': sameType.toJson(),
    },
    'geometry': geometry,
    'types': types.toJson(),
    'counts': <String, Object?>{
      'gtFields': fields.length,
      'gtLabelRequired': fields.where((_GtField f) => f.labelRequired).length,
      'gtMissing': <String, Object?>{
        'count': missing,
        'rate': _rate(missing, fields.length),
      },
      'gtMissingLabelRequired': <String, Object?>{
        'count': missingLabelRequired,
        'rate': _rate(
          missingLabelRequired,
          fields.where((_GtField f) => f.labelRequired).length,
        ),
      },
      'falsePredictions': <String, Object?>{
        'count': falsePredictions,
        'rate': _rate(falsePredictions, predictions.length),
      },
      'ambiguousLabelClaims': <String, Object?>{
        'count': labels.ambiguousCount,
        'rate': _rate(labels.ambiguousCount, matchedClaims),
      },
      'fullyCorrect': <String, Object?>{
        'count': fullyCorrect,
        'denominator': fields.length,
        'rate': _rate(fullyCorrect, fields.length),
      },
    },
    'ocr': _ocrMetrics(gt, current),
    'transition': _transitionMetrics(
      fields: fields,
      predictions: predictions,
      pairByGt: pairByGt,
      baseline: baseline,
    ),
  };
}

Map<String, Object?> _rate(int numerator, int denominator) {
  return <String, Object?>{
    'value': denominator == 0 ? 0.0 : numerator / denominator,
    'numerator': numerator,
    'denominator': denominator,
  };
}

// ---------------------------------------------------------------------------
// Matching.
// ---------------------------------------------------------------------------

/// Deterministic one-to-one association.
///
/// Candidates are same-page pairs with IoU >= 0.5 (type-agnostic box).
/// Candidates are sorted by IoU descending, then GT order ascending, then
/// prediction order ascending, and assigned greedily. The GT order is the
/// order in the GT file; the prediction order is the order in the run file.
/// The result is sorted by GT order for stable output.
List<_Pair> _match(List<_GtField> fields, List<_Prediction> predictions) {
  final List<_Pair> candidates = <_Pair>[];
  for (final _GtField field in fields) {
    for (final _Prediction prediction in predictions) {
      if (field.pageIndex != prediction.pageIndex) {
        continue;
      }
      final double iou = _iou(field.box, prediction.box);
      if (iou >= _iouThreshold) {
        candidates.add(
          _Pair(gtIndex: field.index, predIndex: prediction.index, iou: iou),
        );
      }
    }
  }
  candidates.sort((_Pair a, _Pair b) {
    final int byIou = b.iou.compareTo(a.iou);
    if (byIou != 0) {
      return byIou;
    }
    final int byGt = a.gtIndex.compareTo(b.gtIndex);
    if (byGt != 0) {
      return byGt;
    }
    return a.predIndex.compareTo(b.predIndex);
  });
  final Set<int> usedGt = <int>{};
  final Set<int> usedPrediction = <int>{};
  final List<_Pair> matched = <_Pair>[];
  for (final _Pair candidate in candidates) {
    if (usedGt.contains(candidate.gtIndex) ||
        usedPrediction.contains(candidate.predIndex)) {
      continue;
    }
    usedGt.add(candidate.gtIndex);
    usedPrediction.add(candidate.predIndex);
    matched.add(candidate);
  }
  matched.sort((_Pair a, _Pair b) => a.gtIndex.compareTo(b.gtIndex));
  return matched;
}

_DuplicateMetrics _duplicateMetrics({
  required List<_GtField> fields,
  required List<_Prediction> predictions,
}) {
  final Map<int, List<int>> gtCandidates = <int, List<int>>{};
  final Map<int, List<int>> predictionCandidates = <int, List<int>>{};
  for (final _GtField field in fields) {
    for (final _Prediction prediction in predictions) {
      if (field.pageIndex != prediction.pageIndex) {
        continue;
      }
      if (_iou(field.box, prediction.box) >= _iouThreshold) {
        gtCandidates
            .putIfAbsent(field.index, () => <int>[])
            .add(prediction.index);
        predictionCandidates
            .putIfAbsent(prediction.index, () => <int>[])
            .add(field.index);
      }
    }
  }
  final List<Map<String, Object?>> gtMultiplicity = <Map<String, Object?>>[];
  for (final _GtField field in fields) {
    final List<int> candidates = gtCandidates[field.index] ?? const <int>[];
    if (candidates.length > 1) {
      gtMultiplicity.add(<String, Object?>{
        'gtId': field.id,
        'predictionIds': <String>[
          for (final int index in candidates) predictions[index].id,
        ],
      });
    }
  }
  final List<Map<String, Object?>> predictionMultiplicity =
      <Map<String, Object?>>[];
  for (final _Prediction prediction in predictions) {
    final List<int> candidates =
        predictionCandidates[prediction.index] ?? const <int>[];
    if (candidates.length > 1) {
      predictionMultiplicity.add(<String, Object?>{
        'predictionId': prediction.id,
        'gtIds': <String>[for (final int index in candidates) fields[index].id],
      });
    }
  }
  return _DuplicateMetrics(
    gtFieldsWithMultiplePredictions: gtMultiplicity.length,
    predictionsMatchingMultipleFields: predictionMultiplicity.length,
    gtMultiplicity: gtMultiplicity,
    predictionMultiplicity: predictionMultiplicity,
  );
}

// ---------------------------------------------------------------------------
// Labels.
// ---------------------------------------------------------------------------

class _LabelMetrics {
  _LabelMetrics({
    required this.accuracy,
    required this.coverage,
    required this.endToEndRecall,
    required this.precision,
    required this.f1,
    required this.exactMatch,
    required this.normalizedMatch,
    required this.ambiguousCount,
    required this.ambiguousGroups,
  });

  final Map<String, Object?> accuracy;
  final Map<String, Object?> coverage;
  final Map<String, Object?> endToEndRecall;
  final Map<String, Object?> precision;
  final double f1;
  final Map<String, Object?> exactMatch;
  final Map<String, Object?> normalizedMatch;
  final int ambiguousCount;
  final List<Map<String, Object?>> ambiguousGroups;

  Map<String, Object?> toJson() => <String, Object?>{
    'accuracy': accuracy,
    'coverage': coverage,
    'endToEndRecall': endToEndRecall,
    'precision': precision,
    'f1': f1,
    'exactMatch': exactMatch,
    'normalizedMatch': normalizedMatch,
    'ambiguousClaims': <String, Object?>{
      'count': ambiguousCount,
      'groups': ambiguousGroups,
    },
  };
}

_LabelMetrics _labelMetrics({
  required List<_GtField> fields,
  required List<_Prediction> predictions,
  required List<_Pair> pairs,
  required List<String> rowGroups,
}) {
  int labeledMatches = 0;
  int verifiableClaims = 0;
  int accurate = 0;
  int exactMatches = 0;
  int normalizedMatches = 0;
  int coverageNumerator = 0;
  int coverageDenominator = 0;
  int recallNumerator = 0;
  int recallDenominator = 0;
  int claimCount = 0;
  final Map<String, Map<String, List<int>>> claimsByGroup =
      <String, Map<String, List<int>>>{};

  for (final _Prediction prediction in predictions) {
    if (_claim(prediction) != null) {
      claimCount++;
    }
  }

  for (final _GtField field in fields) {
    if (field.labelRequired) {
      recallDenominator++;
    }
  }

  for (final _Pair pair in pairs) {
    final _GtField field = fields[pair.gtIndex];
    final _Prediction prediction = predictions[pair.predIndex];
    final String? claim = _claim(prediction);
    final String? label = field.label == null
        ? null
        : _whitespace(field.label!);
    final bool hasLabel = label != null && label.isNotEmpty;
    final bool correct =
        claim != null && hasLabel && _normalizedEquals(claim, label);
    if (hasLabel) {
      labeledMatches++;
      if (correct) {
        accurate++;
      }
    }
    if (claim != null && hasLabel) {
      verifiableClaims++;
      if (_whitespace(prediction.label!) == label) {
        exactMatches++;
      }
      if (correct) {
        normalizedMatches++;
      }
    }
    if (claim != null) {
      final String group = '${field.pageIndex}|${rowGroups[field.index]}';
      final String key = _normalizeLabel(claim);
      if (key.isNotEmpty) {
        claimsByGroup
            .putIfAbsent(group, () => <String, List<int>>{})
            .putIfAbsent(key, () => <int>[])
            .add(field.index);
      }
    }
    if (field.labelRequired) {
      coverageDenominator++;
      if (claim != null) {
        coverageNumerator++;
        if (correct) {
          recallNumerator++;
        }
      }
    }
  }

  final List<Map<String, Object?>> ambiguousGroups = <Map<String, Object?>>[];
  int ambiguousCount = 0;
  final List<String> groupKeys = claimsByGroup.keys.toList()..sort();
  for (final String groupKey in groupKeys) {
    final List<String> labels = claimsByGroup[groupKey]!.keys.toList()..sort();
    for (final String label in labels) {
      final List<int> indexes = claimsByGroup[groupKey]![label]!..sort();
      if (indexes.length <= 1) {
        continue;
      }
      ambiguousCount += indexes.length - 1;
      final int split = groupKey.indexOf('|');
      ambiguousGroups.add(<String, Object?>{
        'pageIndex': int.parse(groupKey.substring(0, split)),
        'rowGroup': groupKey.substring(split + 1),
        'label': label,
        'fieldIds': <String>[for (final int index in indexes) fields[index].id],
      });
    }
  }

  final Map<String, Object?> precisionRate = _rate(accurate, claimCount);
  final Map<String, Object?> recallRate = _rate(
    recallNumerator,
    recallDenominator,
  );
  final double precisionValue = precisionRate['value']! as double;
  final double recallValue = recallRate['value']! as double;
  final double f1 = precisionValue + recallValue == 0
      ? 0.0
      : 2 * precisionValue * recallValue / (precisionValue + recallValue);

  return _LabelMetrics(
    // Accuracy is measured on every matched pair whose GT field has label
    // text: a matched field that the run leaves unlabeled is still a wrong
    // label assignment. Normalized Match stays limited to verifiable claims
    // (both sides have text), so the two rates differ when a claim is absent.
    accuracy: _rate(accurate, labeledMatches),
    coverage: _rate(coverageNumerator, coverageDenominator),
    endToEndRecall: recallRate,
    precision: precisionRate,
    f1: f1,
    exactMatch: _rate(exactMatches, verifiableClaims),
    normalizedMatch: _rate(normalizedMatches, verifiableClaims),
    ambiguousCount: ambiguousCount,
    ambiguousGroups: ambiguousGroups,
  );
}

String? _claim(_Prediction prediction) {
  if (prediction.label == null) {
    return null;
  }
  final String collapsed = _whitespace(prediction.label!);
  return collapsed.isEmpty ? null : collapsed;
}

// ---------------------------------------------------------------------------
// Detection, geometry and types.
// ---------------------------------------------------------------------------

class _DetectionMetrics {
  _DetectionMetrics({
    required this.tp,
    required this.fp,
    required this.fn,
    required this.precision,
    required this.recall,
    required this.f1,
  });

  final int tp;
  final int fp;
  final int fn;
  final Map<String, Object?> precision;
  final Map<String, Object?> recall;
  final double f1;

  Map<String, Object?> toJson() => <String, Object?>{
    'tp': tp,
    'fp': fp,
    'fn': fn,
    'precision': precision,
    'recall': recall,
    'f1': f1,
  };
}

_DetectionMetrics _detectionMetrics({
  required List<_GtField> fields,
  required List<_Prediction> predictions,
  required List<_Pair> pairs,
  required bool sameType,
}) {
  final int tp = sameType
      ? pairs
            .where(
              (_Pair pair) =>
                  fields[pair.gtIndex].type == predictions[pair.predIndex].type,
            )
            .length
      : pairs.length;
  final int fp = predictions.length - tp;
  final int fn = fields.length - tp;
  final Map<String, Object?> precision = _rate(tp, tp + fp);
  final Map<String, Object?> recall = _rate(tp, tp + fn);
  final double precisionValue = precision['value']! as double;
  final double recallValue = recall['value']! as double;
  final double f1 = precisionValue + recallValue == 0
      ? 0.0
      : 2 * precisionValue * recallValue / (precisionValue + recallValue);
  return _DetectionMetrics(
    tp: tp,
    fp: fp,
    fn: fn,
    precision: precision,
    recall: recall,
    f1: f1,
  );
}

Map<String, Object?> _geometryMetrics(
  List<_GtField> fields,
  List<_Prediction> predictions,
  List<_Pair> pairs,
) {
  final List<double> ious = <double>[];
  final List<double> dxs = <double>[];
  final List<double> dys = <double>[];
  final List<double> corners = <double>[];
  final List<double> widths = <double>[];
  final List<double> heights = <double>[];
  for (final _Pair pair in pairs) {
    final _Box gt = fields[pair.gtIndex].box;
    final _Box prediction = predictions[pair.predIndex].box;
    ious.add(pair.iou);
    dxs.add((gt.centerX - prediction.centerX).abs());
    dys.add((gt.centerY - prediction.centerY).abs());
    corners.add(_maxCornerDistance(gt, prediction));
    widths.add((gt.width - prediction.width).abs());
    heights.add((gt.height - prediction.height).abs());
  }
  return <String, Object?>{
    'matchedPairs': pairs.length,
    'iou': _stats(ious),
    'dx': _stats(dxs),
    'dy': _stats(dys),
    'cornerDistance': _stats(corners),
    'widthDeviation': _stats(widths),
    'heightDeviation': _stats(heights),
  };
}

double _maxCornerDistance(_Box a, _Box b) {
  double best = 0;
  for (final List<double> pair in <List<double>>[
    <double>[a.x0, a.y0, b.x0, b.y0],
    <double>[a.x1, a.y0, b.x1, b.y0],
    <double>[a.x1, a.y1, b.x1, b.y1],
    <double>[a.x0, a.y1, b.x0, b.y1],
  ]) {
    final double dx = pair[0] - pair[2];
    final double dy = pair[1] - pair[3];
    best = math.max(best, math.sqrt(dx * dx + dy * dy));
  }
  return best;
}

Map<String, Object?> _stats(List<double> values) {
  if (values.isEmpty) {
    return <String, Object?>{'samples': 0, 'mean': null, 'median': null};
  }
  final List<double> sorted = List<double>.of(values)..sort();
  final double sum = sorted.fold<double>(0, (double a, double b) => a + b);
  final double mean = sum / sorted.length;
  final double median;
  if (sorted.length.isOdd) {
    median = sorted[sorted.length ~/ 2];
  } else {
    median = (sorted[sorted.length ~/ 2 - 1] + sorted[sorted.length ~/ 2]) / 2;
  }
  return <String, Object?>{
    'samples': sorted.length,
    'mean': mean,
    'median': median,
  };
}

class _TypeMetrics {
  _TypeMetrics({
    required this.matchedPairs,
    required this.correct,
    required this.accuracy,
    required this.confusionMatrix,
  });

  final int matchedPairs;
  final int correct;
  final Map<String, Object?> accuracy;
  final List<Map<String, Object?>> confusionMatrix;

  Map<String, Object?> toJson() => <String, Object?>{
    'matchedPairs': matchedPairs,
    'correct': correct,
    'accuracy': accuracy,
    'confusionMatrix': confusionMatrix,
  };
}

_TypeMetrics _typeMetrics(
  List<_GtField> fields,
  List<_Prediction> predictions,
  List<_Pair> pairs,
) {
  final Map<String, Map<String, int>> counts = <String, Map<String, int>>{};
  int correct = 0;
  for (final _Pair pair in pairs) {
    final String gtType = fields[pair.gtIndex].type;
    final String predictedType = predictions[pair.predIndex].type;
    counts
        .putIfAbsent(gtType, () => <String, int>{})
        .update(predictedType, (int value) => value + 1, ifAbsent: () => 1);
    if (gtType == predictedType) {
      correct++;
    }
  }
  final List<String> gtTypes = <String>[
    for (final String type in _typeOrder)
      if (counts.containsKey(type)) type,
    ...counts.keys.where((String type) => !_typeOrder.contains(type)).toList()
      ..sort(),
  ];
  final List<Map<String, Object?>> matrix = <Map<String, Object?>>[];
  for (final String gtType in gtTypes) {
    final List<String> predictedTypes = <String>[
      for (final String type in _typeOrder)
        if (counts[gtType]!.containsKey(type)) type,
      ...counts[gtType]!.keys
          .where((String type) => !_typeOrder.contains(type))
          .toList()
        ..sort(),
    ];
    for (final String predictedType in predictedTypes) {
      matrix.add(<String, Object?>{
        'gtType': gtType,
        'predictedType': predictedType,
        'count': counts[gtType]![predictedType],
      });
    }
  }
  return _TypeMetrics(
    matchedPairs: pairs.length,
    correct: correct,
    accuracy: _rate(correct, pairs.length),
    confusionMatrix: matrix,
  );
}

// ---------------------------------------------------------------------------
// Fully correct fields and state (transition matrix).
// ---------------------------------------------------------------------------

bool _isFullyCorrect(_GtField field, _Prediction prediction, _Pair pair) {
  if (field.type != prediction.type) {
    return false;
  }
  if (!field.labelRequired) {
    return true;
  }
  final String? claim = _claim(prediction);
  final String? label = field.label == null ? null : _whitespace(field.label!);
  return claim != null &&
      label != null &&
      label.isNotEmpty &&
      _normalizedEquals(claim, label);
}

int _countFullyCorrect(
  List<_GtField> fields,
  List<_Prediction> predictions,
  Map<int, _Pair> pairByGt,
) {
  int correct = 0;
  for (final _GtField field in fields) {
    final _Pair? pair = pairByGt[field.index];
    if (pair == null) {
      continue;
    }
    if (_isFullyCorrect(field, predictions[pair.predIndex], pair)) {
      correct++;
    }
  }
  return correct;
}

String _fieldState(
  _GtField field,
  List<_Prediction> predictions,
  Map<int, _Pair> pairByGt,
) {
  final _Pair? pair = pairByGt[field.index];
  if (pair == null) {
    return 'missing';
  }
  return _isFullyCorrect(field, predictions[pair.predIndex], pair)
      ? 'correct'
      : 'wrong';
}

Map<String, Object?> _transitionMetrics({
  required List<_GtField> fields,
  required List<_Prediction> predictions,
  required Map<int, _Pair> pairByGt,
  required _RunInput? baseline,
}) {
  if (baseline == null) {
    return <String, Object?>{
      'status': 'NOT_RUN',
      'missingInput': '--baseline',
      'baselinePredictions': null,
      'baselineMatched': null,
      'unmatched': <String, Object?>{'count': null, 'denominator': null},
      'universe': null,
      'fields': <Object?>[],
      'cells': <String, Object?>{},
    };
  }
  final List<_Pair> baselinePairs = _match(fields, baseline.predictions);
  final Map<int, _Pair> baselineByGt = <int, _Pair>{
    for (final _Pair pair in baselinePairs) pair.gtIndex: pair,
  };
  final Map<String, int> cells = <String, int>{
    for (final String cell in _transitionCells) cell: 0,
  };
  final List<Map<String, Object?>> fieldStates = <Map<String, Object?>>[];
  for (final _GtField field in fields) {
    final String before = _fieldState(
      field,
      baseline.predictions,
      baselineByGt,
    );
    final String after = _fieldState(field, predictions, pairByGt);
    cells['$before->$after'] = cells['$before->$after']! + 1;
    fieldStates.add(<String, Object?>{
      'id': field.id,
      'pageIndex': field.pageIndex,
      'before': before,
      'after': after,
    });
  }
  final int unmatched = baseline.predictions.length - baselinePairs.length;
  return <String, Object?>{
    'status': 'RUN',
    'missingInput': null,
    'baselinePredictions': baseline.predictions.length,
    'baselineMatched': baselinePairs.length,
    'unmatched': <String, Object?>{
      'count': unmatched,
      'denominator': baseline.predictions.length,
    },
    'universe': fields.length,
    'fields': fieldStates,
    'cells': cells,
  };
}

// ---------------------------------------------------------------------------
// OCR control: CER (unchanged definition) and WER.
// ---------------------------------------------------------------------------

Map<String, Object?> _ocrMetrics(_GtDocument gt, _RunInput run) {
  if (gt.textLines.isEmpty) {
    return <String, Object?>{
      'status': 'NOT_RUN',
      'missingInput': 'gt.textLines',
      'lines': <String, Object?>{'gt': 0, 'ocr': 0},
      'cer': null,
      'wer': null,
      'pairing': null,
    };
  }
  if (run.ocrControl == null) {
    return <String, Object?>{
      'status': 'NOT_RUN',
      'missingInput': 'run.ocrControl',
      'lines': <String, Object?>{'gt': 0, 'ocr': 0},
      'cer': null,
      'wer': null,
      'pairing': null,
    };
  }
  final int pageIndex = run.ocrControl!.pageIndex;
  final List<_GtLine> gtLines = gt.textLines
      .where((_GtLine line) => line.pageIndex == pageIndex)
      .toList(growable: false);
  if (gtLines.isEmpty) {
    return <String, Object?>{
      'status': 'NOT_RUN',
      'missingInput': 'gt.textLines for ocrControl.pageIndex',
      'lines': <String, Object?>{'gt': 0, 'ocr': run.ocrControl!.lines.length},
      'cer': null,
      'wer': null,
      'pairing': null,
    };
  }
  final List<_OcrLine> ocrLines = run.ocrControl!.lines;
  final int gtCount = gtLines.length;
  final int ocrCount = ocrLines.length;
  final List<int> parent = List<int>.generate(gtCount + ocrCount, (int i) => i);
  for (int oi = 0; oi < ocrCount; oi++) {
    for (int gi = 0; gi < gtCount; gi++) {
      if (_sharesRow(ocrLines[oi].box, gtLines[gi].box) &&
          _sharesColumn(ocrLines[oi].box, gtLines[gi].box)) {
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

  int gtCodepoints = 0;
  int gtWords = 0;
  for (final _GtLine line in gtLines) {
    gtCodepoints += line.text.runes.length;
    gtWords += _words(line.text).length;
  }
  int cerEdits = 0;
  int werEdits = 0;
  for (final MapEntry<int, List<int>> entry in gtComponents.entries) {
    final List<int> matchedOcr = ocrComponents[entry.key] ?? const <int>[];
    final String gtText = entry.value
        .map((int gi) => gtLines[gi].text)
        .join(' ');
    if (matchedOcr.isEmpty) {
      cerEdits += gtText.runes.length;
      werEdits += _words(gtText).length;
      continue;
    }
    final String ocrText = matchedOcr
        .map((int oi) => ocrLines[oi].text)
        .join(' ');
    cerEdits += _align(
      gtText.runes.toList(growable: false),
      ocrText.runes.toList(growable: false),
    ).edits;
    werEdits += _align(_words(gtText), _words(ocrText)).edits;
  }
  for (final MapEntry<int, List<int>> entry in ocrComponents.entries) {
    if (gtComponents.containsKey(entry.key)) {
      continue;
    }
    for (final int oi in entry.value) {
      cerEdits += ocrLines[oi].text.runes.length;
      werEdits += _words(ocrLines[oi].text).length;
    }
  }

  int matchedComponents = 0;
  int splitComponents = 0;
  int mergedComponents = 0;
  int mixedComponents = 0;
  int gapGtLines = 0;
  for (final MapEntry<int, List<int>> entry in gtComponents.entries) {
    final List<int> matchedOcr = ocrComponents[entry.key] ?? const <int>[];
    final int gtInComponent = entry.value.length;
    final int ocrInComponent = matchedOcr.length;
    if (ocrInComponent == 0) {
      gapGtLines += gtInComponent;
    } else if (gtInComponent == 1 && ocrInComponent == 1) {
      matchedComponents++;
    } else if (gtInComponent == 1) {
      splitComponents++;
    } else if (ocrInComponent == 1) {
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

  return <String, Object?>{
    'status': 'RUN',
    'missingInput': null,
    'lines': <String, Object?>{'gt': gtCount, 'ocr': ocrCount},
    'cer': <String, Object?>{
      'value': gtCodepoints == 0 ? 0.0 : cerEdits / math.max(1, gtCodepoints),
      'edits': cerEdits,
      'denominator': math.max(1, gtCodepoints),
    },
    'wer': <String, Object?>{
      'value': gtWords == 0 ? 0.0 : werEdits / math.max(1, gtWords),
      'edits': werEdits,
      'denominator': math.max(1, gtWords),
    },
    'pairing': <String, Object?>{
      'gtLines': gtCount,
      'ocrLines': ocrCount,
      'matched': matchedComponents,
      'split': splitComponents,
      'merged': mergedComponents,
      'mixed': mixedComponents,
      'gapGtLines': gapGtLines,
      'extraOcrLines': extraOcrLines,
    },
  };
}

/// WER tokenization: split the raw line text on Unicode whitespace runs and
/// drop empty tokens. No case folding and no punctuation stripping, so CER
/// and WER describe the same raw OCR output.
List<String> _words(String text) {
  return text
      .trim()
      .split(RegExp(r'\s+', unicode: true))
      .where((String token) => token.isNotEmpty)
      .toList(growable: false);
}

class _Alignment {
  const _Alignment(this.edits);
  final int edits;
}

_Alignment _align(List<Object> a, List<Object> b) {
  final List<List<int>> matrix = List<List<int>>.generate(
    a.length + 1,
    (_) => List<int>.filled(b.length + 1, 0),
  );
  for (int i = 0; i <= a.length; i++) {
    matrix[i][0] = i;
  }
  for (int j = 0; j <= b.length; j++) {
    matrix[0][j] = j;
  }
  for (int i = 1; i <= a.length; i++) {
    for (int j = 1; j <= b.length; j++) {
      final int cost = a[i - 1] == b[j - 1] ? 0 : 1;
      matrix[i][j] = math.min(
        math.min(matrix[i - 1][j] + 1, matrix[i][j - 1] + 1),
        matrix[i - 1][j - 1] + cost,
      );
    }
  }
  return _Alignment(matrix[a.length][b.length]);
}

bool _sharesRow(_Box a, _Box b) {
  final double overlap = math.min(a.y1, b.y1) - math.max(a.y0, b.y0);
  final double minHeight = math.min(a.height, b.height);
  return minHeight > 0 && overlap >= 0.5 * minHeight;
}

bool _sharesColumn(_Box a, _Box b) {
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

// ---------------------------------------------------------------------------
// Row groups and label normalization.
// ---------------------------------------------------------------------------

/// A field's row group is its explicit `rowGroup` when the GT supplies one.
/// Otherwise fields on the same page whose vertical extents overlap by at
/// least half of the shorter height are unioned into one derived group named
/// `auto:p<page>:g<lowest field index>`.
List<String> _rowGroups(List<_GtField> fields) {
  final List<int> parent = List<int>.generate(fields.length, (int i) => i);
  for (int i = 0; i < fields.length; i++) {
    for (int j = i + 1; j < fields.length; j++) {
      if (fields[i].pageIndex != fields[j].pageIndex) {
        continue;
      }
      final double overlap =
          math.min(fields[i].box.y1, fields[j].box.y1) -
          math.max(fields[i].box.y0, fields[j].box.y0);
      final double minHeight = math.min(
        fields[i].box.height,
        fields[j].box.height,
      );
      if (minHeight > 0 && overlap >= 0.5 * minHeight) {
        _union(parent, i, j);
      }
    }
  }
  final Map<int, int> lowest = <int, int>{};
  for (int index = 0; index < fields.length; index++) {
    final int root = _find(parent, index);
    lowest[root] = math.min(lowest[root] ?? index, index);
  }
  return <String>[
    for (int index = 0; index < fields.length; index++)
      fields[index].rowGroup ??
          'auto:p${fields[index].pageIndex}:g${lowest[_find(parent, index)]}',
  ];
}

String _whitespace(String value) {
  return value.replaceAll(RegExp(r'\s+', unicode: true), ' ').trim();
}

String _normalizeLabel(String value) {
  String normalized = _whitespace(value).toLowerCase();
  normalized = normalized
      .replaceAll('ä', 'ae')
      .replaceAll('ö', 'oe')
      .replaceAll('ü', 'ue')
      .replaceAll('ß', 'ss');
  normalized = normalized
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+', unicode: true), ' ')
      .trim();
  return normalized;
}

bool _normalizedEquals(String a, String b) {
  return _normalizeLabel(a) == _normalizeLabel(b);
}

// ---------------------------------------------------------------------------
// Geometry.
// ---------------------------------------------------------------------------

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

// ---------------------------------------------------------------------------
// Models.
// ---------------------------------------------------------------------------

class _Box {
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

  double get width => x1 - x0;
  double get height => y1 - y0;
  double get area => math.max(0, width) * math.max(0, height);
  double get centerX => (x0 + x1) / 2;
  double get centerY => (y0 + y1) / 2;
}

class _Page {
  const _Page({required this.index, required this.width, required this.height});
  final int index;
  final double width;
  final double height;
}

class _GtField {
  _GtField({
    required this.index,
    required this.id,
    required this.pageIndex,
    required this.box,
    required this.type,
    required this.labelRequired,
    required this.label,
    required this.rowGroup,
    required this.verificationState,
    required this.verificationMethod,
  });

  final int index;
  final String id;
  final int pageIndex;
  final _Box box;
  final String type;
  final bool labelRequired;
  final String? label;
  final String? rowGroup;
  final String verificationState;
  final String verificationMethod;
}

class _GtLine {
  const _GtLine({
    required this.pageIndex,
    required this.box,
    required this.text,
  });
  final int pageIndex;
  final _Box box;
  final String text;
}

class _GtDocument {
  _GtDocument({
    required this.suiteId,
    required this.document,
    required this.provenance,
    required this.pages,
    required this.fields,
    required this.textLines,
    required this.adaptedFrom,
  });

  final String suiteId;
  final Map<String, Object?> document;
  final Map<String, Object?> provenance;
  final List<_Page> pages;
  final List<_GtField> fields;
  final List<_GtLine> textLines;
  final String? adaptedFrom;

  Map<String, Object?> describe() {
    int verified = 0;
    int unverified = 0;
    for (final _GtField field in fields) {
      if (field.verificationState == 'verified') {
        verified++;
      } else {
        unverified++;
      }
    }
    return <String, Object?>{
      'schemaVersion': 1,
      'suiteId': suiteId,
      'document': document,
      'provenance': provenance,
      'pageCount': pages.length,
      'fieldCount': fields.length,
      'labelRequiredCount': fields
          .where((_GtField f) => f.labelRequired)
          .length,
      'verification': <String, Object?>{
        'verified': verified,
        'unverified': unverified,
      },
      'adaptedFrom': adaptedFrom,
    };
  }
}

class _Prediction {
  const _Prediction({
    required this.index,
    required this.id,
    required this.pageIndex,
    required this.box,
    required this.type,
    required this.label,
  });

  final int index;
  final String id;
  final int pageIndex;
  final _Box box;
  final String type;
  final String? label;
}

class _OcrLine {
  const _OcrLine({required this.box, required this.text});
  final _Box box;
  final String text;
}

class _OcrControl {
  const _OcrControl({required this.pageIndex, required this.lines});
  final int pageIndex;
  final List<_OcrLine> lines;
}

class _RunInput {
  const _RunInput({required this.predictions, required this.ocrControl});
  final List<_Prediction> predictions;
  final _OcrControl? ocrControl;
}

class _Pair {
  const _Pair({
    required this.gtIndex,
    required this.predIndex,
    required this.iou,
  });
  final int gtIndex;
  final int predIndex;
  final double iou;
}

class _DuplicateMetrics {
  const _DuplicateMetrics({
    required this.gtFieldsWithMultiplePredictions,
    required this.predictionsMatchingMultipleFields,
    required this.gtMultiplicity,
    required this.predictionMultiplicity,
  });

  final int gtFieldsWithMultiplePredictions;
  final int predictionsMatchingMultipleFields;
  final List<Map<String, Object?>> gtMultiplicity;
  final List<Map<String, Object?>> predictionMultiplicity;

  Map<String, Object?> toJson() => <String, Object?>{
    'gtFieldsWithMultiplePredictions': gtFieldsWithMultiplePredictions,
    'predictionsMatchingMultipleFields': predictionsMatchingMultipleFields,
    'gtMultiplicity': gtMultiplicity,
    'predictionMultiplicity': predictionMultiplicity,
  };
}

// ---------------------------------------------------------------------------
// Input readers and validation.
// ---------------------------------------------------------------------------

_GtDocument _readGroundTruth(_Options options) {
  final Object? decoded = _readJson(options.gt);
  final String format = options.gtFormat == 'auto'
      ? (decoded is List ? 'checkbox-gt-v2' : 'field-gt')
      : options.gtFormat;
  if (format == 'checkbox-gt-v2') {
    return _adaptCheckboxGroundTruth(decoded, options);
  }
  if (decoded is! Map) {
    throw _InputError('GT must be a JSON object (field GT v1)');
  }
  return _parseFieldGroundTruth(decoded.cast<String, Object?>());
}

_GtDocument _parseFieldGroundTruth(Map<String, Object?> root) {
  for (final String forbidden in <String>[
    'suggestions',
    'predictions',
    'run',
  ]) {
    if (root.containsKey(forbidden)) {
      throw _InputError(
        'GT must not embed product predictions (key "$forbidden")',
      );
    }
  }
  _rejectUnknownKeys(root, 'GT', _gtRootKeys);
  final int schemaVersion = _int(root['schemaVersion'], 'schemaVersion');
  if (schemaVersion != 1) {
    throw _InputError(
      'unsupported GT schemaVersion $schemaVersion, expected 1',
    );
  }
  final String suiteId = _nonEmptyString(root['suiteId'], 'suiteId');
  final Map<String, Object?> document = _map(root['document'], 'document');
  _rejectUnknownKeys(document, 'document', _gtDocumentKeys);
  final String family = _nonEmptyString(document['family'], 'document.family');
  final String split = _nonEmptyString(document['split'], 'document.split');
  final String sourceSha256 = _sha256(
    document['sourceSha256'],
    'document.sourceSha256',
  );
  final Object? fixture = document['fixtureSha256'];
  final Map<String, Object?> normalizedDocument = <String, Object?>{
    'family': family,
    'split': split,
    'sourceSha256': sourceSha256,
  };
  if (fixture != null) {
    normalizedDocument['fixtureSha256'] = _sha256(
      fixture,
      'document.fixtureSha256',
    );
  }
  if (document['note'] != null) {
    normalizedDocument['note'] = _string(document['note'], 'document.note');
  }
  final Map<String, Object?> provenance = _map(
    root['provenance'],
    'provenance',
  );
  _rejectUnknownKeys(provenance, 'provenance', _gtProvenanceKeys);
  final String kind = _nonEmptyString(provenance['kind'], 'provenance.kind');
  if (!_provenanceKinds.contains(kind)) {
    throw _InputError(
      'provenance.kind "$kind" is not allowed; use manual, vector or synthetic '
      '(product predictions are never ground truth)',
    );
  }
  final Map<String, Object?> normalizedProvenance = <String, Object?>{
    'kind': kind,
  };
  if (provenance['note'] != null) {
    normalizedProvenance['note'] = _string(
      provenance['note'],
      'provenance.note',
    );
  }

  final List<Object?> rawPages = _list(root['pages'], 'pages');
  if (rawPages.isEmpty) {
    throw _InputError('pages must contain at least one page');
  }
  final Map<int, _Page> pages = <int, _Page>{};
  for (int index = 0; index < rawPages.length; index++) {
    final Map<String, Object?> raw = _map(rawPages[index], 'pages[$index]');
    _rejectUnknownKeys(raw, 'pages[$index]', _gtPageKeys);
    final int pageIndex = _int(raw['index'], 'pages[$index].index');
    if (pageIndex < 0) {
      throw _InputError('pages[$index].index must be >= 0');
    }
    if (pages.containsKey(pageIndex)) {
      throw _InputError('duplicate page index $pageIndex');
    }
    pages[pageIndex] = _Page(
      index: pageIndex,
      width: _positiveNumber(raw['width'], 'pages[$index].width'),
      height: _positiveNumber(raw['height'], 'pages[$index].height'),
    );
  }

  final List<Object?> rawTextLines = root['textLines'] == null
      ? const <Object?>[]
      : _list(root['textLines'], 'textLines');
  final List<_GtLine> textLines = <_GtLine>[];
  for (int index = 0; index < rawTextLines.length; index++) {
    final Map<String, Object?> raw = _map(
      rawTextLines[index],
      'textLines[$index]',
    );
    _rejectUnknownKeys(raw, 'textLines[$index]', _gtTextLineKeys);
    final int pageIndex = _int(raw['pageIndex'], 'textLines[$index].pageIndex');
    final _Page? page = pages[pageIndex];
    if (page == null) {
      throw _InputError(
        'textLines[$index].pageIndex $pageIndex has no page declaration',
      );
    }
    textLines.add(
      _GtLine(
        pageIndex: pageIndex,
        box: _readRect(raw['rect'], 'textLines[$index].rect', page),
        text: _nonEmptyString(raw['text'], 'textLines[$index].text'),
      ),
    );
  }

  final List<Object?> rawFields = _list(root['fields'], 'fields');
  final List<_GtField> fields = <_GtField>[];
  final Set<String> ids = <String>{};
  for (int index = 0; index < rawFields.length; index++) {
    final String path = 'fields[$index]';
    final Map<String, Object?> raw = _map(rawFields[index], path);
    _rejectUnknownKeys(raw, path, _gtFieldKeys);
    final String id = _nonEmptyString(raw['id'], '$path.id');
    if (!ids.add(id)) {
      throw _InputError('duplicate field id "$id"');
    }
    final int pageIndex = _int(raw['pageIndex'], '$path.pageIndex');
    final _Page? page = pages[pageIndex];
    if (page == null) {
      throw _InputError('$path.pageIndex $pageIndex has no page declaration');
    }
    final _Box box = _readRect(raw['rect'], '$path.rect', page);
    final String type = _nonEmptyString(raw['type'], '$path.type');
    if (!_gtTypes.contains(type)) {
      throw _InputError('$path.type "$type" is not a known field type');
    }
    final bool labelRequired = _bool(
      raw['labelRequired'],
      '$path.labelRequired',
    );
    String? label;
    if (raw['label'] != null) {
      label = _string(raw['label'], '$path.label');
      if (labelRequired && _whitespace(label).isEmpty) {
        throw _InputError('$path.label is empty but labelRequired is true');
      }
    } else if (labelRequired && !raw.containsKey('label')) {
      // An explicit null is a GT field whose label is required but not proven
      // (corpus GT labelVerification: none). It stays in the recall denominator
      // and can never match; a missing key is still a malformed document.
      throw _InputError(
        '$path.label key is required (use null for an unproven label)',
      );
    }
    if (raw['labelRect'] != null) {
      _readRect(raw['labelRect'], '$path.labelRect', page);
    }
    if (raw['labelSpans'] != null) {
      final List<Object?> spans = _list(raw['labelSpans'], '$path.labelSpans');
      for (int span = 0; span < spans.length; span++) {
        final Map<String, Object?> rawSpan = _map(
          spans[span],
          '$path.labelSpans[$span]',
        );
        _rejectUnknownKeys(
          rawSpan,
          '$path.labelSpans[$span]',
          _gtLabelSpanKeys,
        );
        _nonEmptyString(rawSpan['text'], '$path.labelSpans[$span].text');
        _readRect(rawSpan['rect'], '$path.labelSpans[$span].rect', page);
      }
    }
    String? rowGroup;
    if (raw['rowGroup'] != null) {
      rowGroup = _nonEmptyString(raw['rowGroup'], '$path.rowGroup');
    }
    final Map<String, Object?> verification = _map(
      raw['verification'],
      '$path.verification',
    );
    _rejectUnknownKeys(verification, '$path.verification', _gtVerificationKeys);
    final String state = _nonEmptyString(
      verification['state'],
      '$path.verification.state',
    );
    if (state == 'rejected') {
      throw _InputError(
        '$path.verification.state "rejected" must be removed from the GT file, '
        'not scored',
      );
    }
    if (!_verificationStates.contains(state)) {
      throw _InputError(
        '$path.verification.state "$state" is not verified or unverified',
      );
    }
    final String method = _nonEmptyString(
      verification['method'],
      '$path.verification.method',
    );
    if (!_verificationMethods.contains(method)) {
      throw _InputError(
        '$path.verification.method "$method" is not manual, vector or synthetic',
      );
    }
    fields.add(
      _GtField(
        index: fields.length,
        id: id,
        pageIndex: pageIndex,
        box: box,
        type: type,
        labelRequired: labelRequired,
        label: label,
        rowGroup: rowGroup,
        verificationState: state,
        verificationMethod: method,
      ),
    );
  }

  return _GtDocument(
    suiteId: suiteId,
    document: normalizedDocument,
    provenance: normalizedProvenance,
    pages: pages.values.toList(growable: false),
    fields: fields,
    textLines: textLines,
    adaptedFrom: null,
  );
}

_GtDocument _adaptCheckboxGroundTruth(Object? decoded, _Options options) {
  if (decoded is! List) {
    throw _InputError(
      'checkbox GT v2 must be a JSON array of {page, bbox} entries',
    );
  }
  final List<_Box> boxes = <_Box>[];
  final Map<int, double> maxX = <int, double>{};
  final Map<int, double> maxY = <int, double>{};
  for (int index = 0; index < decoded.length; index++) {
    final String path = 'checkboxGt[$index]';
    final Map<String, Object?> raw = _map(decoded[index], path);
    final int pageNumber = _int(raw['page'], '$path.page');
    if (pageNumber < 1) {
      throw _InputError('$path.page must be >= 1');
    }
    final List<Object?> bbox = _list(raw['bbox'], '$path.bbox');
    if (bbox.length != 4) {
      throw _InputError('$path.bbox must have four numbers');
    }
    final double x0 = _num(bbox[0], '$path.bbox[0]');
    final double y0 = _num(bbox[1], '$path.bbox[1]');
    final double x1 = _num(bbox[2], '$path.bbox[2]');
    final double y1 = _num(bbox[3], '$path.bbox[3]');
    if (!(x1 > x0) || !(y1 > y0)) {
      throw _InputError('$path.bbox has no positive area');
    }
    final int pageIndex = pageNumber - 1;
    maxX[pageIndex] = math.max(maxX[pageIndex] ?? 0, x1);
    maxY[pageIndex] = math.max(maxY[pageIndex] ?? 0, y1);
    boxes.add(_Box(page: pageIndex, x0: x0, y0: y0, x1: x1, y1: y1));
  }
  final String suiteId = options.suite ?? 'checkbox-gt-v2';
  final String family = options.family ?? 'checkbox-gt-v2-adapter';
  final String split = options.split ?? 'external';
  final String sourceSha256;
  if (options.sourceSha256 != null) {
    sourceSha256 = _sha256(options.sourceSha256, '--source-sha256');
  } else {
    final Map<String, Object?> runRoot = _readJsonObject(options.run);
    final Object? fixture = runRoot['fixtureSha256'];
    if (fixture is! String) {
      throw _InputError(
        'checkbox-gt-v2 adapter needs --source-sha256 or a run with '
        'fixtureSha256',
      );
    }
    sourceSha256 = _sha256(fixture, 'run.fixtureSha256');
  }
  final List<_Page> pages = <_Page>[];
  final List<int> pageIndexes = maxX.keys.toList()..sort();
  for (final int pageIndex in pageIndexes) {
    pages.add(
      _Page(
        index: pageIndex,
        width: math.max(1, maxX[pageIndex]!),
        height: math.max(1, maxY[pageIndex]!),
      ),
    );
  }
  final List<_GtField> fields = <_GtField>[];
  for (int index = 0; index < boxes.length; index++) {
    final _Box box = boxes[index];
    fields.add(
      _GtField(
        index: index,
        id: 'cb-${(index + 1).toString().padLeft(4, '0')}',
        pageIndex: box.page,
        box: box,
        type: 'checkbox',
        labelRequired: false,
        label: null,
        rowGroup: null,
        verificationState: 'verified',
        verificationMethod: 'vector',
      ),
    );
  }
  return _GtDocument(
    suiteId: suiteId,
    document: <String, Object?>{
      'family': family,
      'split': split,
      'sourceSha256': sourceSha256,
    },
    provenance: <String, Object?>{
      'kind': 'vector',
      'note':
          'adapted from a checkbox GT v2 array; rectangles are closed vector '
          'squares, no product prediction used; page extents derived from the '
          'bbox maxima because the array carries none',
    },
    pages: pages,
    fields: fields,
    textLines: const <_GtLine>[],
    adaptedFrom: 'checkbox-gt-v2',
  );
}

_RunInput _readRun(String path) {
  final Map<String, Object?> root = _readJsonObject(path);
  Object? rawSuggestions;
  final Object? content = root['content'];
  if (content is Map) {
    rawSuggestions = content['suggestions'];
  }
  rawSuggestions ??= root['suggestions'];
  if (rawSuggestions == null) {
    throw _InputError(
      '$path has neither content.suggestions (Wohngeld run) nor suggestions',
    );
  }
  final List<Object?> raw = _list(rawSuggestions, 'suggestions');
  final List<_Prediction> predictions = <_Prediction>[];
  for (int index = 0; index < raw.length; index++) {
    final String fieldPath = 'suggestions[$index]';
    final Map<String, Object?> entry = _map(raw[index], fieldPath);
    final String id = entry['id'] == null
        ? 'p${(index + 1).toString().padLeft(4, '0')}'
        : _nonEmptyString(entry['id'], '$fieldPath.id');
    final int pageIndex = _int(entry['pageIndex'], '$fieldPath.pageIndex');
    if (pageIndex < 0) {
      throw _InputError('$fieldPath.pageIndex must be >= 0');
    }
    final _Box box = _readPredictionRect(entry['rect'], '$fieldPath.rect');
    final String type = _nonEmptyString(
      entry['proposedType'] ?? entry['type'],
      '$fieldPath.proposedType',
    );
    final Object? rawLabel = entry['labelText'];
    final String? label = rawLabel == null
        ? null
        : _string(rawLabel, '$fieldPath.labelText');
    predictions.add(
      _Prediction(
        index: predictions.length,
        id: id,
        pageIndex: pageIndex,
        box: box,
        type: type,
        label: label,
      ),
    );
  }

  _OcrControl? ocrControl;
  final Object? rawControl = root['ocrControl'];
  if (rawControl != null) {
    final Map<String, Object?> control = _map(rawControl, 'ocrControl');
    final int pageIndex = _int(control['pageIndex'], 'ocrControl.pageIndex');
    final List<Object?> rawLines = _list(control['lines'], 'ocrControl.lines');
    final List<_OcrLine> lines = <_OcrLine>[];
    for (int index = 0; index < rawLines.length; index++) {
      final Map<String, Object?> entry = _map(
        rawLines[index],
        'ocrControl.lines[$index]',
      );
      lines.add(
        _OcrLine(
          box: _readPredictionRect(
            entry['rect'],
            'ocrControl.lines[$index].rect',
          ),
          text: _string(entry['text'], 'ocrControl.lines[$index].text'),
        ),
      );
    }
    ocrControl = _OcrControl(pageIndex: pageIndex, lines: lines);
  }
  return _RunInput(predictions: predictions, ocrControl: ocrControl);
}

_Box _readPredictionRect(Object? value, String path) {
  final Map<String, Object?> rect = _map(value, path);
  final double x = _num(rect['x'], '$path.x');
  final double y = _num(rect['y'], '$path.y');
  final double width = _positiveNumber(rect['width'], '$path.width');
  final double height = _positiveNumber(rect['height'], '$path.height');
  return _Box(page: 0, x0: x, y0: y, x1: x + width, y1: y + height);
}

_Box _readRect(Object? value, String path, _Page page) {
  final Map<String, Object?> rect = _map(value, path);
  _rejectUnknownKeys(rect, path, _gtRectKeys);
  final double x = _num(rect['x'], '$path.x');
  final double y = _num(rect['y'], '$path.y');
  final double width = _positiveNumber(rect['width'], '$path.width');
  final double height = _positiveNumber(rect['height'], '$path.height');
  if (x < 0 || y < 0) {
    throw _InputError('$path starts outside the page');
  }
  if (x + width > page.width + 0.5 || y + height > page.height + 0.5) {
    throw _InputError(
      '$path ends outside page ${page.index} '
      '(${page.width} x ${page.height} points)',
    );
  }
  return _Box(page: page.index, x0: x, y0: y, x1: x + width, y1: y + height);
}

// ---------------------------------------------------------------------------
// Small JSON helpers.
// ---------------------------------------------------------------------------

Object? _readJson(String path) {
  final String text;
  try {
    text = File(path).readAsStringSync();
  } on FileSystemException catch (error) {
    throw _InputError('cannot read $path: ${error.message}');
  }
  try {
    return jsonDecode(text);
  } on FormatException catch (error) {
    throw _InputError('$path is not valid JSON: ${error.message}');
  }
}

Map<String, Object?> _readJsonObject(String path) {
  final Object? decoded = _readJson(path);
  if (decoded is! Map) {
    throw _InputError('$path must contain a JSON object');
  }
  return decoded.cast<String, Object?>();
}

/// Rejects any key that the closed field GT v1 schema does not declare.
void _rejectUnknownKeys(
  Map<String, Object?> map,
  String path,
  Set<String> allowed,
) {
  for (final String key in map.keys) {
    if (!allowed.contains(key)) {
      throw _InputError(
        '$path contains unknown key "$key"; field GT v1 is closed and must not '
        'carry product predictions or other undeclared keys',
      );
    }
  }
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

String _nonEmptyString(Object? value, String name) {
  final String text = _string(value, name);
  if (text.trim().isEmpty) {
    throw _InputError('$name must not be empty');
  }
  return text;
}

String _sha256(Object? value, String name) {
  final String text = _string(value, name);
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(text)) {
    throw _InputError('$name must be 64 lowercase hex characters');
  }
  return text;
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

double _positiveNumber(Object? value, String name) {
  final double number = _num(value, name);
  if (!(number > 0)) {
    throw _InputError('$name must be positive');
  }
  return number;
}

bool _bool(Object? value, String name) {
  if (value is bool) {
    return value;
  }
  throw _InputError('$name is not a boolean');
}

// ---------------------------------------------------------------------------
// CLI.
// ---------------------------------------------------------------------------

class _Options {
  const _Options({
    required this.run,
    required this.gt,
    required this.baseline,
    required this.output,
    required this.gtFormat,
    required this.suite,
    required this.family,
    required this.split,
    required this.sourceSha256,
    required this.help,
  });

  final String run;
  final String gt;
  final String? baseline;
  final String output;
  final String gtFormat;
  final String? suite;
  final String? family;
  final String? split;
  final String? sourceSha256;
  final bool help;

  static _Options parse(List<String> arguments) {
    String? run;
    String? gt;
    String? baseline;
    String? output;
    String gtFormat = 'auto';
    String? suite;
    String? family;
    String? split;
    String? sourceSha256;
    bool help = false;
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
        case '--gt':
          gt = next();
        case '--baseline':
          baseline = next();
        case '--output':
          output = next();
        case '--gt-format':
          gtFormat = next();
        case '--suite':
          suite = next();
        case '--family':
          family = next();
        case '--split':
          split = next();
        case '--source-sha256':
          sourceSha256 = next();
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
        gt: '',
        baseline: null,
        output: '',
        gtFormat: 'auto',
        suite: null,
        family: null,
        split: null,
        sourceSha256: null,
        help: true,
      );
    }
    if (run == null || gt == null || output == null) {
      throw const _UsageError('--run, --gt and --output are required');
    }
    if (!<String>{'auto', 'field-gt', 'checkbox-gt-v2'}.contains(gtFormat)) {
      throw _UsageError('--gt-format must be auto, field-gt or checkbox-gt-v2');
    }
    return _Options(
      run: run,
      gt: gt,
      baseline: baseline,
      output: output,
      gtFormat: gtFormat,
      suite: suite,
      family: family,
      split: split,
      sourceSha256: sourceSha256,
      help: false,
    );
  }
}

class _UsageError implements Exception {
  const _UsageError(this.message);
  final String message;
}

class _InputError implements Exception {
  const _InputError(this.message);
  final String message;
}

const String _usage = '''
Usage: dart run tools/metrics/field_metrics.dart \\
  --run <run.json> --gt <field-gt.json> --output <metrics.json> \\
  [--baseline <baseline-run.json>] [--gt-format auto|field-gt|checkbox-gt-v2] \\
  [--suite <id> --family <name> --split <name> --source-sha256 <hex>]

The run input accepts the Wohngeld run schema (content.suggestions plus
ocrControl) and a flat {suggestions, ocrControl} document. The GT input is the
versioned field GT v1 schema; --gt-format checkbox-gt-v2 adapts the vector
checkbox array (page plus bbox) to detection-only GT.

Exit codes: 0 metrics written, 2 usage or unreadable/invalid input.
''';
