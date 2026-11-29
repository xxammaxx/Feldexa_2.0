// T389F A/B measurement harness (issue #389): production path vs colour path
// on identical rendered documents.
//
// What it measures
// ----------------
// One Poppler rendering per page (`pdftoppm -r 200`, binary PPM) is the single
// source. The harness derives both rasters from it once:
//
//  * `gray` = the documented Rec.601 luma used by the existing production
//    stage ([abGrayFromRgb]); for a grayscale page it is exactly the channel,
//    so the `sf-001` production run reproduces the committed `-gray` raster;
//  * `rgba` = the opaque page rendering PASS A/B consume.
//
// It then runs `runRasterPageStage` twice per page with the same committed OCR
// observations (`*.expected-ocr.json`, injected; this is a measurement
// stand-in for real ML Kit) and the same page geometry:
//
//  * production: no colour request (byte-identical existing path);
//  * colour: `ColorPathStageRequest` with
//    `ColorFieldTypingConfig.enabled` (the non-default switch).
//
// Both suggestion lists are scored with the frozen strict rule of the T389
// baseline (`tools/evaluation/t389_ab_core.dart`): one-to-one greedy
// assignment of (field, suggestion) pairs by IoU >= 0.5 (IoU desc, id
// tie-break), each field and suggestion used at most once; strict iff the
// assigned suggestion's type equals the declared type; every unassigned
// suggestion is a strict FP. The report also
// carries the best case, label accuracy, position IoU, duplicates, runtime p50
// and the running process peak RSS.
//
// Output is content-free: counts, catalogue field ids, per-field booleans and
// hashes of the suggestion lists; no OCR text, no label text, no pixels, no
// user data.
//
// Determinism. The rendering is fixed by the committed PDF; the harness adds
// no clock/random/locale input. Only the runtime samples vary. Run it from the
// repository root so the package resolution and the committed fixture paths
// resolve:
//
//   dart run tools/evaluation/t389_ab_measurement.dart \
//     --catalog apps/feldexa_app/assets/fixtures/catalog.json \
//     --ocr sf-001=apps/feldexa_app/assets/fixtures/sf-001.expected-ocr.json \
//     --ocr sf-006=apps/feldexa_app/assets/fixtures/sf-006.expected-ocr.json \
//     --page sf-001=<dir>/sf-001-1.ppm \
//     --page sf-001=<dir>/sf-001-2.ppm \
//     --page sf-006=<dir>/sf-006-1.ppm \
//     --page sf-006=<dir>/sf-006-2.ppm \
//     --repeat 5 \
//     --out specs/001-scanned-form-workflow/reports/artifacts/\
// 2026-11-29-t389-pass-f/t389-ab.json
//
// `--path both` (default) re-executes this file once per path in its own
// process so the reported peak RSS belongs to that path's run; the parent
// merges the two child reports. `--no-isolate-rss` runs both in one process for
// tests and records the shared process peak instead.
// ignore_for_file: avoid_print, depend_on_referenced_packages, implementation_imports

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:feldexa_application/src/recognition/color_path.dart';
import 'package:feldexa_application/src/recognition/raster_page_stage.dart';
import 'package:feldexa_recognition/src/color_field_typing.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart';
import 'package:feldexa_recognition/src/type_inference.dart'
    show LabelObservation;

import 't389_ab_core.dart';

const String _toolName = 'tools/evaluation/t389_ab_measurement.dart';
const String _evidenceClass =
    'NONE (host: one Poppler 200 DPI rendering per page, productive stage and '
    'colour composition, committed fixture OCR injected as a measurement '
    'stand-in for ML Kit)';

const int _exitOk = 0;
const int _exitInvalid = 1;
const int _exitUsage = 2;

void main(List<String> args) {
  final _Options? options = _Options.parse(args);
  if (options == null) {
    stderr.writeln(
      'usage: dart run tools/evaluation/t389_ab_measurement.dart '
      '--catalog <catalog.json> --ocr <id>=<path> ... '
      '--page <id>=<path.ppm> ... [--fixture <id> ...] [--repeat <n>] '
      '[--path both|production|color] [--no-isolate-rss] --out <path>',
    );
    exitCode = _exitUsage;
    return;
  }

  try {
    final Map<String, Object?> report;
    if (options.path == 'both' && options.isolateRss) {
      report = _measureBothIsolated(options);
    } else {
      report = _measureInProcess(options);
    }
    if (options.path == 'both') {
      _assertMonochromeFallback(report);
    }
    final String encoded = const JsonEncoder.withIndent('  ').convert(report);
    File(options.outPath).writeAsStringSync('$encoded\n');
    stdout.writeln(
      'tool: $_toolName, pages: ${_pageCount(report)}, out: ${options.outPath}',
    );
    exitCode = _exitOk;
  } on Object catch (error, stack) {
    stderr.writeln('measurement failed: $error\n$stack');
    exitCode = _exitInvalid;
  }
}

Map<String, Object?> _measureInProcess(_Options options) {
  final Map<String, Object?> catalog = _jsonObject(options.catalogPath);
  final Map<String, Object?> structure = _structure(options);
  final List<Map<String, Object?>> fixtures = <Map<String, Object?>>[];
  for (final String fixtureId in options.fixtureIds(catalog)) {
    fixtures.add(_measureFixture(options, catalog, fixtureId));
  }
  return _report(
    options: options,
    structure: structure,
    fixtures: fixtures,
    process: _processJson(isolated: options.isolateRss),
  );
}

Map<String, Object?> _measureBothIsolated(_Options options) {
  final Map<String, Object?> structure = _structure(options);
  final Directory temp = Directory.systemTemp.createTempSync('t389f-ab-');
  try {
    final Map<String, Map<String, Object?>> perPath =
        <String, Map<String, Object?>>{};
    for (final String path in <String>['production', 'color']) {
      final String childOut = '${temp.path}/$path.json';
      final List<String> childArgs = <String>[
        'run',
        File(Platform.script.toFilePath()).absolute.path,
        ...options.childArgs(path: path, outPath: childOut),
      ];
      final ProcessResult result = Process.runSync(
        Platform.resolvedExecutable,
        childArgs,
        workingDirectory: Directory.current.path,
      );
      if (result.exitCode != 0) {
        stderr.writeln(result.stdout);
        stderr.writeln(result.stderr);
        throw StateError('the $path child measurement failed');
      }
      perPath[path] = _jsonObject(childOut);
    }

    final Map<String, Object?> production = perPath['production']!;
    final Map<String, Object?> color = perPath['color']!;
    final List<Map<String, Object?>> fixtures = <Map<String, Object?>>[];
    final List<Object?> productionFixtures =
        production['fixtures']! as List<Object?>;
    final List<Object?> colorFixtures = color['fixtures']! as List<Object?>;
    for (int i = 0; i < productionFixtures.length; i += 1) {
      final Map<String, Object?> a =
          (productionFixtures[i]! as Map<Object?, Object?>)
              .cast<String, Object?>();
      final Map<String, Object?> b =
          (colorFixtures[i]! as Map<Object?, Object?>).cast<String, Object?>();
      final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
      final List<Object?> aPages = a['pages']! as List<Object?>;
      final List<Object?> bPages = b['pages']! as List<Object?>;
      for (int p = 0; p < aPages.length; p += 1) {
        final Map<String, Object?> pageA = (aPages[p] as Map<Object?, Object?>)
            .cast<String, Object?>();
        final Map<String, Object?> pageB = (bPages[p] as Map<Object?, Object?>)
            .cast<String, Object?>();
        final Map<String, Object?> merged = Map<String, Object?>.of(pageA);
        merged['paths'] = <String, Object?>{
          'production': (pageA['paths']! as Map<Object?, Object?>)
              .cast<String, Object?>()['production'],
          'color': (pageB['paths']! as Map<Object?, Object?>)
              .cast<String, Object?>()['color'],
        };
        final Map<String, Object?> prodPath =
            (merged['paths']! as Map<String, Object?>)['production']!
                as Map<String, Object?>;
        final Map<String, Object?> colorPath =
            (merged['paths']! as Map<String, Object?>)['color']!
                as Map<String, Object?>;
        merged['identicalOutput'] =
            prodPath['suggestionsSha256'] == colorPath['suggestionsSha256'] &&
            prodPath['suggestions'] == colorPath['suggestions'];
        merged['fallbackConfirmed'] =
            colorPath['applied'] == false && merged['identicalOutput'] == true;
        pages.add(merged);
      }
      fixtures.add(<String, Object?>{
        'id': a['id'],
        'pages': pages,
        'totals': _fixtureTotals(pages),
      });
    }

    return _report(
      options: options,
      structure: structure,
      fixtures: fixtures,
      process: <String, Object?>{
        'isolated': true,
        'production': (production['process']! as Map<Object?, Object?>)
            .cast<String, Object?>(),
        'color': (color['process']! as Map<Object?, Object?>)
            .cast<String, Object?>(),
      },
    );
  } finally {
    temp.deleteSync(recursive: true);
  }
}

Map<String, Object?> _measureFixture(
  _Options options,
  Map<String, Object?> catalog,
  String fixtureId,
) {
  final Map<String, Object?> fixture = _catalogFixture(catalog, fixtureId);
  final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
  final List<String> pagePaths = options.pages[fixtureId] ?? const <String>[];
  final List<Map<String, Object?>> declaredPages = <Map<String, Object?>>[
    for (final Object? page in fixture['pages']! as List<Object?>)
      (page! as Map<Object?, Object?>).cast<String, Object?>(),
  ];
  if (pagePaths.isEmpty || pagePaths.length != declaredPages.length) {
    throw StateError(
      '$fixtureId needs ${declaredPages.length} --page entries, '
      'got ${pagePaths.length}',
    );
  }
  final Map<String, Object?> ocr = _jsonObject(options.ocr[fixtureId]!);
  for (int pageIndex = 0; pageIndex < pagePaths.length; pageIndex += 1) {
    final Map<String, Object?> declaredPage = declaredPages[pageIndex];
    final double pageWidthPt = (declaredPage['widthPt']! as num).toDouble();
    final double pageHeightPt = (declaredPage['heightPt']! as num).toDouble();
    final Uint8List ppmBytes = File(pagePaths[pageIndex]).readAsBytesSync();
    final AbPpm ppm = AbPpm.decode(ppmBytes, pagePaths[pageIndex]);
    final Uint8List gray = abGrayFromRgb(ppm);
    final Uint8List rgba = abRgbaFromRgb(ppm);
    final List<LabelObservation> labels = _labelsForPage(ocr, pageIndex);
    final List<AbField> fields = AbField.fromCatalog(
      fixture,
      pageIndex: pageIndex,
    );

    final Map<String, Object?> production = options.path == 'color'
        ? <String, Object?>{}
        : _runPath(
            options: options,
            path: 'production',
            pageIndex: pageIndex,
            gray: gray,
            width: ppm.width,
            height: ppm.height,
            pageWidthPt: pageWidthPt,
            pageHeightPt: pageHeightPt,
            labels: labels,
            rgba: null,
            fields: fields,
          );
    final Map<String, Object?> color = options.path == 'production'
        ? <String, Object?>{}
        : _runPath(
            options: options,
            path: 'color',
            pageIndex: pageIndex,
            gray: gray,
            width: ppm.width,
            height: ppm.height,
            pageWidthPt: pageWidthPt,
            pageHeightPt: pageHeightPt,
            labels: labels,
            rgba: rgba,
            fields: fields,
          );

    final Map<String, Object?>? productionEntry = _entry(
      production,
      'production',
    );
    final Map<String, Object?>? colorEntry = _entry(color, 'color');
    final bool identical =
        productionEntry != null &&
        colorEntry != null &&
        productionEntry['suggestionsSha256'] != null &&
        productionEntry['suggestionsSha256'] ==
            colorEntry['suggestionsSha256'] &&
        productionEntry['suggestions'] == colorEntry['suggestions'];
    pages.add(<String, Object?>{
      'pageIndex': pageIndex,
      'raster': <String, Object?>{
        'width': ppm.width,
        'height': ppm.height,
        'ppmSha256': _sha256(ppmBytes),
        'graySha256': _sha256(gray),
      },
      'paths': <String, Object?>{...production, ...color},
      'identicalOutput': identical,
      'fallbackConfirmed':
          colorEntry != null && colorEntry['applied'] == false && identical,
    });
  }
  return <String, Object?>{
    'id': fixtureId,
    'pages': pages,
    'totals': _fixtureTotals(pages),
  };
}

Map<String, Object?> _runPath({
  required _Options options,
  required String path,
  required int pageIndex,
  required Uint8List gray,
  required int width,
  required int height,
  required double pageWidthPt,
  required double pageHeightPt,
  required List<LabelObservation> labels,
  required Uint8List? rgba,
  required List<AbField> fields,
}) {
  final List<double> samples = <double>[];
  RasterPageStageOutcome? last;
  for (int run = 0; run < options.repeat; run += 1) {
    // Fresh buffers per run (the task takes ownership); copied before the
    // stopwatch so the sample is stage time, not harness copying.
    final Uint8List pixels = Uint8List.fromList(gray);
    final Uint8List? rgbaCopy = rgba == null ? null : Uint8List.fromList(rgba);
    final RasterPageStageTask task = RasterPageStageTask(
      pageIndex: pageIndex,
      pixels: pixels,
      width: width,
      height: height,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      labels: labels,
      ocrUsed: true,
      colorPath: path == 'color'
          ? ColorPathStageRequest(
              rgba: rgbaCopy!,
              widthPx: width,
              heightPx: height,
              typingConfig: ColorFieldTypingConfig.enabled,
            )
          : null,
    );
    final Stopwatch watch = Stopwatch()..start();
    final RasterPageStageOutcome outcome = runRasterPageStage(task);
    watch.stop();
    samples.add(watch.elapsedMicroseconds / 1000);
    last = outcome;
  }
  final RasterPageStageOutcome outcome = last!;
  if (outcome.isFailed) {
    throw StateError(
      'page $pageIndex failed the $path stage: ${outcome.failureCategory}',
    );
  }
  final AbScore score = abScorePage(
    suggestions: outcome.suggestions,
    fields: fields,
  );
  final Map<String, Object?> entry = <String, Object?>{
    'suggestions': outcome.suggestions.length,
    'suggestionsSha256': _sha256(
      Uint8List.fromList(
        utf8.encode(abCanonicalSuggestions(outcome.suggestions)),
      ),
    ),
    'runtimeP50Ms': _round(_median(samples)),
    'runtimeSamplesMs': <double>[
      for (final double sample in samples) _round(sample),
    ],
    'score': score.toJson(),
  };
  if (path == 'color') {
    final ColorPathStageReport? report = outcome.colorPath;
    entry['plan'] = report?.plan ?? const <String, Object?>{};
    entry['applied'] = report?.applied ?? false;
    entry['fault'] = report?.fault.name ?? 'none';
    entry['colorSuggestions'] = report?.colorSuggestionCount ?? 0;
    entry['replacedExisting'] = report?.replacedExistingCount ?? 0;
  }
  return <String, Object?>{path: entry};
}

Map<String, Object?>? _entry(Map<String, Object?> pathResult, String path) =>
    (pathResult[path] as Map<Object?, Object?>?)?.cast<String, Object?>();

Map<String, Object?> _fixtureTotals(List<Map<String, Object?>> pages) {
  return <String, Object?>{
    for (final String path in <String>['production', 'color'])
      if (_hasPath(pages, path)) path: _totalsForPath(pages, path),
  };
}

bool _hasPath(List<Map<String, Object?>> pages, String path) =>
    pages.any((Map<String, Object?> page) {
      final Map<String, Object?> paths =
          (page['paths']! as Map<Object?, Object?>).cast<String, Object?>();
      return paths[path] != null;
    });

Map<String, Object?> _totalsForPath(
  List<Map<String, Object?>> pages,
  String path,
) {
  final Map<String, int> counts = <String, int>{
    'suggestions': 0,
    'tp': 0,
    'fn': 0,
    'fp': 0,
    'bestCase': 0,
    'labelCorrect': 0,
    'matchedFields': 0,
    'duplicates': 0,
  };
  double iouStrict = 0;
  double iouMatched = 0;
  final List<double> timings = <double>[];
  for (final Map<String, Object?> page in pages) {
    final Map<String, Object?> paths = (page['paths']! as Map<Object?, Object?>)
        .cast<String, Object?>();
    final Map<String, Object?>? entry = (paths[path] as Map<Object?, Object?>?)
        ?.cast<String, Object?>();
    if (entry == null) {
      continue;
    }
    timings.add((entry['runtimeP50Ms']! as num).toDouble());
    final Map<String, Object?> score =
        (entry['score']! as Map<Object?, Object?>).cast<String, Object?>();
    final Map<String, Object?> strict =
        (score['strict']! as Map<Object?, Object?>).cast<String, Object?>();
    final Map<String, Object?> label =
        (score['label']! as Map<Object?, Object?>).cast<String, Object?>();
    final Map<String, Object?> position =
        (score['position']! as Map<Object?, Object?>).cast<String, Object?>();
    counts['suggestions'] =
        counts['suggestions']! + (score['suggestions']! as int);
    counts['tp'] = counts['tp']! + (strict['tp']! as int);
    counts['fn'] = counts['fn']! + (strict['fn']! as int);
    counts['fp'] = counts['fp']! + (strict['fp']! as int);
    counts['bestCase'] = counts['bestCase']! + (strict['bestCase']! as int);
    counts['labelCorrect'] =
        counts['labelCorrect']! + (label['correct']! as int);
    counts['matchedFields'] =
        counts['matchedFields']! + (position['matchedFields']! as int);
    counts['duplicates'] =
        counts['duplicates']! + (score['duplicates']! as int);
    iouStrict +=
        (position['meanIouStrict']! as num).toDouble() * (strict['tp']! as int);
    iouMatched +=
        (position['meanIouMatched']! as num).toDouble() *
        (position['matchedFields']! as int);
  }
  final int tp = counts['tp']!;
  final int fp = counts['fp']!;
  final int fn = counts['fn']!;
  final double precision = (tp + fp) == 0 ? 0 : tp / (tp + fp);
  final double recall = (tp + fn) == 0 ? 0 : tp / (tp + fn);
  return <String, Object?>{
    ...counts,
    'precision': _round(precision),
    'recall': _round(recall),
    'f1': _round(
      (precision + recall) == 0
          ? 0
          : 2 * precision * recall / (precision + recall),
    ),
    'labelAccuracy': _round(tp == 0 ? 0 : counts['labelCorrect']! / tp),
    'meanIouStrict': _round(tp == 0 ? 0 : iouStrict / tp),
    'meanIouMatched': _round(
      counts['matchedFields'] == 0 ? 0 : iouMatched / counts['matchedFields']!,
    ),
    'runtimeP50Ms': _round(_median(timings)),
  };
}

Map<String, Object?> _report({
  required _Options options,
  required Map<String, Object?> structure,
  required List<Map<String, Object?>> fixtures,
  required Map<String, Object?> process,
}) {
  return <String, Object?>{
    'tool': _toolName,
    'issue': 389,
    'task': 'T389F',
    'evidenceClass': _evidenceClass,
    'mode': options.path,
    'repeat': options.repeat,
    'dpi': options.dpi,
    'rule': <String, Object?>{
      'strictIou': abStrictIou,
      'bestPerField': 'one-to-one greedy by IoU desc at or above strictIou (field id, then suggestion id tie-break); each field and suggestion at most once',
      'strictType': 'chosen suggestion proposedType == declared type',
      'strictFp':
          'every suggestion not assigned to a field in the one-to-one matching',
      'bestCase': 'any suggestion at IoU >= strictIou with the declared type',
    },
    'inputs': structure,
    'process': process,
    'fixtures': fixtures,
  };
}

Map<String, Object?> _structure(_Options options) {
  final Map<String, Object?> inputs = <String, Object?>{
    'catalogSha256': _sha256(File(options.catalogPath).readAsBytesSync()),
    'ocrSha256': <String, Object?>{
      for (final MapEntry<String, String> entry in options.ocr.entries)
        entry.key: _sha256(File(entry.value).readAsBytesSync()),
    },
    'pages': <String, Object?>{
      for (final MapEntry<String, List<String>> entry in options.pages.entries)
        entry.key: <Map<String, Object?>>[
          for (final String path in entry.value)
            <String, Object?>{'sha256': _sha256(File(path).readAsBytesSync())},
        ],
    },
  };
  return inputs;
}

Map<String, Object?> _catalogFixture(
  Map<String, Object?> catalog,
  String fixtureId,
) {
  for (final Object? raw in catalog['fixtures']! as List<Object?>) {
    final Map<String, Object?> fixture = (raw! as Map<Object?, Object?>)
        .cast<String, Object?>();
    if (fixture['id'] == fixtureId) {
      return fixture;
    }
  }
  throw StateError('$fixtureId is not in the catalogue');
}

Map<String, Object?> _jsonObject(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

/// Expands expected-OCR blocks exactly like the committed T335 tool: one
/// observation per line, or the block when it has no lines.
List<LabelObservation> _labelsForPage(Map<String, Object?> ocr, int pageIndex) {
  final List<LabelObservation> labels = <LabelObservation>[];
  for (final Object? pageRaw in ocr['pages']! as List<Object?>) {
    final Map<String, Object?> page = (pageRaw! as Map<Object?, Object?>)
        .cast<String, Object?>();
    if (page['pageIndex'] != pageIndex) {
      continue;
    }
    for (final Object? blockRaw in page['blocks']! as List<Object?>) {
      final Map<String, Object?> block = (blockRaw! as Map<Object?, Object?>)
          .cast<String, Object?>();
      final List<Object?> lines = block['lines']! as List<Object?>;
      if (lines.isEmpty) {
        labels.add(_label(block, block));
        continue;
      }
      for (final Object? lineRaw in lines) {
        final Map<String, Object?> line = (lineRaw! as Map<Object?, Object?>)
            .cast<String, Object?>();
        labels.add(_label(line, line));
      }
    }
  }
  return labels;
}

LabelObservation _label(
  Map<String, Object?> source,
  Map<String, Object?> rectSource,
) {
  final Map<String, Object?> rect =
      (rectSource['rect']! as Map<Object?, Object?>).cast<String, Object?>();
  return LabelObservation(
    text: source['text']! as String,
    rect: DisplayRect(
      x: (rect['x']! as num).toDouble(),
      y: (rect['y']! as num).toDouble(),
      width: (rect['width']! as num).toDouble(),
      height: (rect['height']! as num).toDouble(),
    ),
    ocrConfidence: (source['confidence'] as num?)?.toDouble() ?? 0.97,
  );
}

/// The process numbers of one measurement run.
///
/// [isolated] is true when the path was measured in a process dedicated to it
/// (the default `--path both` parent runs one child per path); `false` only in
/// the shared-process `--no-isolate-rss` mode, where the peak belongs to both
/// paths.
Map<String, Object?> _processJson({required bool isolated}) =>
    <String, Object?>{
      'isolated': isolated,
      'currentRssBytes': ProcessInfo.currentRss,
      'maxRssBytes': ProcessInfo.maxRss,
    };

double _median(List<double> values) {
  if (values.isEmpty) {
    return 0;
  }
  final List<double> sorted = List<double>.of(values)..sort();
  return sorted[(sorted.length - 1) ~/ 2];
}

String _sha256(Uint8List bytes) => crypto.sha256.convert(bytes).toString();

double _round(double value) => double.parse(value.toStringAsFixed(3));

/// Fails closed when a page the colour gate called monochrome did not fall
/// back to a byte-identical production suggestion list.
void _assertMonochromeFallback(Map<String, Object?> report) {
  for (final Object? fixtureRaw in report['fixtures']! as List<Object?>) {
    final Map<String, Object?> fixture = (fixtureRaw! as Map<Object?, Object?>)
        .cast<String, Object?>();
    for (final Object? pageRaw in fixture['pages']! as List<Object?>) {
      final Map<String, Object?> page = (pageRaw! as Map<Object?, Object?>)
          .cast<String, Object?>();
      final Map<String, Object?> paths =
          (page['paths']! as Map<Object?, Object?>).cast<String, Object?>();
      final Map<String, Object?>? color =
          (paths['color'] as Map<Object?, Object?>?)?.cast<String, Object?>();
      if (color == null) {
        continue;
      }
      final Map<String, Object?> plan =
          (color['plan']! as Map<Object?, Object?>).cast<String, Object?>();
      if (plan['reason'] == 'monochrome' && page['fallbackConfirmed'] != true) {
        throw StateError(
          'monochrome page ${fixture['id']} page ${page['pageIndex']} did '
          'not fall back to an identical production list',
        );
      }
    }
  }
}

int _pageCount(Map<String, Object?> report) {
  int count = 0;
  for (final Object? fixtureRaw in report['fixtures']! as List<Object?>) {
    final Map<String, Object?> fixture = (fixtureRaw! as Map<Object?, Object?>)
        .cast<String, Object?>();
    count += (fixture['pages']! as List<Object?>).length;
  }
  return count;
}

final class _Options {
  const _Options({
    required this.catalogPath,
    required this.ocr,
    required this.pages,
    required this.fixtures,
    required this.outPath,
    required this.repeat,
    required this.path,
    required this.isolateRss,
    required this.dpi,
  });

  final String catalogPath;
  final Map<String, String> ocr;
  final Map<String, List<String>> pages;
  final List<String> fixtures;
  final String outPath;
  final int repeat;
  final String path;
  final bool isolateRss;
  final int dpi;

  List<String> fixtureIds(Map<String, Object?> catalog) {
    if (fixtures.isNotEmpty) {
      return fixtures;
    }
    final List<String> ids = <String>[];
    for (final Object? raw in catalog['fixtures']! as List<Object?>) {
      final Map<String, Object?> fixture = (raw! as Map<Object?, Object?>)
          .cast<String, Object?>();
      final String id = fixture['id']! as String;
      if (pages.containsKey(id) && ocr.containsKey(id)) {
        ids.add(id);
      }
    }
    return ids;
  }

  List<String> childArgs({required String path, required String outPath}) {
    return <String>[
      '--catalog',
      catalogPath,
      for (final MapEntry<String, String> entry in ocr.entries) ...<String>[
        '--ocr',
        '${entry.key}=${entry.value}',
      ],
      for (final MapEntry<String, List<String>> entry in pages.entries)
        for (final String page in entry.value) ...<String>[
          '--page',
          '${entry.key}=$page',
        ],
      for (final String fixture in fixtures) ...<String>['--fixture', fixture],
      '--repeat',
      '$repeat',
      '--path',
      path,
      '--dpi',
      '$dpi',
      '--out',
      outPath,
    ];
  }

  static _Options? parse(List<String> args) {
    String? catalog;
    String? out;
    int repeat = 5;
    String path = 'both';
    bool isolateRss = true;
    int dpi = 200;
    final Map<String, String> ocr = <String, String>{};
    final Map<String, List<String>> pages = <String, List<String>>{};
    final List<String> fixtures = <String>[];
    for (int index = 0; index < args.length; index += 1) {
      final String arg = args[index];
      String? next() => index + 1 < args.length ? args[++index] : null;
      switch (arg) {
        case '--catalog':
          catalog = next();
        case '--out':
          out = next();
        case '--ocr':
          final String? value = next();
          if (value == null || !value.contains('=')) {
            return null;
          }
          final int split = value.indexOf('=');
          ocr[value.substring(0, split)] = value.substring(split + 1);
        case '--page':
          final String? value = next();
          if (value == null || !value.contains('=')) {
            return null;
          }
          final int split = value.indexOf('=');
          pages
              .putIfAbsent(value.substring(0, split), () => <String>[])
              .add(value.substring(split + 1));
        case '--fixture':
          final String? value = next();
          if (value == null) {
            return null;
          }
          fixtures.add(value);
        case '--repeat':
          final String? value = next();
          if (value == null) {
            return null;
          }
          repeat = int.parse(value);
        case '--dpi':
          final String? value = next();
          if (value == null) {
            return null;
          }
          dpi = int.parse(value);
        case '--path':
          final String? value = next();
          if (value == null ||
              !<String>['both', 'production', 'color'].contains(value)) {
            return null;
          }
          path = value;
        case '--no-isolate-rss':
          isolateRss = false;
        default:
          return null;
      }
    }
    if (catalog == null || out == null || ocr.isEmpty || pages.isEmpty) {
      return null;
    }
    if (repeat < 1) {
      return null;
    }
    return _Options(
      catalogPath: catalog,
      ocr: Map<String, String>.unmodifiable(ocr),
      pages: Map<String, List<String>>.unmodifiable(<String, List<String>>{
        for (final MapEntry<String, List<String>> entry in pages.entries)
          entry.key: List<String>.unmodifiable(entry.value),
      }),
      fixtures: List<String>.unmodifiable(fixtures),
      outPath: out,
      repeat: repeat,
      path: path,
      isolateRss: isolateRss,
      dpi: dpi,
    );
  }
}
