// Shared deterministic caption-block grouping.
//
// This file is a part of `field_typing.dart`. The block builder was private to
// `FieldTyping`; it now has one shared entry point so the post-OCR recall stage
// and label typing group OCR lines with exactly the same rules. The grouping
// rules, tolerances and tie-breaks are unchanged. A regression test pins them.
part of 'field_typing.dart';

/// One printed caption block: its lines, joined display text and union box.
///
/// The recall stage consumes this read-only view; label typing keeps using the
/// library-private [_CaptionBlock] produced by the same builder.
final class CaptionBlock {
  /// Creates a block view.
  const CaptionBlock({
    required this.lineIndices,
    required this.text,
    required this.rect,
    required this.anchorIndex,
    required this.wrapped,
    required this.lineRects,
  });

  /// Observation indices in reading order (top to bottom).
  final List<int> lineIndices;

  /// Display text of the block; hyphenated breaks are re-joined.
  final String text;

  /// Union rectangle of the block in page points.
  final DisplayRect rect;

  /// Observation index of the bottom line: the anchor for a field below.
  final int anchorIndex;

  /// Whether every line is a typographic continuation of one printed caption.
  final bool wrapped;

  /// The original OCR line rectangles, top to bottom.
  final List<DisplayRect> lineRects;

  /// Median printed line height of the block, in points.
  ///
  /// Matches the Python lab's `statistics.median`: an even line count uses the
  /// arithmetic mean of the two middle heights. Zero when no line has height.
  double get medianLineHeight {
    final List<double> heights = <double>[
      for (final DisplayRect rect in lineRects)
        if (rect.height > 0) rect.height,
    ]..sort();
    if (heights.isEmpty) {
      return 0;
    }
    final int middle = heights.length ~/ 2;
    if (heights.length.isOdd) {
      return heights[middle];
    }
    return (heights[middle - 1] + heights[middle]) / 2;
  }

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'lineIndices': lineIndices,
    'text': text,
    'rect': <String, double>{
      'x': rect.x,
      'y': rect.y,
      'width': rect.width,
      'height': rect.height,
    },
    'anchorIndex': anchorIndex,
    'wrapped': wrapped,
    'medianLineHeight': medianLineHeight,
  };
}

/// The shared caption-block grouping entry point.
abstract final class CaptionBlocks {
  /// Groups the page's OCR lines into deterministic caption blocks.
  ///
  /// The production typing configuration is calibrated from the same page's
  /// measured typography, exactly as [FieldTyping.assign] does. Passing
  /// [config] explicitly skips that calibration so a caller that already
  /// measured the page can share the effective configuration.
  static List<CaptionBlock> build(
    List<LabelObservation> observations, {
    FieldTypingConfig? config,
  }) {
    final DocumentTypography typography = DocumentTypography.estimate(
      observations,
    );
    final FieldTypingConfig effective = config ?? FieldTypingConfig.production;
    final FieldTypingConfig calibrated = config == null
        ? effective.calibrated(typography)
        : effective;
    return <CaptionBlock>[
      for (final _CaptionBlock block in _buildCaptionBlocksInternal(
        observations,
        calibrated,
        singleLineHeightPt: typography.isMeasured
            ? typography.lineHeightPt
            : null,
      ))
        CaptionBlock(
          lineIndices: List<int>.unmodifiable(block.lineIndices),
          text: block.text,
          rect: block.rect,
          anchorIndex: block.anchorIndex,
          wrapped: block.wrapped,
          lineRects: List<DisplayRect>.unmodifiable(block.lineRects),
        ),
    ];
  }
}

List<_CaptionBlock> _buildCaptionBlocksInternal(
  List<LabelObservation> observations,
  FieldTypingConfig config, {
  double? singleLineHeightPt,
}) {
  final List<_BlockLine> lines = <_BlockLine>[];
  for (int index = 0; index < observations.length; index++) {
    final LabelObservation observation = observations[index];
    final String text = observation.text.trim();
    if (text.isEmpty ||
        observation.ocrConfidence + 1e-9 < config.minLabelConfidence) {
      continue;
    }
    lines.add(
      _BlockLine(
        index: index,
        text: text,
        rect: observation.rect,
        flowRect: FieldTyping._flowRect(observation, singleLineHeightPt),
        confidence: observation.ocrConfidence,
        inflated:
            singleLineHeightPt != null &&
            singleLineHeightPt.isFinite &&
            singleLineHeightPt > 0 &&
            observation.rect.width >= observation.rect.height &&
            observation.rect.height >
                singleLineHeightPt * _captionBodyHeightMaxFactor,
      ),
    );
  }
  lines.sort(FieldTyping._compareBlockLines);
  final List<List<_BlockLine>> chains = <List<_BlockLine>>[];
  for (final _BlockLine line in lines) {
    int? bestChain;
    _ChainChoice? bestChoice;
    for (int index = 0; index < chains.length; index++) {
      final _BlockLine last = chains[index].last;
      if (!FieldTyping._canContinueCaption(
        last,
        line,
        config,
        singleLineHeightPt,
      )) {
        continue;
      }
      final _ChainChoice choice = _ChainChoice(
        gap: line.flowRect.y - (last.flowRect.y + last.flowRect.height),
        overlap: -FieldTyping._blockOverlapRatio(last.flowRect, line.flowRect),
        bottom: last.flowRect.y + last.flowRect.height,
        text: last.text,
        x: last.flowRect.x,
      );
      if (bestChoice == null || choice.compareTo(bestChoice) < 0) {
        bestChoice = choice;
        bestChain = index;
      }
    }
    if (bestChain == null) {
      chains.add(<_BlockLine>[line]);
    } else {
      chains[bestChain].add(line);
    }
  }
  final List<List<_BlockLine>> captionChains = <List<_BlockLine>>[];
  for (final List<_BlockLine> chain in chains) {
    captionChains.addAll(
      FieldTyping._splitLeadingHeadingFromHelpChain(
        chain,
        observations,
        config,
      ),
    );
  }
  chains
    ..clear()
    ..addAll(captionChains);
  chains.sort((List<_BlockLine> first, List<_BlockLine> second) {
    final int byY = first.first.rect.y.compareTo(second.first.rect.y);
    if (byY != 0) {
      return byY;
    }
    final int byX = first.first.rect.x.compareTo(second.first.rect.x);
    if (byX != 0) {
      return byX;
    }
    return first.last.text.compareTo(second.last.text);
  });
  return <_CaptionBlock>[
    for (final List<_BlockLine> chain in chains)
      FieldTyping._makeCaptionBlock(chain),
  ];
}
