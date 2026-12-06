// Post-OCR recall reconstruction stage (FEX-DE recall port).
//
// The detector freezes an inventory before OCR. A framed table cell whose
// white interior is split by an in-cell printed caption is rejected as a
// large-field text block, so the blank writing area below the caption is never
// emitted. This stage reconstructs that writing band from the production
// field-mask ink, gates it by the text role of the nearest OCR caption block,
// and appends an evidence-only candidate after the frozen inventory.
//
// Placement: detect -> OCR -> reconstruct -> assemble. The stage never runs a
// second render, a second detector or a second OCR. It preserves every
// original inventory id, rect, kind, order and normalized rect; it only
// appends. It reads no scorer, ground truth, threshold or form-specific text.
//
// Ink source: the dark-ink map of the production [FormFieldMask]
// (`mask.inkPixels`, the same luminance threshold and preprocessing the
// detector uses). Background holes are 4-connected blank components of that
// map, matching the raster geometry contract.
//
// Determinism: no clock, randomness, locale, I/O or map-iteration order. The
// same bytes always produce byte-identical output.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'field_typing.dart' show CaptionBlock, CaptionBlocks;
import 'form_field_detector.dart';
import 'form_field_mask.dart';
import 'geometry_detector.dart' show DisplayRect;
import 'label_observation.dart';

/// Geometry, gate and text-role constants of the recall reconstruction.
///
/// Every value is a general layout or raster-noise constant, not a
/// fixture-derived number.
final class RecallReconstructionConfig {
  /// Creates a configuration. The production defaults are the reviewed port
  /// constants.
  const RecallReconstructionConfig({
    this.printMarginPt = 18,
    this.minCellWidthPt = 18,
    this.maxCellWidthPt = 560,
    this.minCellHeightPt = 7,
    this.maxCellHeightPt = 170,
    this.minCellAreaPt2 = 100,
    this.captionInteriorPadPt = 2,
    this.blankRowDensityMax = 0.08,
    this.minBandHeightPt = 6,
    this.bandInkPadPt = 1,
    this.maxBandInkFraction = 0.045,
    this.tallCellHeightPt = 34,
    this.wideCellWidthPt = 120,
    this.tableCellBlankRatio = 0.55,
    this.multilineBlankRatio = 0.50,
    this.inventoryIou = 0.5,
    this.inventoryContainment = 0.8,
    this.reconstructionIou = 0.5,
    this.checkboxContainment = 0.8,
    this.headerMaxWords = 4,
    this.instructionMinWords = 8,
    this.instructionMinChars = 90,
    this.tallBandLineRatio = 8.0,
    this.captionSpanGapRatio = 1.5,
    this.captionSpanMinGapPt = 6.0,
    this.checkboxMinSidePt = 4,
    this.checkboxMaxSidePt = 14,
    this.checkboxMaxAspect = 1.35,
    this.checkboxMinFill = 0.75,
    this.checkboxFrameCoverage = 0.80,
    this.checkboxMaxFrameThicknessPt = 3.2,
    this.checkboxMaxStrokeSpreadPt = 0.8,
  });

  /// Page print margin that bounds an accepted hole.
  final double printMarginPt;

  /// Smallest accepted cell width.
  final double minCellWidthPt;

  /// Largest accepted cell width (an existing detector cell limit).
  final double maxCellWidthPt;

  /// Smallest accepted cell height.
  final double minCellHeightPt;

  /// Largest accepted cell height.
  final double maxCellHeightPt;

  /// Smallest accepted cell area in square points.
  final double minCellAreaPt2;

  /// Inset of the caption-split interior, in points.
  final double captionInteriorPadPt;

  /// Maximum ink row density that still counts as a blank row.
  final double blankRowDensityMax;

  /// Minimum blank-band height.
  final double minBandHeightPt;

  /// Inset of the band ink-fraction measurement, in points.
  final double bandInkPadPt;

  /// Maximum ink fraction inside an accepted band.
  final double maxBandInkFraction;

  /// Cell height at and above which a wide cell is a multiline surface.
  final double tallCellHeightPt;

  /// Cell width at and above which a tall cell is a multiline surface.
  final double wideCellWidthPt;

  /// Minimum blank-band height / cell height for a `table_cell` candidate.
  final double tableCellBlankRatio;

  /// Minimum blank-band height / cell height for a `multiline` candidate.
  final double multilineBlankRatio;

  /// Inventory IoU at or above which a band is an inventory duplicate.
  final double inventoryIou;

  /// Inventory containment at or above which a band is nested in a field.
  final double inventoryContainment;

  /// IoU at or above which two reconstructed bands are duplicates.
  final double reconstructionIou;

  /// Checkbox containment at or above which a band contains a checkbox.
  final double checkboxContainment;

  /// Largest word count of a header block.
  final int headerMaxWords;

  /// Smallest word count of an instruction block.
  final int instructionMinWords;

  /// Smallest character count (with >= 5 words) of an instruction block.
  final int instructionMinChars;

  /// Band-height / median-line-height ratio of a single-word header that is a
  /// box or column label, not a field caption.
  final double tallBandLineRatio;

  /// Word-gap / line-height ratio at or above which one OCR caption line is
  /// split into side-by-side caption spans.
  final double captionSpanGapRatio;

  /// Smallest absolute word gap, in points, that splits caption spans.
  final double captionSpanMinGapPt;

  /// Smallest nominal drawn side of an option square, in points.
  final double checkboxMinSidePt;

  /// Largest nominal drawn side of an option square, in points.
  final double checkboxMaxSidePt;

  /// Largest nominal aspect of an option square.
  final double checkboxMaxAspect;

  /// Smallest fill of an option-square hole.
  final double checkboxMinFill;

  /// Smallest share of every side covered by the option-square frame.
  final double checkboxFrameCoverage;

  /// Largest option-square frame thickness.
  final double checkboxMaxFrameThicknessPt;

  /// Largest spread of the four side thicknesses.
  final double checkboxMaxStrokeSpreadPt;

  /// The production configuration.
  static const RecallReconstructionConfig production =
      RecallReconstructionConfig();
}

/// One reason a geometry band or text-role candidate was not appended.
final class RecallSuppression {
  /// Creates a suppression record.
  const RecallSuppression({
    required this.rect,
    required this.surface,
    required this.reason,
  });

  /// Suppressed band or cell rectangle in page points (1/8 pt grid).
  final DisplayRect rect;

  /// `table_cell`, `multiline`, or `cell`.
  final String surface;

  /// Content-free reason token.
  final String reason;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'rect': <String, double>{
      'x': rect.x,
      'y': rect.y,
      'width': rect.width,
      'height': rect.height,
    },
    'surface': surface,
    'reason': reason,
  };
}

/// Deterministic diagnostics of one page's reconstruction run.
final class RecallReconstructionEvidence {
  /// Creates the evidence.
  RecallReconstructionEvidence({
    required this.pageIndex,
    required this.ocrUsed,
    required this.pageContrastLow,
    required this.cellsExamined,
    required this.bandsFound,
    required this.deduplicated,
    required this.accepted,
    required List<RecallSuppression> suppressed,
  }) : suppressed = List<RecallSuppression>.unmodifiable(suppressed);

  /// Zero-based page index.
  final int pageIndex;

  /// Whether OCR ran for this page.
  final bool ocrUsed;

  /// Whether the page mask contrast was low.
  final bool pageContrastLow;

  /// Number of background holes that passed the cell-size and margin limits.
  final int cellsExamined;

  /// Number of blank bands produced by the caption split.
  final int bandsFound;

  /// Number of bands kept after reconstructed-vs-reconstructed dedupe.
  final int deduplicated;

  /// Number of reconstructed candidates appended.
  final int accepted;

  /// Every suppressed band or cell, in deterministic order.
  final List<RecallSuppression> suppressed;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'pageIndex': pageIndex,
    'ocrUsed': ocrUsed,
    'pageContrastLow': pageContrastLow,
    'cellsExamined': cellsExamined,
    'bandsFound': bandsFound,
    'deduplicated': deduplicated,
    'accepted': accepted,
    'suppressed': <Map<String, Object?>>[
      for (final RecallSuppression item in suppressed) item.toJson(),
    ],
  };
}

/// The amended inventory plus the reconstructed candidates and diagnostics.
final class RecallReconstructionResult {
  const RecallReconstructionResult._({
    required this.candidates,
    required this.reconstructed,
    required this.evidence,
  });

  /// The original inventory followed by the reconstructed candidates.
  ///
  /// The original entries are the exact input objects in input order.
  final List<FormFieldCandidate> candidates;

  /// Only the appended reconstructed candidates.
  final List<FormFieldCandidate> reconstructed;

  /// Deterministic diagnostics.
  final RecallReconstructionEvidence evidence;

  /// A report-ready summary, including the amended candidate list.
  Map<String, Object?> toJson() => <String, Object?>{
    'pageIndex': evidence.pageIndex,
    'inventoryCount': candidates.length - reconstructed.length,
    'reconstructed': <Map<String, Object?>>[
      for (final FormFieldCandidate candidate in reconstructed)
        candidate.toJson(),
    ],
    'candidates': <Map<String, Object?>>[
      for (final FormFieldCandidate candidate in candidates) candidate.toJson(),
    ],
    'evidence': evidence.toJson(),
  };
}

/// The post-OCR recall reconstruction entry point.
abstract final class FieldRecallReconstruction {
  /// Reconstructs blank writing bands below in-cell captions on one page.
  ///
  /// Returns the original [candidates] unchanged plus appended reconstructed
  /// candidates when OCR ran; returns an empty reconstruction when OCR is
  /// absent or [labels] is empty (fail closed, no throw). The stage never
  /// runs OCR, reads no scorer or ground truth, and changes no original
  /// candidate.
  static RecallReconstructionResult reconstruct({
    required int pageIndex,
    required double pageWidthPt,
    required double pageHeightPt,
    required Uint8List rgba,
    required int width,
    required int height,
    required List<FormFieldCandidate> candidates,
    required List<LabelObservation> labels,
    required bool ocrUsed,
    required bool pageContrastLow,
    RecallReconstructionConfig config = RecallReconstructionConfig.production,
  }) {
    if (!ocrUsed || labels.isEmpty) {
      return _empty(
        pageIndex: pageIndex,
        candidates: candidates,
        ocrUsed: ocrUsed,
        pageContrastLow: pageContrastLow,
      );
    }
    final FormFieldMask mask = FormFieldMaskBuilder.build(
      rgba: rgba,
      widthPx: width,
      heightPx: height,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      pageIndex: pageIndex,
    );
    return reconstructFromInk(
      pageIndex: pageIndex,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      widthPx: width,
      heightPx: height,
      ink: mask.inkPixels,
      candidates: candidates,
      labels: labels,
      ocrUsed: ocrUsed,
      pageContrastLow: pageContrastLow,
      config: config,
    );
  }

  /// Reconstructs from an explicit dark-ink map.
  ///
  /// Used by the stage on the production mask ink and by the parity test on a
  /// frozen lab ink map. [ink] is row-major, one byte per pixel, non-zero for
  /// printed ink.
  static RecallReconstructionResult reconstructFromInk({
    required int pageIndex,
    required double pageWidthPt,
    required double pageHeightPt,
    required int widthPx,
    required int heightPx,
    required Uint8List ink,
    required List<FormFieldCandidate> candidates,
    required List<LabelObservation> labels,
    required bool ocrUsed,
    required bool pageContrastLow,
    RecallReconstructionConfig config = RecallReconstructionConfig.production,
  }) {
    if (!ocrUsed || labels.isEmpty) {
      return _empty(
        pageIndex: pageIndex,
        candidates: candidates,
        ocrUsed: ocrUsed,
        pageContrastLow: pageContrastLow,
      );
    }
    if (ink.length != widthPx * heightPx) {
      throw ArgumentError('ink length must be widthPx * heightPx');
    }
    final double scaleX = widthPx / pageWidthPt;
    final double scaleY = heightPx / pageHeightPt;
    final List<_Component> holes = _backgroundComponents(
      ink,
      widthPx,
      heightPx,
    );
    // Option squares are computed once; a cell that encloses one is an
    // option row, not a writing cell.
    final List<_Component> optionSquares = <_Component>[
      for (final _Component candidate in holes)
        if (_isSmallHole(candidate, scaleX, scaleY, config) &&
            _isOptionSquare(
              child: candidate,
              ink: ink,
              widthPx: widthPx,
              heightPx: heightPx,
              scaleX: scaleX,
              scaleY: scaleY,
              config: config,
            ))
          candidate,
    ];
    final List<_Band> bands = <_Band>[];
    final List<RecallSuppression> suppressed = <RecallSuppression>[];
    int cellsExamined = 0;

    for (final _Component hole in holes) {
      if (hole.minX == 0 ||
          hole.minY == 0 ||
          hole.maxX + 1 >= widthPx ||
          hole.maxY + 1 >= heightPx) {
        continue;
      }
      final DisplayRect cell = _displayRect(
        left: hole.minX,
        top: hole.minY,
        right: hole.maxX + 1,
        bottom: hole.maxY + 1,
        widthPx: widthPx,
        heightPx: heightPx,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
      );
      if (cell.width < config.minCellWidthPt ||
          cell.width > config.maxCellWidthPt ||
          cell.height < config.minCellHeightPt ||
          cell.height > config.maxCellHeightPt ||
          cell.width * cell.height < config.minCellAreaPt2) {
        continue;
      }
      if (cell.y < config.printMarginPt ||
          cell.y + cell.height > pageHeightPt - config.printMarginPt) {
        continue;
      }
      cellsExamined++;
      if (_containsOptionSquare(hole: hole, squares: optionSquares)) {
        // An option row: the drawn squares are the fields, not the cell.
        suppressed.add(
          RecallSuppression(
            rect: _roundRect(cell, pageWidthPt, pageHeightPt),
            surface: 'cell',
            reason: 'checkbox-contained',
          ),
        );
        continue;
      }
      final _BandGeometry? geometry = _captionSplit(
        hole: hole,
        ink: ink,
        widthPx: widthPx,
        heightPx: heightPx,
        scaleX: scaleX,
        scaleY: scaleY,
        config: config,
      );
      if (geometry == null) {
        continue;
      }
      final DisplayRect bandRect = _displayRect(
        left: geometry.left,
        top: geometry.top,
        right: geometry.right,
        bottom: geometry.bottom,
        widthPx: widthPx,
        heightPx: heightPx,
        pageWidthPt: pageWidthPt,
        pageHeightPt: pageHeightPt,
      );
      final double inkFraction = _bandInkFraction(
        left: geometry.left,
        top: geometry.top,
        right: geometry.right,
        bottom: geometry.bottom,
        ink: ink,
        widthPx: widthPx,
        scaleX: scaleX,
        scaleY: scaleY,
        padPt: config.bandInkPadPt,
      );
      final String surface =
          cell.height >= config.tallCellHeightPt &&
              cell.width >= config.wideCellWidthPt
          ? 'multiline'
          : 'table_cell';
      if (inkFraction > config.maxBandInkFraction) {
        suppressed.add(
          RecallSuppression(
            rect: _roundRect(bandRect, pageWidthPt, pageHeightPt),
            surface: surface,
            reason: 'geometry-gate',
          ),
        );
        continue;
      }
      bands.add(
        _Band(
          rect: bandRect,
          cellRect: cell,
          surface: surface,
          blankRatio: geometry.heightPx / hole.heightPx,
          inkFraction: inkFraction,
          sequence: bands.length,
        ),
      );
    }

    final List<_Band> deduplicated = _dedupe(
      bands,
      config,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      suppressed: suppressed,
    );

    final List<_Accepted> accepted = <_Accepted>[];
    for (final _Band band in deduplicated) {
      if (_overlapsInventory(band.rect, candidates, config)) {
        suppressed.add(
          _suppression(band, pageWidthPt, pageHeightPt, 'inventory-overlap'),
        );
        continue;
      }
      if (_containsInventoryCheckbox(band.rect, candidates, config)) {
        suppressed.add(
          _suppression(band, pageWidthPt, pageHeightPt, 'checkbox-contained'),
        );
        continue;
      }
      final double required = band.surface == 'table_cell'
          ? config.tableCellBlankRatio
          : config.multilineBlankRatio;
      if (band.blankRatio < required) {
        suppressed.add(
          _suppression(band, pageWidthPt, pageHeightPt, 'geometry-gate'),
        );
        continue;
      }
      final _RoleDecision decision = _roleGate(
        band,
        labels,
        config,
        pageIndex: pageIndex,
      );
      if (!decision.accepted) {
        suppressed.add(
          _suppression(
            band,
            pageWidthPt,
            pageHeightPt,
            decision.reason == 'no-caption' ? 'no-caption' : 'role-gate',
          ),
        );
        continue;
      }
      accepted.add(_Accepted(band: band, role: decision));
    }

    accepted.sort(_compareAccepted);
    final List<FormFieldCandidate> reconstructed = <FormFieldCandidate>[];
    for (int index = 0; index < accepted.length; index++) {
      final _Accepted item = accepted[index];
      final DisplayRect rect = _roundRect(
        item.band.rect,
        pageWidthPt,
        pageHeightPt,
      );
      if (rect.width <= 0 || rect.height <= 0) {
        continue;
      }
      final String id =
          'r_p${pageIndex}_${(index + 1).toString().padLeft(4, '0')}';
      final DisplayRect normalized = DisplayRect(
        x: (rect.x / pageWidthPt).clamp(0.0, 1.0),
        y: (rect.y / pageHeightPt).clamp(0.0, 1.0),
        width: (rect.width / pageWidthPt).clamp(0.0, 1.0),
        height: (rect.height / pageHeightPt).clamp(0.0, 1.0),
      );
      reconstructed.add(
        FormFieldCandidate.reconstructed(
          id: id,
          pageIndex: pageIndex,
          rect: rect,
          normalizedRect: normalized,
          surface: item.band.surface == 'multiline'
              ? FieldSurface.reconstructedMultiline
              : FieldSurface.reconstructedTableCell,
          reconstruction: ReconstructionCandidateEvidence(
            source: 'post-ocr-reconstruction',
            surface: item.band.surface,
            cellRect: _roundRect(item.band.cellRect, pageWidthPt, pageHeightPt),
            cellHeightPt: item.band.cellRect.height,
            bandHeightPt: item.band.rect.height,
            blankRatio: _round3(item.band.blankRatio),
            bandInkFraction: _round4(item.band.inkFraction),
            captionBlockId: item.role.blockId,
            captionText: item.role.blockText,
            captionRole: item.role.role,
            bandLineRatio: item.role.bandLineRatio,
            accepted: true,
            gateReason: item.role.reason,
          ),
        ),
      );
    }

    final RecallReconstructionEvidence evidence = RecallReconstructionEvidence(
      pageIndex: pageIndex,
      ocrUsed: ocrUsed,
      pageContrastLow: pageContrastLow,
      cellsExamined: cellsExamined,
      bandsFound: bands.length,
      deduplicated: deduplicated.length,
      accepted: reconstructed.length,
      suppressed: suppressed,
    );
    return RecallReconstructionResult._(
      candidates: List<FormFieldCandidate>.unmodifiable(<FormFieldCandidate>[
        ...candidates,
        ...reconstructed,
      ]),
      reconstructed: List<FormFieldCandidate>.unmodifiable(reconstructed),
      evidence: evidence,
    );
  }

  static RecallReconstructionResult _empty({
    required int pageIndex,
    required List<FormFieldCandidate> candidates,
    required bool ocrUsed,
    required bool pageContrastLow,
  }) {
    return RecallReconstructionResult._(
      candidates: List<FormFieldCandidate>.unmodifiable(candidates),
      reconstructed: const <FormFieldCandidate>[],
      evidence: RecallReconstructionEvidence(
        pageIndex: pageIndex,
        ocrUsed: ocrUsed,
        pageContrastLow: pageContrastLow,
        cellsExamined: 0,
        bandsFound: 0,
        deduplicated: 0,
        accepted: 0,
        suppressed: const <RecallSuppression>[],
      ),
    );
  }

  static RecallSuppression _suppression(
    _Band band,
    double pageWidthPt,
    double pageHeightPt,
    String reason,
  ) {
    return RecallSuppression(
      rect: _roundRect(band.rect, pageWidthPt, pageHeightPt),
      surface: band.surface,
      reason: reason,
    );
  }

  static List<_Band> _dedupe(
    List<_Band> bands,
    RecallReconstructionConfig config, {
    required double pageWidthPt,
    required double pageHeightPt,
    required List<RecallSuppression> suppressed,
  }) {
    final List<_Band> ordered = List<_Band>.of(bands)
      ..sort((_Band a, _Band b) {
        final int bySurface = _surfacePriority(a.surface)
            .compareTo(_surfacePriority(b.surface));
        if (bySurface != 0) {
          return bySurface;
        }
        final int byArea = (b.rect.width * b.rect.height).compareTo(
          a.rect.width * a.rect.height,
        );
        if (byArea != 0) {
          return byArea;
        }
        return a.sequence.compareTo(b.sequence);
      });
    final List<_Band> kept = <_Band>[];
    for (final _Band band in ordered) {
      bool duplicate = false;
      for (final _Band other in kept) {
        if (_iou(band.rect, other.rect) >= config.reconstructionIou) {
          duplicate = true;
          break;
        }
      }
      if (duplicate) {
        suppressed.add(
          _suppression(
            band,
            pageWidthPt,
            pageHeightPt,
            'reconstruction-duplicate',
          ),
        );
        continue;
      }
      kept.add(band);
    }
    kept.sort((_Band a, _Band b) => a.sequence.compareTo(b.sequence));
    return kept;
  }

  static bool _overlapsInventory(
    DisplayRect band,
    List<FormFieldCandidate> candidates,
    RecallReconstructionConfig config,
  ) {
    for (final FormFieldCandidate candidate in candidates) {
      final DisplayRect other = candidate.rect;
      if (_iou(band, other) >= config.inventoryIou) {
        return true;
      }
      if (_containment(band, other) >= config.inventoryContainment) {
        return true;
      }
    }
    return false;
  }

  static bool _containsInventoryCheckbox(
    DisplayRect band,
    List<FormFieldCandidate> candidates,
    RecallReconstructionConfig config,
  ) {
    for (final FormFieldCandidate candidate in candidates) {
      if (candidate.kind != FormFieldKind.checkbox) {
        continue;
      }
      final DisplayRect box = candidate.rect;
      final double x = box.x + box.width / 2;
      final double y = box.y + box.height / 2;
      if (x >= band.x &&
          x <= band.x + band.width &&
          y >= band.y &&
          y <= band.y + band.height) {
        return true;
      }
      if (_intersection(band, box) / (box.width * box.height) >=
          config.checkboxContainment) {
        return true;
      }
    }
    return false;
  }

  static _RoleDecision _roleGate(
    _Band band,
    List<LabelObservation> labels,
    RecallReconstructionConfig config, {
    required int pageIndex,
  }) {
    final List<CaptionBlock> blocks = CaptionBlocks.build(labels);
    final CaptionBlock? block = _closestBlock(band.rect, blocks);
    if (block == null) {
      return const _RoleDecision(
        accepted: false,
        reason: 'no-caption',
        role: 'none',
        blockId: null,
        blockText: null,
        bandLineRatio: null,
      );
    }
    final String captionText = _captionSpanText(
      block,
      band.rect,
      labels,
      config,
    );
    final String role = _classifyTextRole(captionText, config);
    final double lineHeight = block.medianLineHeight;
    final double ratio = lineHeight > 0 ? band.rect.height / lineHeight : 0;
    final String blockId = 'ocr_${pageIndex}_${block.anchorIndex}';
    if (role == 'unit') {
      return _RoleDecision(
        accepted: true,
        reason: 'unit-evidence',
        role: role,
        blockId: blockId,
        blockText: captionText,
        bandLineRatio: _round2(ratio),
      );
    }
    if (role == 'header' &&
        _wordCount(captionText) <= 1 &&
        ratio >= config.tallBandLineRatio) {
      return _RoleDecision(
        accepted: false,
        reason: 'single-word-header-over-tall-band',
        role: role,
        blockId: blockId,
        blockText: captionText,
        bandLineRatio: _round2(ratio),
      );
    }
    return _RoleDecision(
      accepted: true,
      reason: role,
      role: role,
      blockId: blockId,
      blockText: captionText,
      bandLineRatio: _round2(ratio),
    );
  }

  /// Selects the caption span that belongs to [band].
  ///
  /// ML Kit sometimes joins two side-by-side printed captions into one OCR
  /// line. The line box then spans both columns, and the joined text would
  /// label one column's band with the other column's caption. A single-line
  /// caption block is split at word gaps that are large relative to the
  /// measured line height; the span with the largest horizontal overlap with
  /// the writing band is the band's own caption. Multi-line blocks are left
  /// unchanged because their lines can wrap within one caption column.
  static String _captionSpanText(
    CaptionBlock block,
    DisplayRect band,
    List<LabelObservation> labels,
    RecallReconstructionConfig config,
  ) {
    if (block.lineIndices.length != 1) {
      return block.text;
    }
    final int lineIndex = block.lineIndices.single;
    if (lineIndex < 0 || lineIndex >= labels.length) {
      return block.text;
    }
    final List<LabelWord> words = labels[lineIndex].words;
    if (words.length < 2) {
      return block.text;
    }
    final double lineHeight = block.medianLineHeight > 0
        ? block.medianLineHeight
        : labels[lineIndex].rect.height;
    if (lineHeight <= 0) {
      return block.text;
    }
    final double gapThreshold = math.max(
      config.captionSpanMinGapPt,
      config.captionSpanGapRatio * lineHeight,
    );
    final List<List<LabelWord>> spans = <List<LabelWord>>[
      <LabelWord>[words.first],
    ];
    for (final LabelWord word in words.skip(1)) {
      final LabelWord previous = spans.last.last;
      final double gap = word.rect.x - (previous.rect.x + previous.rect.width);
      if (gap > gapThreshold) {
        spans.add(<LabelWord>[word]);
      } else {
        spans.last.add(word);
      }
    }
    if (spans.length < 2) {
      return block.text;
    }
    List<LabelWord> best = spans.first;
    double bestOverlap = _spanOverlap(band, best);
    double bestDistance = _spanCentreDistance(band, best);
    for (final List<LabelWord> span in spans.skip(1)) {
      final double overlap = _spanOverlap(band, span);
      final double distance = _spanCentreDistance(band, span);
      if (overlap > bestOverlap + 1e-9 ||
          (overlap >= bestOverlap - 1e-9 && distance < bestDistance)) {
        best = span;
        bestOverlap = overlap;
        bestDistance = distance;
      }
    }
    final String text = best
        .map((LabelWord word) => word.text.trim())
        .where((String word) => word.isNotEmpty)
        .join(' ');
    return text.isEmpty ? block.text : text;
  }

  static double _spanOverlap(DisplayRect band, List<LabelWord> span) {
    final double left = span.first.rect.x;
    final double right = span
        .map((LabelWord word) => word.rect.x + word.rect.width)
        .reduce(math.max);
    return _horizontalOverlap(
      band,
      DisplayRect(
        x: left,
        y: span.first.rect.y,
        width: right - left,
        height: span.first.rect.height,
      ),
    );
  }

  static double _spanCentreDistance(DisplayRect band, List<LabelWord> span) {
    final double left = span.first.rect.x;
    final double right = span
        .map((LabelWord word) => word.rect.x + word.rect.width)
        .reduce(math.max);
    final double spanCentre = (left + right) / 2;
    final double bandCentre = band.x + band.width / 2;
    return (spanCentre - bandCentre).abs();
  }

  static CaptionBlock? _closestBlock(
    DisplayRect band,
    List<CaptionBlock> blocks,
  ) {
    CaptionBlock? best;
    double bestDistance = double.infinity;
    for (final CaptionBlock block in blocks) {
      final double overlap = _horizontalOverlap(band, block.rect);
      final double narrower = math.min(band.width, block.rect.width);
      if (narrower <= 0 || overlap < 0.25 * narrower) {
        continue;
      }
      final double height = block.rect.height;
      final double above = band.y - (block.rect.y + block.rect.height);
      final double inside = block.rect.y - band.y;
      if (above >= -0.6 * height && above <= 0.9 * height) {
        final double distance = above.abs();
        if (distance < bestDistance) {
          bestDistance = distance;
          best = block;
        }
      }
      if (inside >= -0.5 * height && inside <= 0.9 * height) {
        final double distance = inside.abs();
        if (distance < bestDistance) {
          bestDistance = distance;
          best = block;
        }
      }
    }
    return best;
  }

  static String _classifyTextRole(
    String text,
    RecallReconstructionConfig config,
  ) {
    final String value = text.trim();
    if (value.isEmpty) {
      return 'none';
    }
    if (_isUnitAnnotation(value)) {
      return 'unit';
    }
    final int words = _wordCount(value);
    if (words >= config.instructionMinWords ||
        (value.length >= config.instructionMinChars && words >= 5)) {
      return 'instruction';
    }
    if (_isHeadingLike(value)) {
      return words <= config.headerMaxWords ? 'header' : 'caption';
    }
    return 'caption';
  }

  static const Set<String> _unitWords = <String>{'euro', 'eur', '€', 'cent'};

  static const Set<String> _unitStopWords = <String>{
    'in',
    'ca',
    'circa',
    'angabe',
    'bitte',
    'der',
    'die',
    'das',
    'und',
    'pro',
    'je',
    'zu',
    'von',
  };

  static bool _isUnitAnnotation(String text) {
    final List<String> tokens = _canonicalTokens(text);
    if (tokens.isEmpty) {
      return false;
    }
    bool hasUnit = false;
    for (final String token in tokens) {
      if (_unitWords.contains(token)) {
        hasUnit = true;
      } else if (!_unitStopWords.contains(token)) {
        return false;
      }
    }
    return hasUnit;
  }

  static List<String> _canonicalTokens(String text) {
    String value = text.toLowerCase();
    value = value
        .replaceAll('ß', 'ss')
        .replaceAll('ä', 'ae')
        .replaceAll('ö', 'oe')
        .replaceAll('ü', 'ue');
    value = value.replaceAll(RegExp(r'[^a-z0-9²€]+'), ' ');
    return value
        .split(RegExp(r'\s+'))
        .where((String part) => part.isNotEmpty)
        .toList(growable: false);
  }

  static bool _isHeadingLike(String text) {
    final String stripped = text.trim();
    if (_letterCount(stripped) < 2) {
      return false;
    }
    if (_wordCount(stripped) > 5 || stripped.length > 70) {
      return false;
    }
    return !stripped.endsWith('.') && !stripped.endsWith(';');
  }

  static int _letterCount(String text) {
    int count = 0;
    for (final int rune in text.runes) {
      final bool letter =
          (rune >= 0x41 && rune <= 0x5A) ||
          (rune >= 0x61 && rune <= 0x7A) ||
          (rune >= 0xC0 && rune <= 0x24F);
      if (letter) {
        count++;
      }
    }
    return count;
  }

  static int _wordCount(String text) {
    return text
        .trim()
        .split(RegExp(r'\s+'))
        .where((String part) => part.isNotEmpty)
        .length;
  }

  static int _compareAccepted(_Accepted a, _Accepted b) {
    final DisplayRect ra = a.band.rect;
    final DisplayRect rb = b.band.rect;
    int result = (ra.y * 8).round().compareTo((rb.y * 8).round());
    if (result != 0) {
      return result;
    }
    result = (ra.x * 8).round().compareTo((rb.x * 8).round());
    if (result != 0) {
      return result;
    }
    result = ra.y.compareTo(rb.y);
    if (result != 0) {
      return result;
    }
    result = ra.x.compareTo(rb.x);
    if (result != 0) {
      return result;
    }
    result = (ra.width * ra.height).compareTo(rb.width * rb.height);
    if (result != 0) {
      return result;
    }
    return a.band.sequence.compareTo(b.band.sequence);
  }

  static int _surfacePriority(String surface) {
    return surface == 'table_cell' ? 0 : 1;
  }
}

/// One accepted reconstructed band.
final class _Accepted {
  const _Accepted({required this.band, required this.role});

  final _Band band;
  final _RoleDecision role;
}

/// The text-role gate decision for one band.
final class _RoleDecision {
  const _RoleDecision({
    required this.accepted,
    required this.reason,
    required this.role,
    required this.blockId,
    required this.blockText,
    required this.bandLineRatio,
  });

  final bool accepted;
  final String reason;
  final String role;
  final String? blockId;
  final String? blockText;
  final double? bandLineRatio;
}

/// One reconstructed blank band in raw display points.
final class _Band {
  const _Band({
    required this.rect,
    required this.cellRect,
    required this.surface,
    required this.blankRatio,
    required this.inkFraction,
    required this.sequence,
  });

  final DisplayRect rect;
  final DisplayRect cellRect;
  final String surface;
  final double blankRatio;
  final double inkFraction;
  final int sequence;
}

/// Pixel geometry of one caption-split band.
final class _BandGeometry {
  const _BandGeometry({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.heightPx,
  });

  final int left;
  final int top;
  final int right;
  final int bottom;
  final int heightPx;
}

/// Bounding box of one 4-connected background component.
final class _Component {
  const _Component({
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.pixelCount,
  });

  final int minX;
  final int minY;
  final int maxX;
  final int maxY;
  final int pixelCount;

  int get widthPx => maxX - minX + 1;
  int get heightPx => maxY - minY + 1;
}

/// 4-connected components of the blank (non-ink) pixels.
///
/// Two-pass union-find with path compression. Deterministic: labels are
/// assigned in scan order and components are returned in first-pixel order.
List<_Component> _backgroundComponents(Uint8List ink, int width, int height) {
  final int count = width * height;
  final Int32List labels = Int32List(count)..fillRange(0, count, -1);
  final Int32List parent = Int32List(count);
  int next = 0;

  int find(int value) {
    int root = value;
    while (parent[root] != root) {
      root = parent[root];
    }
    int current = value;
    while (parent[current] != current) {
      final int nextParent = parent[current];
      parent[current] = root;
      current = nextParent;
    }
    return root;
  }

  for (int y = 0; y < height; y++) {
    final int row = y * width;
    for (int x = 0; x < width; x++) {
      final int index = row + x;
      if (ink[index] != 0) {
        continue;
      }
      final int left = x > 0 ? labels[index - 1] : -1;
      final int up = y > 0 ? labels[index - width] : -1;
      if (left >= 0 && up >= 0) {
        final int rootLeft = find(left);
        final int rootUp = find(up);
        if (rootLeft != rootUp) {
          parent[rootUp] = rootLeft;
        }
        labels[index] = rootLeft;
      } else if (left >= 0) {
        labels[index] = left;
      } else if (up >= 0) {
        labels[index] = up;
      } else {
        next++;
        parent[next] = next;
        labels[index] = next;
      }
    }
  }

  final List<int> roots = List<int>.filled(next + 1, 0);
  final Int32List minX = Int32List(next + 1);
  final Int32List minY = Int32List(next + 1);
  final Int32List maxX = Int32List(next + 1);
  final Int32List maxY = Int32List(next + 1);
  final Int32List sizes = Int32List(next + 1);
  final Uint8List seen = Uint8List(next + 1);
  for (int y = 0; y < height; y++) {
    final int row = y * width;
    for (int x = 0; x < width; x++) {
      final int label = labels[row + x];
      if (label < 0) {
        continue;
      }
      final int root = find(label);
      labels[row + x] = root;
      if (seen[root] == 0) {
        seen[root] = 1;
        roots[root] = root;
        minX[root] = x;
        minY[root] = y;
        maxX[root] = x;
        maxY[root] = y;
        sizes[root] = 1;
      } else {
        if (x < minX[root]) {
          minX[root] = x;
        }
        if (x > maxX[root]) {
          maxX[root] = x;
        }
        if (y < minY[root]) {
          minY[root] = y;
        }
        if (y > maxY[root]) {
          maxY[root] = y;
        }
        sizes[root]++;
      }
    }
  }
  final List<_Component> components = <_Component>[];
  for (int root = 1; root <= next; root++) {
    if (seen[root] == 0 || roots[root] != root) {
      continue;
    }
    components.add(
      _Component(
        minX: minX[root],
        minY: minY[root],
        maxX: maxX[root],
        maxY: maxY[root],
        pixelCount: sizes[root],
      ),
    );
  }
  return components;
}

/// Prefilter: a hole can only be an option square if its box is small.
bool _isSmallHole(
  _Component hole,
  double scaleX,
  double scaleY,
  RecallReconstructionConfig config,
) {
  final double widthPt = hole.widthPx / scaleX;
  final double heightPt = hole.heightPx / scaleY;
  return widthPt <= config.checkboxMaxSidePt &&
      heightPt <= config.checkboxMaxSidePt;
}

/// Whether [hole] encloses a drawn option square.
bool _containsOptionSquare({
  required _Component hole,
  required List<_Component> squares,
}) {
  for (final _Component child in squares) {
    if (identical(child, hole)) {
      continue;
    }
    if (child.minX >= hole.minX &&
        child.minY >= hole.minY &&
        child.maxX <= hole.maxX &&
        child.maxY <= hole.maxY) {
      return true;
    }
  }
  return false;
}

bool _isOptionSquare({
  required _Component child,
  required Uint8List ink,
  required int widthPx,
  required int heightPx,
  required double scaleX,
  required double scaleY,
  required RecallReconstructionConfig config,
}) {
  final double widthPt = child.widthPx / scaleX;
  final double heightPt = child.heightPx / scaleY;
  if (widthPt > config.checkboxMaxSidePt ||
      heightPt > config.checkboxMaxSidePt) {
    return false;
  }
  final int cx = child.minX + child.widthPx ~/ 2;
  final int cy = child.minY + child.heightPx ~/ 2;
  int runLeft = 0;
  for (int x = child.minX - 1; x >= 0 && ink[cy * widthPx + x] != 0; x--) {
    runLeft++;
  }
  int runRight = 0;
  for (int x = child.maxX + 1; x < widthPx && ink[cy * widthPx + x] != 0; x++) {
    runRight++;
  }
  int runTop = 0;
  for (int y = child.minY - 1; y >= 0 && ink[y * widthPx + cx] != 0; y--) {
    runTop++;
  }
  int runBottom = 0;
  for (
    int y = child.maxY + 1;
    y < heightPx && ink[y * widthPx + cx] != 0;
    y++
  ) {
    runBottom++;
  }
  final double left = runLeft / scaleX;
  final double right = runRight / scaleX;
  final double top = runTop / scaleY;
  final double bottom = runBottom / scaleY;
  final double thickness = (left + right + top + bottom) / 4;
  final double largest = math.max(math.max(left, right), math.max(top, bottom));
  final double smallest = math.min(
    math.min(left, right),
    math.min(top, bottom),
  );
  final double spread = largest - smallest;
  final double nominalWidth = widthPt + 2 * thickness;
  final double nominalHeight = heightPt + 2 * thickness;
  if (nominalWidth < config.checkboxMinSidePt ||
      nominalWidth > config.checkboxMaxSidePt ||
      nominalHeight < config.checkboxMinSidePt ||
      nominalHeight > config.checkboxMaxSidePt) {
    return false;
  }
  final double aspect =
      math.max(nominalWidth, nominalHeight) /
      math.max(1e-9, math.min(nominalWidth, nominalHeight));
  if (aspect > config.checkboxMaxAspect) {
    return false;
  }
  final double fill =
      child.pixelCount / math.max(1, child.widthPx * child.heightPx);
  if (fill < config.checkboxMinFill) {
    return false;
  }
  if (nominalWidth < 6.0 && fill < 0.90) {
    return false;
  }
  if (largest > config.checkboxMaxFrameThicknessPt) {
    return false;
  }
  if (spread > config.checkboxMaxStrokeSpreadPt) {
    return false;
  }
  final int topRow = child.minY - 2;
  final int bottomRow = child.maxY + 2;
  final int leftColumn = child.minX - 2;
  final int rightColumn = child.maxX + 2;
  int sides = 0;
  if (_rowCoverage(ink, widthPx, topRow, child.minX, child.maxX) >=
      config.checkboxFrameCoverage) {
    sides++;
  }
  if (_rowCoverage(ink, widthPx, bottomRow, child.minX, child.maxX) >=
      config.checkboxFrameCoverage) {
    sides++;
  }
  if (_columnCoverage(
        ink,
        widthPx,
        heightPx,
        leftColumn,
        child.minY,
        child.maxY,
      ) >=
      config.checkboxFrameCoverage) {
    sides++;
  }
  if (_columnCoverage(
        ink,
        widthPx,
        heightPx,
        rightColumn,
        child.minY,
        child.maxY,
      ) >=
      config.checkboxFrameCoverage) {
    sides++;
  }
  return sides >= 4;
}

double _rowCoverage(Uint8List ink, int widthPx, int row, int left, int right) {
  if (row < 0 || left < 0 || right >= widthPx) {
    return 0;
  }
  int inkCount = 0;
  final int offset = row * widthPx;
  for (int x = left; x <= right; x++) {
    if (ink[offset + x] != 0) {
      inkCount++;
    }
  }
  final int length = right - left + 1;
  return length > 0 ? inkCount / length : 0;
}

double _columnCoverage(
  Uint8List ink,
  int widthPx,
  int heightPx,
  int column,
  int top,
  int bottom,
) {
  if (column < 0 || top < 0 || bottom >= heightPx) {
    return 0;
  }
  int inkCount = 0;
  for (int y = top; y <= bottom; y++) {
    if (ink[y * widthPx + column] != 0) {
      inkCount++;
    }
  }
  final int length = bottom - top + 1;
  return length > 0 ? inkCount / length : 0;
}

/// Largest blank row run inside the cell interior (the writing band).
_BandGeometry? _captionSplit({
  required _Component hole,
  required Uint8List ink,
  required int widthPx,
  required int heightPx,
  required double scaleX,
  required double scaleY,
  required RecallReconstructionConfig config,
}) {
  final int padX = (config.captionInteriorPadPt * scaleX).round();
  final int padY = (config.captionInteriorPadPt * scaleY).round();
  final int left = math.max(0, hole.minX + padX);
  final int top = math.max(0, hole.minY + padY);
  final int right = math.min(widthPx, hole.maxX + 1 - padX);
  final int bottom = math.min(heightPx, hole.maxY + 1 - padY);
  if (right <= left || bottom <= top) {
    return null;
  }
  final int minHeightPx = math.max(
    1,
    (config.minBandHeightPt * scaleY).round(),
  );
  int bestStart = -1;
  int bestLength = 0;
  int runStart = -1;
  for (int y = top; y < bottom; y++) {
    final int offset = y * widthPx;
    int inkCount = 0;
    for (int x = left; x < right; x++) {
      if (ink[offset + x] != 0) {
        inkCount++;
      }
    }
    final double density = inkCount / (right - left);
    final bool blank = density <= config.blankRowDensityMax;
    if (blank && runStart < 0) {
      runStart = y;
    } else if (!blank && runStart >= 0) {
      final int length = y - runStart;
      if (length > bestLength ||
          (length == bestLength && runStart > bestStart)) {
        bestLength = length;
        bestStart = runStart;
      }
      runStart = -1;
    }
  }
  if (runStart >= 0) {
    final int length = bottom - runStart;
    if (length > bestLength || (length == bestLength && runStart > bestStart)) {
      bestLength = length;
      bestStart = runStart;
    }
  }
  if (bestLength < minHeightPx) {
    return null;
  }
  return _BandGeometry(
    left: left,
    top: bestStart,
    right: right,
    bottom: bestStart + bestLength,
    heightPx: bestLength,
  );
}

double _bandInkFraction({
  required int left,
  required int top,
  required int right,
  required int bottom,
  required Uint8List ink,
  required int widthPx,
  required double scaleX,
  required double scaleY,
  required double padPt,
}) {
  final int padX = (padPt * scaleX).round();
  final int padY = (padPt * scaleY).round();
  final int x0 = math.max(0, left + padX);
  final int y0 = math.max(0, top + padY);
  final int x1 = right - padX;
  final int y1 = bottom - padY;
  if (x1 <= x0 || y1 <= y0) {
    return 1;
  }
  int inkCount = 0;
  for (int y = y0; y < y1; y++) {
    final int offset = y * widthPx;
    for (int x = x0; x < x1; x++) {
      if (ink[offset + x] != 0) {
        inkCount++;
      }
    }
  }
  final int area = (x1 - x0) * (y1 - y0);
  return area > 0 ? inkCount / area : 1;
}

DisplayRect _displayRect({
  required int left,
  required int top,
  required int right,
  required int bottom,
  required int widthPx,
  required int heightPx,
  required double pageWidthPt,
  required double pageHeightPt,
}) {
  return DisplayRect(
    x: left * pageWidthPt / widthPx,
    y: top * pageHeightPt / heightPx,
    width: (right - left) * pageWidthPt / widthPx,
    height: (bottom - top) * pageHeightPt / heightPx,
  );
}

DisplayRect _roundRect(
  DisplayRect rect,
  double pageWidthPt,
  double pageHeightPt,
) {
  double x = _roundToEighth(rect.x);
  double y = _roundToEighth(rect.y);
  double right = _roundToEighth(rect.x + rect.width);
  double bottom = _roundToEighth(rect.y + rect.height);
  x = x.clamp(0.0, pageWidthPt);
  y = y.clamp(0.0, pageHeightPt);
  right = right.clamp(0.0, pageWidthPt);
  bottom = bottom.clamp(0.0, pageHeightPt);
  return DisplayRect(
    x: x,
    y: y,
    width: math.max(1 / 8, right - x),
    height: math.max(1 / 8, bottom - y),
  );
}

double _roundToEighth(double value) => (value * 8).round() / 8;

double _round2(double value) => (value * 100).round() / 100;

double _round3(double value) => (value * 1000).round() / 1000;

double _round4(double value) => (value * 10000).round() / 10000;

double _intersection(DisplayRect a, DisplayRect b) {
  final double left = math.max(a.x, b.x);
  final double top = math.max(a.y, b.y);
  final double right = math.min(a.x + a.width, b.x + b.width);
  final double bottom = math.min(a.y + a.height, b.y + b.height);
  if (right <= left || bottom <= top) {
    return 0;
  }
  return (right - left) * (bottom - top);
}

double _iou(DisplayRect a, DisplayRect b) {
  final double intersection = _intersection(a, b);
  final double union = a.width * a.height + b.width * b.height - intersection;
  return union > 0 ? intersection / union : 0;
}

double _containment(DisplayRect a, DisplayRect b) {
  final double intersection = _intersection(a, b);
  final double smaller = math.min(a.width * a.height, b.width * b.height);
  return smaller > 0 ? intersection / smaller : 0;
}

double _horizontalOverlap(DisplayRect a, DisplayRect b) {
  final double left = math.max(a.x, b.x);
  final double right = math.min(a.x + a.width, b.x + b.width);
  return right > left ? right - left : 0;
}
