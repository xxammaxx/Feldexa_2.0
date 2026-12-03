// Document-intrinsic geometric norm profile (FEX-DE-02, umbrella #440).
//
// One pure measurement over the frozen candidate list of one page: measured
// margins, robust 1-D size clusters (median/MAD/quantiles, multiple modes),
// rows, columns, sections, tables, character-cell rows, signature areas,
// repeated-section signatures and the layout raster. It never mutates a
// candidate, never moves/resizes/rejects one, never reads OCR text, and never
// compares a rectangle to an A4 nominal for placement.
//
// Units and determinism
// ---------------------
//  * Inputs are [FormFieldCandidate.rect] in display points (already 1/8 pt
//    from the detector) and the page size; the profile is a pure function of
//    them plus optional [DocumentTypography] and an optional mask (margin
//    evidence only).
//  * Every list has a total order: rows by top, columns by left, groups by
//    (kind ordinal, top, left, fieldIds), writing lines by y. Candidate input
//    is sorted internally, so a permuted list yields the same profile.
//  * Statistics are unrounded; emitted rectangles (group bounds, raster cells)
//    are rounded once to the 1/8 pt lattice.
//  * Strings are only field ids and surface names; no OCR text enters
//    [LayoutProfile.toJson].
//
// The cluster split/merge factors and search windows are engineering
// hypotheses from the FEX-DE-01 evidence model (rule ids in doc comments);
// none of them rejects a candidate or is a hard gate.
library;

import 'dart:math' as math;

import 'document_typography.dart';
import 'form_field_detector.dart'
    show FormFieldCandidate, FormFieldDetector, FormFieldKind;
import 'form_field_mask.dart' show FieldSurface, FormFieldMask;
import 'geometry_detector.dart' show DisplayRect;

export 'form_field_mask.dart' show FieldSurface, MaskRegion;

/// Robust statistics of one 1-D size cluster.
final class SizeCluster {
  /// Creates a cluster summary.
  const SizeCluster({
    required this.count,
    required this.median,
    required this.q1,
    required this.q3,
    required this.mad,
    required this.min,
    required this.max,
  });

  /// Number of observations.
  final int count;

  /// Median.
  final double median;

  /// Lower quartile (linear interpolation).
  final double q1;

  /// Upper quartile (linear interpolation).
  final double q3;

  /// Median absolute deviation from [median].
  final double mad;

  /// Smallest observation.
  final double min;

  /// Largest observation.
  final double max;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'count': count,
    'median': median,
    'q1': q1,
    'q3': q3,
    'mad': mad,
    'min': min,
    'max': max,
  };
}

/// One detected row and its members.
final class LayoutRow {
  /// Creates a row.
  const LayoutRow({
    required this.top,
    required this.bottom,
    required this.fieldIds,
  });

  /// Median top edge, display points (unrounded statistic).
  final double top;

  /// Median bottom edge, display points (unrounded statistic).
  final double bottom;

  /// Member ids in reading order.
  final List<String> fieldIds;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'top': top,
    'bottom': bottom,
    'fieldIds': fieldIds,
  };
}

/// One detected column and its members.
final class LayoutColumn {
  /// Creates a column.
  const LayoutColumn({
    required this.left,
    required this.right,
    required this.fieldIds,
  });

  /// Median left edge, display points (unrounded statistic).
  final double left;

  /// Median right edge, display points (unrounded statistic).
  final double right;

  /// Member ids in reading order.
  final List<String> fieldIds;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'left': left,
    'right': right,
    'fieldIds': fieldIds,
  };
}

/// One horizontal section of rows.
final class LayoutSection {
  /// Creates a section.
  const LayoutSection({
    required this.index,
    required this.top,
    required this.bottom,
    required this.rowIndices,
    required this.repeated,
  });

  /// Zero-based section index in top-to-bottom order.
  final int index;

  /// Top edge, display points.
  final double top;

  /// Bottom edge, display points.
  final double bottom;

  /// Row indices belonging to this section.
  final List<int> rowIndices;

  /// Whether a prior section carries the same geometric signature.
  final bool repeated;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    'top': top,
    'bottom': bottom,
    'rowIndices': rowIndices,
    'repeated': repeated,
  };
}

/// What produced a writing line (FEX-DE-03 reconstruction).
enum WritingLineSource { rule, row, mixed }

/// One writing baseline (FEX-DE-03 populates; FEX-DE-02 emits none).
final class WritingLine {
  /// Creates a writing line.
  const WritingLine({
    required this.y,
    required this.left,
    required this.right,
    required this.fieldIds,
    required this.source,
  });

  /// Display-space baseline in points.
  final double y;

  /// Left extent; never adjusted into ink.
  final double left;

  /// Right extent; never adjusted into ink.
  final double right;

  /// Member ids in reading order.
  final List<String> fieldIds;

  /// Producing evidence.
  final WritingLineSource source;
}

/// The kind of one layout group.
enum LayoutGroupKind {
  fieldRow,
  fieldColumn,
  checkboxRow,
  checkboxColumn,
  table,
  characterCellRow,
  section,
  repeatedSection,
  signatureArea,
}

/// One deterministic layout group.
final class LayoutGroup {
  /// Creates a group.
  const LayoutGroup({
    required this.id,
    required this.kind,
    required this.fieldIds,
    required this.bounds,
    required this.evidence,
  });

  /// Stable id `lg_p<page>_<ordinal>`.
  final String id;

  /// Group kind.
  final LayoutGroupKind kind;

  /// Member ids in reading order.
  final List<String> fieldIds;

  /// Bounding rectangle, rounded to 1/8 pt.
  final DisplayRect bounds;

  /// Content-free evidence: counts, medians, surface names. Never label text.
  final Map<String, Object?> evidence;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.name,
    'fieldIds': fieldIds,
    'bounds': <String, double>{
      'x': bounds.x,
      'y': bounds.y,
      'width': bounds.width,
      'height': bounds.height,
    },
    'evidence': evidence,
  };
}

/// Measured layout raster: column/row edges and cells (not pixels).
final class LayoutRaster {
  /// Creates a layout raster.
  const LayoutRaster({
    required this.columnEdges,
    required this.rowEdges,
    required this.cells,
  });

  /// Column edges (left, right per column), 1/8 pt.
  final List<double> columnEdges;

  /// Row edges (top, bottom per row), 1/8 pt.
  final List<double> rowEdges;

  /// Row/column intersections that carry a member, 1/8 pt.
  final List<DisplayRect> cells;

  /// A report-ready summary.
  Map<String, Object?> toJson() => <String, Object?>{
    'columnEdges': columnEdges,
    'rowEdges': rowEdges,
    'cells': <Map<String, double>>[
      for (final DisplayRect cell in cells)
        <String, double>{
          'x': cell.x,
          'y': cell.y,
          'width': cell.width,
          'height': cell.height,
        },
    ],
  };
}

/// The measured geometric norm profile of one page.
final class LayoutProfile {
  const LayoutProfile._({
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.marginLeftPt,
    required this.marginTopPt,
    required this.marginRightPt,
    required this.marginBottomPt,
    required this.heightClusters,
    required this.widthClusters,
    required this.rows,
    required this.columns,
    required this.sections,
    required this.writingLines,
    required this.groups,
    required this.raster,
  });

  /// A4 derived nominal width in points (ISO 216, diagnostic only).
  static const double a4WidthPt = 595.2756;

  /// A4 derived nominal height in points (ISO 216, diagnostic only).
  static const double a4HeightPt = 841.8898;

  /// Page width in display points.
  final double pageWidthPt;

  /// Page height in display points.
  final double pageHeightPt;

  /// Measured left margin in points (mask ink bounding box).
  final double marginLeftPt;

  /// Measured top margin in points.
  final double marginTopPt;

  /// Measured right margin in points.
  final double marginRightPt;

  /// Measured bottom margin in points.
  final double marginBottomPt;

  /// Candidate-height size clusters (multiple modes allowed).
  final List<SizeCluster> heightClusters;

  /// Candidate-width size clusters.
  final List<SizeCluster> widthClusters;

  /// Rows sorted by top.
  final List<LayoutRow> rows;

  /// Columns sorted by left.
  final List<LayoutColumn> columns;

  /// Sections sorted by top.
  final List<LayoutSection> sections;

  /// Writing lines (FEX-DE-03; empty in FEX-DE-02).
  final List<WritingLine> writingLines;

  /// Layout groups in deterministic order.
  final List<LayoutGroup> groups;

  /// Measured row/column raster, or `null` when no rows or columns exist.
  final LayoutRaster? raster;

  /// Soft diagnostic: page-format similarity to A4, 0..1, never a gate.
  double get a4Similarity {
    final double widthTerm = 1 - (pageWidthPt - a4WidthPt).abs() / a4WidthPt;
    final double heightTerm =
        1 - (pageHeightPt - a4HeightPt).abs() / a4HeightPt;
    return (0.5 * (widthTerm + heightTerm)).clamp(0.0, 1.0).toDouble();
  }

  /// Measures the profile. Pure: no I/O, no clock, no OCR text.
  ///
  /// [mask] is optional margin evidence; when omitted the candidate bounding
  /// box supplies the document extent. [typography] is the T02 estimate; when
  /// omitted the fallback scale and a 1 pt alignment band are used.
  static LayoutProfile measure({
    required List<FormFieldCandidate> candidates,
    required double pageWidthPt,
    required double pageHeightPt,
    DocumentTypography? typography,
    FormFieldMask? mask,
  }) {
    if (!pageWidthPt.isFinite || pageWidthPt <= 0) {
      throw ArgumentError.value(pageWidthPt, 'pageWidthPt', 'must be > 0');
    }
    if (!pageHeightPt.isFinite || pageHeightPt <= 0) {
      throw ArgumentError.value(pageHeightPt, 'pageHeightPt', 'must be > 0');
    }
    final DocumentTypography scale = typography ?? DocumentTypography.fallback;
    final double tolerancePt = typography == null
        ? 1.0
        : (scale.lineHeightPt * DocumentTypography.rowToleranceFactor)
              .clamp(1.0, 3.0)
              .toDouble();
    final double rowBandPt = math.max(tolerancePt, 0.5 * scale.lineHeightPt);

    final List<FormFieldCandidate> ordered = List<FormFieldCandidate>.of(
      candidates,
    )..sort(_compareCandidates);
    final _Margins margins = _measureMargins(
      ordered: ordered,
      mask: mask,
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
    );

    final _Clusters heights = _cluster(
      <double>[
        for (final FormFieldCandidate candidate in ordered)
          candidate.rect.height,
      ]..sort(),
      tolerancePt,
    );
    final _Clusters widths = _cluster(
      <double>[
        for (final FormFieldCandidate candidate in ordered)
          candidate.rect.width,
      ]..sort(),
      tolerancePt,
    );

    final List<_RowBand> rowBands = _buildRows(ordered, rowBandPt: rowBandPt);
    final List<_ColumnBand> columnBands = _buildColumns(
      ordered,
      tolerancePt: tolerancePt,
    );

    final List<_SectionBand> sectionBands = _buildSections(
      rowBands,
      lineHeightPt: scale.lineHeightPt,
    );
    _markRepeatedSections(sectionBands);

    final List<LayoutGroup> groups = <LayoutGroup>[];
    final int pageIndex = ordered.isEmpty ? 0 : ordered.first.pageIndex;
    // A wide vertical band with no candidate coverage spanning several rows is
    // a column gutter, not a gap between fields of one row. Rows, tables and
    // character-cell rows are segmented at gutters so two independent columns
    // never merge into one group; no field is moved or rejected.
    final List<double> gutters = _gutterCenters(
      columnBands,
      scale.lineHeightPt,
    );

    for (int i = 0; i < rowBands.length; i++) {
      final _RowBand row = rowBands[i];
      for (final List<FormFieldCandidate> segment in _rowSegments(
        row.members,
        gutters,
      )) {
        if (segment.length < 2) {
          continue;
        }
        final bool allCheckbox = segment.every(
          (FormFieldCandidate candidate) =>
              candidate.kind == FormFieldKind.checkbox,
        );
        groups.add(
          LayoutGroup(
            id: '',
            kind: allCheckbox
                ? LayoutGroupKind.checkboxRow
                : LayoutGroupKind.fieldRow,
            fieldIds: _idsInReadingOrder(segment),
            bounds: _roundedBounds(segment),
            evidence: <String, Object?>{'fieldCount': segment.length},
          ),
        );
      }
    }
    for (final _ColumnBand column in columnBands) {
      final bool allCheckbox = column.members.every(
        (FormFieldCandidate candidate) =>
            candidate.kind == FormFieldKind.checkbox,
      );
      groups.add(
        LayoutGroup(
          id: '',
          kind: allCheckbox
              ? LayoutGroupKind.checkboxColumn
              : LayoutGroupKind.fieldColumn,
          fieldIds: _idsInReadingOrder(column.members),
          bounds: _roundedBounds(column.members),
          evidence: <String, Object?>{'fieldCount': column.members.length},
        ),
      );
    }

    final List<_TableRun> tables = _findTables(rowBands, gutters);
    for (final _TableRun table in tables) {
      final List<FormFieldCandidate> members = <FormFieldCandidate>[
        for (final List<FormFieldCandidate> row in table.rows) ...row,
      ];
      final List<double> cellWidths = <double>[
        for (final List<FormFieldCandidate> row in table.rows)
          for (final FormFieldCandidate candidate in row) candidate.rect.width,
      ]..sort();
      final double medianCellWidth = _quantile(cellWidths, 0.5);
      final List<double> rowHeights = <double>[
        for (final List<FormFieldCandidate> row in table.rows)
          _verticalSpan(row),
      ]..sort();
      groups.add(
        LayoutGroup(
          id: '',
          kind: LayoutGroupKind.table,
          fieldIds: _idsInReadingOrder(members),
          bounds: _roundedBounds(members),
          evidence: <String, Object?>{
            'rows': table.rows.length,
            'columns': table.columnCount,
            'medianCellWidthPt': medianCellWidth,
            'medianRowHeightPt': _quantile(rowHeights, 0.5),
          },
        ),
      );
      // A character-cell row is a table row of narrow, multiple cells. The
      // cells stay individual candidates; they are never merged.
      for (final List<FormFieldCandidate> row in table.rows) {
        if (row.length < 3) {
          continue;
        }
        final List<double> widths = <double>[
          for (final FormFieldCandidate candidate in row) candidate.rect.width,
        ]..sort();
        final double rowMedianWidth = _quantile(widths, 0.5);
        if (rowMedianWidth > 4 * scale.charAdvancePt) {
          continue;
        }
        groups.add(
          LayoutGroup(
            id: '',
            kind: LayoutGroupKind.characterCellRow,
            fieldIds: _idsInReadingOrder(row),
            bounds: _roundedBounds(row),
            evidence: <String, Object?>{
              'cells': row.length,
              'medianCellWidthPt': rowMedianWidth,
              'charAdvancePt': scale.charAdvancePt,
            },
          ),
        );
      }
    }

    for (final _SectionBand section in sectionBands) {
      final List<FormFieldCandidate> members = <FormFieldCandidate>[
        for (final _RowBand row in section.rows) ...row.members,
      ];
      if (members.isEmpty) {
        continue;
      }
      groups.add(
        LayoutGroup(
          id: '',
          kind: LayoutGroupKind.section,
          fieldIds: _idsInReadingOrder(members),
          bounds: _roundedBounds(members),
          evidence: <String, Object?>{'rowCount': section.rows.length},
        ),
      );
      if (section.repeated) {
        groups.add(
          LayoutGroup(
            id: '',
            kind: LayoutGroupKind.repeatedSection,
            fieldIds: _idsInReadingOrder(members),
            bounds: _roundedBounds(members),
            evidence: <String, Object?>{
              'rowCount': section.rows.length,
              'templateIndex': section.templateIndex,
            },
          ),
        );
      }
    }

    for (final FormFieldCandidate candidate in ordered) {
      final bool caption = candidate.surface == FieldSurface.bottomCaption;
      final bool band =
          (candidate.surface == FieldSurface.underlineBand ||
              candidate.surface == FieldSurface.whitespaceBand) &&
          candidate.rect.height >= 2 * scale.lineHeightPt &&
          candidate.rect.width >= 80;
      if (!caption && !band) {
        continue;
      }
      groups.add(
        LayoutGroup(
          id: '',
          kind: LayoutGroupKind.signatureArea,
          fieldIds: <String>[candidate.id],
          bounds: _roundedRect(candidate.rect),
          evidence: <String, Object?>{'surface': candidate.surface.name},
        ),
      );
    }

    groups.sort(_compareGroups);
    final List<LayoutGroup> identified = <LayoutGroup>[
      for (int i = 0; i < groups.length; i++)
        LayoutGroup(
          id: 'lg_p${pageIndex}_${(i + 1).toString().padLeft(4, '0')}',
          kind: groups[i].kind,
          fieldIds: groups[i].fieldIds,
          bounds: groups[i].bounds,
          evidence: groups[i].evidence,
        ),
    ];

    final LayoutRaster? raster = _buildRaster(rowBands, columnBands);

    return LayoutProfile._(
      pageWidthPt: pageWidthPt,
      pageHeightPt: pageHeightPt,
      marginLeftPt: margins.left,
      marginTopPt: margins.top,
      marginRightPt: margins.right,
      marginBottomPt: margins.bottom,
      heightClusters: <SizeCluster>[
        for (final _ValueCluster cluster in heights.clusters) cluster.stats,
      ],
      widthClusters: <SizeCluster>[
        for (final _ValueCluster cluster in widths.clusters) cluster.stats,
      ],
      rows: <LayoutRow>[
        for (final _RowBand row in rowBands)
          LayoutRow(
            top: row.top,
            bottom: row.bottom,
            fieldIds: _idsInReadingOrder(row.members),
          ),
      ],
      columns: <LayoutColumn>[
        for (final _ColumnBand column in columnBands)
          LayoutColumn(
            left: column.left,
            right: column.right,
            fieldIds: _idsInReadingOrder(column.members),
          ),
      ],
      sections: <LayoutSection>[
        for (final _SectionBand section in sectionBands)
          LayoutSection(
            index: section.index,
            top: section.top,
            bottom: section.bottom,
            rowIndices: <int>[
              for (final _RowBand row in section.rows) row.index,
            ],
            repeated: section.repeated,
          ),
      ],
      writingLines: const <WritingLine>[],
      groups: identified,
      raster: raster,
    );
  }

  /// A report-ready summary (ids, numbers and group kinds; no label text).
  Map<String, Object?> toJson() => <String, Object?>{
    'pageSizePt': <String, double>{
      'width': pageWidthPt,
      'height': pageHeightPt,
    },
    'a4': <String, Object?>{
      'widthDeltaPt': pageWidthPt - a4WidthPt,
      'heightDeltaPt': pageHeightPt - a4HeightPt,
      'similarity': a4Similarity,
    },
    'marginsPt': <String, double>{
      'left': marginLeftPt,
      'top': marginTopPt,
      'right': marginRightPt,
      'bottom': marginBottomPt,
    },
    'heightClusters': <Map<String, Object?>>[
      for (final SizeCluster cluster in heightClusters) cluster.toJson(),
    ],
    'widthClusters': <Map<String, Object?>>[
      for (final SizeCluster cluster in widthClusters) cluster.toJson(),
    ],
    'rows': <Map<String, Object?>>[
      for (final LayoutRow row in rows) row.toJson(),
    ],
    'columns': <Map<String, Object?>>[
      for (final LayoutColumn column in columns) column.toJson(),
    ],
    'sections': <Map<String, Object?>>[
      for (final LayoutSection section in sections) section.toJson(),
    ],
    'writingLines': <Map<String, Object?>>[
      for (final WritingLine line in writingLines)
        <String, Object?>{
          'y': line.y,
          'left': line.left,
          'right': line.right,
          'fieldIds': line.fieldIds,
          'source': line.source.name,
        },
    ],
    'groups': <Map<String, Object?>>[
      for (final LayoutGroup group in groups) group.toJson(),
    ],
    if (raster != null) 'raster': raster!.toJson(),
  };
}

// ---------------------------------------------------------------------------
// Measurement internals
// ---------------------------------------------------------------------------

final class _Margins {
  const _Margins(this.left, this.top, this.right, this.bottom);

  final double left;
  final double top;
  final double right;
  final double bottom;
}

final class _Clusters {
  const _Clusters(this.clusters);

  final List<_ValueCluster> clusters;
}

final class _ValueCluster {
  const _ValueCluster(this.stats);

  final SizeCluster stats;
}

int _compareCandidates(FormFieldCandidate first, FormFieldCandidate second) {
  int comparison = first.rect.y.compareTo(second.rect.y);
  if (comparison != 0) {
    return comparison;
  }
  comparison = first.rect.x.compareTo(second.rect.x);
  if (comparison != 0) {
    return comparison;
  }
  comparison = first.rect.width.compareTo(second.rect.width);
  if (comparison != 0) {
    return comparison;
  }
  comparison = first.rect.height.compareTo(second.rect.height);
  if (comparison != 0) {
    return comparison;
  }
  return first.id.compareTo(second.id);
}

int _compareGroups(LayoutGroup first, LayoutGroup second) {
  int comparison = first.kind.index.compareTo(second.kind.index);
  if (comparison != 0) {
    return comparison;
  }
  comparison = first.bounds.y.compareTo(second.bounds.y);
  if (comparison != 0) {
    return comparison;
  }
  comparison = first.bounds.x.compareTo(second.bounds.x);
  if (comparison != 0) {
    return comparison;
  }
  final int shared = math.min(first.fieldIds.length, second.fieldIds.length);
  for (int i = 0; i < shared; i++) {
    comparison = first.fieldIds[i].compareTo(second.fieldIds[i]);
    if (comparison != 0) {
      return comparison;
    }
  }
  return first.fieldIds.length.compareTo(second.fieldIds.length);
}

_Margins _measureMargins({
  required List<FormFieldCandidate> ordered,
  required FormFieldMask? mask,
  required double pageWidthPt,
  required double pageHeightPt,
}) {
  double? minX;
  double? minY;
  double? maxX;
  double? maxY;
  if (mask != null) {
    final int width = mask.widthPx;
    final int height = mask.heightPx;
    final double scaleX = pageWidthPt / width;
    final double scaleY = pageHeightPt / height;
    for (int y = 0; y < height; y++) {
      final int row = y * width;
      for (int x = 0; x < width; x++) {
        if (mask.inkPixels[row + x] == 0) {
          continue;
        }
        final double xPt = x * scaleX;
        final double yPt = y * scaleY;
        if (minX == null || xPt < minX) {
          minX = xPt;
        }
        if (minY == null || yPt < minY) {
          minY = yPt;
        }
        final double rightPt = (x + 1) * scaleX;
        final double bottomPt = (y + 1) * scaleY;
        if (maxX == null || rightPt > maxX) {
          maxX = rightPt;
        }
        if (maxY == null || bottomPt > maxY) {
          maxY = bottomPt;
        }
      }
    }
  }
  // A coloured form can carry no dark-ink pixels (white fields on a coloured
  // background); fall back to the candidate extent so margins stay measured
  // from the document's own content instead of a nominal page.
  if (minX == null) {
    for (final FormFieldCandidate candidate in ordered) {
      final DisplayRect rect = candidate.rect;
      if (minX == null || rect.x < minX) {
        minX = rect.x;
      }
      if (minY == null || rect.y < minY) {
        minY = rect.y;
      }
      final double right = rect.x + rect.width;
      final double bottom = rect.y + rect.height;
      if (maxX == null || right > maxX) {
        maxX = right;
      }
      if (maxY == null || bottom > maxY) {
        maxY = bottom;
      }
    }
  }
  if (minX == null) {
    return const _Margins(0, 0, 0, 0);
  }
  return _Margins(
    math.max(0.0, minX),
    math.max(0.0, minY!),
    math.max(0.0, pageWidthPt - maxX!),
    math.max(0.0, pageHeightPt - maxY!),
  );
}

_Clusters _cluster(List<double> sorted, double tolerancePt) {
  final List<_ValueCluster> clusters = <_ValueCluster>[];
  if (sorted.isEmpty) {
    return const _Clusters(<_ValueCluster>[]);
  }
  void split(int start, int end) {
    final int count = end - start;
    if (count <= 1) {
      clusters.add(_ValueCluster(_stats(sorted, start, end)));
      return;
    }
    final double median = _quantileRange(sorted, start, end, 0.5);
    final double spread = sorted[end - 1] - sorted[start];
    final double spreadLimit = math.max(0.2 * median, tolerancePt);
    if (spread <= spreadLimit) {
      clusters.add(_ValueCluster(_stats(sorted, start, end)));
      return;
    }
    int splitAt = -1;
    double largestGap = 0;
    for (int i = start; i < end - 1; i++) {
      final double gap = sorted[i + 1] - sorted[i];
      if (gap <= 0 || gap <= largestGap) {
        continue;
      }
      final double lowerMedian = _quantileRange(sorted, start, i + 1, 0.5);
      // ±20 % group-size variation is a search window, not a hard gate.
      final double threshold = math.max(tolerancePt, 0.2 * lowerMedian);
      if (gap > threshold) {
        largestGap = gap;
        splitAt = i;
      }
    }
    if (splitAt < 0) {
      clusters.add(_ValueCluster(_stats(sorted, start, end)));
      return;
    }
    split(start, splitAt + 1);
    split(splitAt + 1, end);
  }

  split(0, sorted.length);
  return _Clusters(clusters);
}

SizeCluster _stats(List<double> sorted, int start, int end) {
  final double median = _quantileRange(sorted, start, end, 0.5);
  final List<double> deviations = <double>[
    for (int i = start; i < end; i++) (sorted[i] - median).abs(),
  ]..sort();
  return SizeCluster(
    count: end - start,
    median: median,
    q1: _quantileRange(sorted, start, end, 0.25),
    q3: _quantileRange(sorted, start, end, 0.75),
    mad: _quantileRange(deviations, 0, deviations.length, 0.5),
    min: sorted[start],
    max: sorted[end - 1],
  );
}

double _quantileRange(List<double> sorted, int start, int end, double p) {
  final int count = end - start;
  if (count == 1) {
    return sorted[start];
  }
  final double position = p * (count - 1);
  final int lower = position.floor();
  final int upper = position.ceil();
  if (lower == upper) {
    return sorted[start + lower];
  }
  final double fraction = position - lower;
  return sorted[start + lower] +
      (sorted[start + upper] - sorted[start + lower]) * fraction;
}

double _quantile(List<double> sorted, double p) =>
    _quantileRange(sorted, 0, sorted.length, p);

final class _RowBand {
  _RowBand(FormFieldCandidate first) : members = <FormFieldCandidate>[first] {
    _refresh();
  }

  final List<FormFieldCandidate> members;
  double top = 0;
  double bottom = 0;
  int index = 0;

  double get height => bottom - top;

  void add(FormFieldCandidate candidate) {
    members.add(candidate);
    _refresh();
  }

  void _refresh() {
    final List<double> tops = <double>[
      for (final FormFieldCandidate candidate in members) candidate.rect.y,
    ]..sort();
    final List<double> bottoms = <double>[
      for (final FormFieldCandidate candidate in members)
        candidate.rect.y + candidate.rect.height,
    ]..sort();
    top = _quantile(tops, 0.5);
    bottom = _quantile(bottoms, 0.5);
  }
}

List<_RowBand> _buildRows(
  List<FormFieldCandidate> ordered, {
  required double rowBandPt,
}) {
  final List<_RowBand> rows = <_RowBand>[];
  for (final FormFieldCandidate candidate in ordered) {
    _RowBand? best;
    double bestOverlap = 0;
    for (final _RowBand row in rows) {
      final double overlap =
          math.min(candidate.rect.y + candidate.rect.height, row.bottom) -
          math.max(candidate.rect.y, row.top);
      final double minimum = 0.5 * math.min(candidate.rect.height, row.height);
      if (overlap < minimum) {
        continue;
      }
      if ((candidate.rect.y - row.top).abs() > rowBandPt) {
        continue;
      }
      // Strictly larger overlap wins; ties keep the earlier (higher) row.
      if (overlap > bestOverlap) {
        best = row;
        bestOverlap = overlap;
      }
    }
    if (best == null) {
      rows.add(_RowBand(candidate));
    } else {
      best.add(candidate);
    }
  }
  rows.sort((_RowBand first, _RowBand second) {
    final int byTop = first.top.compareTo(second.top);
    if (byTop != 0) {
      return byTop;
    }
    final int byLeft = _leftmost(first.members)
        .compareTo(_leftmost(second.members));
    return byLeft;
  });
  for (int i = 0; i < rows.length; i++) {
    rows[i].index = i;
  }
  return rows;
}

double _leftmost(List<FormFieldCandidate> members) {
  double value = double.infinity;
  for (final FormFieldCandidate candidate in members) {
    if (candidate.rect.x < value) {
      value = candidate.rect.x;
    }
  }
  return value;
}

final class _ColumnBand {
  const _ColumnBand({
    required this.left,
    required this.right,
    required this.members,
  });

  final double left;
  final double right;
  final List<FormFieldCandidate> members;
}

List<_ColumnBand> _buildColumns(
  List<FormFieldCandidate> ordered, {
  required double tolerancePt,
}) {
  final List<int> byLeft = <int>[for (int i = 0; i < ordered.length; i++) i]
    ..sort((int first, int second) {
      final int byX = ordered[first].rect.x.compareTo(ordered[second].rect.x);
      if (byX != 0) {
        return byX;
      }
      return ordered[first].id.compareTo(ordered[second].id);
    });
  final List<double> lefts = <double>[
    for (final int index in byLeft) ordered[index].rect.x,
  ];
  final _Clusters clusters = _cluster(lefts, tolerancePt);
  final List<_ColumnBand> columns = <_ColumnBand>[];
  int start = 0;
  for (final _ValueCluster cluster in clusters.clusters) {
    final int end = start + cluster.stats.count;
    final List<FormFieldCandidate> candidates = <FormFieldCandidate>[
      for (int i = start; i < end; i++) ordered[byLeft[i]],
    ];
    if (candidates.length >= 2) {
      final List<double> candidateLefts = <double>[
        for (final FormFieldCandidate candidate in candidates) candidate.rect.x,
      ]..sort();
      final List<double> candidateRights = <double>[
        for (final FormFieldCandidate candidate in candidates)
          candidate.rect.x + candidate.rect.width,
      ]..sort();
      final double left = _quantile(candidateLefts, 0.5);
      final double right = _quantile(candidateRights, 0.5);
      final double columnWidth = right - left;
      final List<FormFieldCandidate> kept = <FormFieldCandidate>[];
      for (final FormFieldCandidate candidate in candidates) {
        final double overlap =
            math.min(candidate.rect.x + candidate.rect.width, right) -
            math.max(candidate.rect.x, left);
        if (overlap >= 0.5 * math.min(candidate.rect.width, columnWidth)) {
          kept.add(candidate);
        }
      }
      if (kept.length >= 2) {
        columns.add(
          _ColumnBand(left: left, right: right, members: _sortMembers(kept)),
        );
      }
    }
    start = end;
  }
  columns.sort((_ColumnBand first, _ColumnBand second) {
    final int byLeft = first.left.compareTo(second.left);
    if (byLeft != 0) {
      return byLeft;
    }
    return first.right.compareTo(second.right);
  });
  return columns;
}

List<FormFieldCandidate> _sortMembers(List<FormFieldCandidate> members) {
  final List<FormFieldCandidate> sorted = List<FormFieldCandidate>.of(members)
    ..sort(_compareCandidates);
  return sorted;
}

final class _SectionBand {
  _SectionBand({required this.index, required this.rows});

  final int index;
  final List<_RowBand> rows;
  bool repeated = false;
  int? templateIndex;

  double get top => rows.first.top;
  double get bottom => rows.last.bottom;
}

List<_SectionBand> _buildSections(
  List<_RowBand> rows, {
  required double lineHeightPt,
}) {
  if (rows.isEmpty) {
    return const <_SectionBand>[];
  }
  if (rows.length < 3) {
    return <_SectionBand>[
      _SectionBand(index: 0, rows: List<_RowBand>.of(rows)),
    ];
  }
  final List<double> positiveGaps = <double>[];
  for (int i = 0; i + 1 < rows.length; i++) {
    final double gap = rows[i + 1].top - rows[i].bottom;
    if (gap > 0) {
      positiveGaps.add(gap);
    }
  }
  positiveGaps.sort();
  final double medianGap = positiveGaps.isEmpty
      ? 0
      : _quantile(positiveGaps, 0.5);
  final double breakGap = math.max(2 * medianGap, 1.5 * lineHeightPt);
  final List<_SectionBand> sections = <_SectionBand>[];
  List<_RowBand> current = <_RowBand>[rows.first];
  for (int i = 0; i + 1 < rows.length; i++) {
    final double gap = rows[i + 1].top - rows[i].bottom;
    if (gap > breakGap) {
      sections.add(_SectionBand(index: sections.length, rows: current));
      current = <_RowBand>[rows[i + 1]];
    } else {
      current.add(rows[i + 1]);
    }
  }
  sections.add(_SectionBand(index: sections.length, rows: current));
  return sections;
}

void _markRepeatedSections(List<_SectionBand> sections) {
  final List<List<_SectionSignatureMember>> signatures =
      <List<_SectionSignatureMember>>[];
  for (final _SectionBand section in sections) {
    final double sectionLeft = _leftmost(<FormFieldCandidate>[
      for (final _RowBand row in section.rows) ...row.members,
    ]);
    signatures.add(<_SectionSignatureMember>[
      for (final _RowBand row in section.rows)
        for (final FormFieldCandidate candidate in row.members)
          _SectionSignatureMember(
            relativeX: _roundPoint(candidate.rect.x - sectionLeft),
            width: _roundPoint(candidate.rect.width),
            height: _roundPoint(candidate.rect.height),
            kind: candidate.kind,
          ),
    ]);
  }
  for (int i = 0; i < sections.length; i++) {
    for (int j = 0; j < i; j++) {
      if (_sectionsMatch(signatures[i], signatures[j])) {
        sections[i].repeated = true;
        sections[i].templateIndex = sections[j].index;
        sections[j].repeated = true;
        break;
      }
    }
  }
}

/// Rounds a section-signature value to the nearest point.
double _roundPoint(double value) => value.roundToDouble();

final class _SectionSignatureMember {
  const _SectionSignatureMember({
    required this.relativeX,
    required this.width,
    required this.height,
    required this.kind,
  });

  final double relativeX;
  final double width;
  final double height;
  final FormFieldKind kind;
}

bool _sectionsMatch(
  List<_SectionSignatureMember> first,
  List<_SectionSignatureMember> second,
) {
  if (first.length != second.length) {
    return false;
  }
  for (int i = 0; i < first.length; i++) {
    final _SectionSignatureMember a = first[i];
    final _SectionSignatureMember b = second[i];
    if (a.kind != b.kind) {
      return false;
    }
    if (!_withinVariation(a.relativeX, b.relativeX) ||
        !_withinVariation(a.width, b.width) ||
        !_withinVariation(a.height, b.height)) {
      return false;
    }
  }
  return true;
}

bool _withinVariation(double first, double second) {
  final double reference = math.max(first.abs(), second.abs());
  if (reference == 0) {
    return true;
  }
  return (first - second).abs() <= 0.2 * reference;
}

final class _TableRun {
  const _TableRun({required this.rows, required this.columnCount});

  /// One member list per table row, in reading order.
  final List<List<FormFieldCandidate>> rows;
  final int columnCount;
}

/// Vertical gutter centres between independent columns.
///
/// A boundary is a gutter when its gap exceeds both 1.5 line heights and twice
/// the median of the *other* column gaps. A regular field pitch (several equal
/// gaps) is therefore a row, not a gutter; one lone wide boundary separating
/// two aligned columns is a gutter.
List<double> _gutterCenters(List<_ColumnBand> columns, double lineHeightPt) {
  if (columns.length < 2) {
    return const <double>[];
  }
  final List<double> gaps = <double>[
    for (int i = 0; i + 1 < columns.length; i++)
      columns[i + 1].left - columns[i].right,
  ];
  final List<double> gutters = <double>[];
  for (int i = 0; i < gaps.length; i++) {
    if (gaps[i] <= 0) {
      continue;
    }
    final List<double> others = <double>[
      for (int j = 0; j < gaps.length; j++)
        if (j != i && gaps[j] > 0) gaps[j],
    ]..sort();
    final double otherMedian = others.isEmpty ? 0 : _quantile(others, 0.5);
    final double threshold = math.max(1.5 * lineHeightPt, 2 * otherMedian);
    if (gaps[i] > threshold) {
      gutters.add((columns[i].right + columns[i + 1].left) / 2);
    }
  }
  return gutters;
}

/// Splits one row's members at gutter centres, left to right.
List<List<FormFieldCandidate>> _rowSegments(
  List<FormFieldCandidate> members,
  List<double> gutters,
) {
  if (gutters.isEmpty || members.length < 2) {
    return <List<FormFieldCandidate>>[_sortMembers(members)];
  }
  final List<FormFieldCandidate> sorted = _sortMembers(members);
  final List<List<FormFieldCandidate>> segments = <List<FormFieldCandidate>>[];
  int segment = -1;
  double? previousCenter;
  for (final FormFieldCandidate candidate in sorted) {
    final double center = candidate.rect.x + candidate.rect.width / 2;
    if (previousCenter == null) {
      segment = 0;
      segments.add(<FormFieldCandidate>[candidate]);
    } else {
      bool crossed = false;
      for (final double gutter in gutters) {
        if (previousCenter < gutter && center >= gutter) {
          crossed = true;
          break;
        }
      }
      if (crossed) {
        segment++;
        segments.add(<FormFieldCandidate>[candidate]);
      } else {
        segments[segment].add(candidate);
      }
    }
    previousCenter = center;
  }
  return segments;
}

double _verticalSpan(List<FormFieldCandidate> members) {
  double top = double.infinity;
  double bottom = double.negativeInfinity;
  for (final FormFieldCandidate candidate in members) {
    if (candidate.rect.y < top) {
      top = candidate.rect.y;
    }
    final double candidateBottom = candidate.rect.y + candidate.rect.height;
    if (candidateBottom > bottom) {
      bottom = candidateBottom;
    }
  }
  return bottom - top;
}

List<_TableRun> _findTables(List<_RowBand> rows, List<double> gutters) {
  final List<List<List<FormFieldCandidate>>> segments =
      <List<List<FormFieldCandidate>>>[
        for (final _RowBand row in rows) _rowSegments(row.members, gutters),
      ];
  final List<_TableRun> runs = <_TableRun>[];
  int start = 0;
  while (start < rows.length) {
    int end = start;
    while (end + 1 < rows.length &&
        _rowsTableCompatible(segments[end], segments[end + 1])) {
      end++;
    }
    if (end > start) {
      final int segmentCount = segments[start].length;
      for (int segment = 0; segment < segmentCount; segment++) {
        final List<List<FormFieldCandidate>> runRows =
            <List<FormFieldCandidate>>[
              for (int i = start; i <= end; i++) segments[i][segment],
            ];
        final int columnCount = runRows.first.length;
        if (_tableRunUniform(runRows, columnCount)) {
          runs.add(_TableRun(rows: runRows, columnCount: columnCount));
        }
      }
      start = end + 1;
    } else {
      start++;
    }
  }
  return runs;
}

bool _rowsTableCompatible(
  List<List<FormFieldCandidate>> first,
  List<List<FormFieldCandidate>> second,
) {
  if (first.length != second.length) {
    return false;
  }
  for (int segment = 0; segment < first.length; segment++) {
    final List<FormFieldCandidate> a = first[segment];
    final List<FormFieldCandidate> b = second[segment];
    final int count = a.length;
    if (count < 2 || b.length != count) {
      return false;
    }
    for (int i = 0; i < count; i++) {
      final DisplayRect rectA = a[i].rect;
      final DisplayRect rectB = b[i].rect;
      final double overlap =
          math.min(rectA.x + rectA.width, rectB.x + rectB.width) -
          math.max(rectA.x, rectB.x);
      if (overlap < 0.5 * math.min(rectA.width, rectB.width)) {
        return false;
      }
    }
  }
  return true;
}

bool _tableRunUniform(List<List<FormFieldCandidate>> rows, int columnCount) {
  final List<double> rowHeights = <double>[
    for (final List<FormFieldCandidate> row in rows) _verticalSpan(row),
  ]..sort();
  final double medianRowHeight = _quantile(rowHeights, 0.5);
  for (final double height in rowHeights) {
    if (!_withinVariation(height, medianRowHeight)) {
      return false;
    }
  }
  for (int column = 0; column < columnCount; column++) {
    final List<double> widths = <double>[
      for (final List<FormFieldCandidate> row in rows) row[column].rect.width,
    ]..sort();
    final double medianWidth = _quantile(widths, 0.5);
    for (final double width in widths) {
      if (!_withinVariation(width, medianWidth)) {
        return false;
      }
    }
  }
  return true;
}

DisplayRect _roundedBounds(List<FormFieldCandidate> members) {
  double left = double.infinity;
  double top = double.infinity;
  double right = double.negativeInfinity;
  double bottom = double.negativeInfinity;
  for (final FormFieldCandidate candidate in members) {
    final DisplayRect rect = candidate.rect;
    if (rect.x < left) {
      left = rect.x;
    }
    if (rect.y < top) {
      top = rect.y;
    }
    if (rect.x + rect.width > right) {
      right = rect.x + rect.width;
    }
    if (rect.y + rect.height > bottom) {
      bottom = rect.y + rect.height;
    }
  }
  final double roundedLeft = FormFieldDetector.roundToEighth(left);
  final double roundedTop = FormFieldDetector.roundToEighth(top);
  final double roundedRight = FormFieldDetector.roundToEighth(right);
  final double roundedBottom = FormFieldDetector.roundToEighth(bottom);
  return DisplayRect(
    x: roundedLeft,
    y: roundedTop,
    width: math.max(0.125, roundedRight - roundedLeft),
    height: math.max(0.125, roundedBottom - roundedTop),
  );
}

DisplayRect _roundedRect(DisplayRect rect) {
  final double left = FormFieldDetector.roundToEighth(rect.x);
  final double top = FormFieldDetector.roundToEighth(rect.y);
  final double right = FormFieldDetector.roundToEighth(rect.x + rect.width);
  final double bottom = FormFieldDetector.roundToEighth(rect.y + rect.height);
  return DisplayRect(
    x: left,
    y: top,
    width: math.max(0.125, right - left),
    height: math.max(0.125, bottom - top),
  );
}

List<String> _idsInReadingOrder(List<FormFieldCandidate> members) {
  final List<FormFieldCandidate> sorted = _sortMembers(members);
  return <String>[
    for (final FormFieldCandidate candidate in sorted) candidate.id,
  ];
}

LayoutRaster? _buildRaster(List<_RowBand> rows, List<_ColumnBand> columns) {
  if (rows.isEmpty || columns.isEmpty) {
    return null;
  }
  final List<double> rowEdges = <double>[];
  final List<double> columnEdges = <double>[];
  for (final _RowBand row in rows) {
    rowEdges
      ..add(FormFieldDetector.roundToEighth(row.top))
      ..add(FormFieldDetector.roundToEighth(row.bottom));
  }
  for (final _ColumnBand column in columns) {
    columnEdges
      ..add(FormFieldDetector.roundToEighth(column.left))
      ..add(FormFieldDetector.roundToEighth(column.right));
  }
  final List<DisplayRect> cells = <DisplayRect>[];
  for (final _RowBand row in rows) {
    for (int c = 0; c < columns.length; c++) {
      final _ColumnBand column = columns[c];
      bool occupied = false;
      for (final FormFieldCandidate candidate in row.members) {
        final DisplayRect rect = candidate.rect;
        final double centerX = rect.x + rect.width / 2;
        if (centerX >= column.left && centerX <= column.right) {
          occupied = true;
          break;
        }
      }
      if (!occupied) {
        continue;
      }
      final double left = FormFieldDetector.roundToEighth(column.left);
      final double top = FormFieldDetector.roundToEighth(row.top);
      final double right = FormFieldDetector.roundToEighth(column.right);
      final double bottom = FormFieldDetector.roundToEighth(row.bottom);
      cells.add(
        DisplayRect(
          x: left,
          y: top,
          width: math.max(0.125, right - left),
          height: math.max(0.125, bottom - top),
        ),
      );
    }
  }
  return LayoutRaster(
    columnEdges: columnEdges,
    rowEdges: rowEdges,
    cells: cells,
  );
}
