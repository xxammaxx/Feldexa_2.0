// FEX-DE-02 host tests: the pure LayoutProfile measurement.
//
// Every test builds a deterministic synthetic page, runs the production mask
// and detector, and measures the profile from those frozen candidates. The
// profile is additive: it never moves, resizes or removes a candidate.

@TestOn('vm')
library;

import 'package:feldexa_recognition/src/document_typography.dart';
import 'package:feldexa_recognition/src/form_field_detector.dart';
import 'package:feldexa_recognition/src/form_field_mask.dart';
import 'package:feldexa_recognition/src/geometry_detector.dart'
    show DisplayRect;
import 'package:feldexa_recognition/src/layout_profile.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/synthetic_form_page.dart';

const List<int> _ocher = <int>[196, 157, 86];
const List<int> _white = <int>[255, 255, 255];

FormFieldMask _mask(SyntheticFormPage page) {
  return FormFieldMaskBuilder.build(
    rgba: page.rgba,
    widthPx: page.widthPx,
    heightPx: page.heightPx,
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    pageIndex: 0,
  );
}

List<FormFieldCandidate> _candidates(SyntheticFormPage page) {
  return FormFieldDetector.detect(_mask(page)).fields;
}

LayoutProfile _profile(
  SyntheticFormPage page, {
  DocumentTypography? typography,
}) {
  return LayoutProfile.measure(
    candidates: _candidates(page),
    pageWidthPt: page.pageWidthPt,
    pageHeightPt: page.pageHeightPt,
    typography: typography,
    mask: _mask(page),
  );
}

SyntheticFormPage _whitePage({int dpi = 200}) =>
    SyntheticFormPage(dpi: dpi, background: _ocher);

List<LayoutGroup> _groupsOf(LayoutProfile profile, LayoutGroupKind kind) =>
    profile.groups.where((LayoutGroup group) => group.kind == kind).toList();

bool _isEighth(double value) =>
    ((value * 8) - (value * 8).round()).abs() < 1e-9;

void main() {
  test('aligned row of three keeps the short field out of the row', () {
    final SyntheticFormPage page = _whitePage()
      ..fillRectPt(50, 100, 80, 18, _white)
      ..fillRectPt(160, 100, 80, 18, _white)
      ..fillRectPt(270, 100, 80, 18, _white)
      ..fillRectPt(50, 150, 60, 18, _white);
    final LayoutProfile profile = _profile(page);

    expect(profile.rows, hasLength(2));
    expect(profile.rows.first.fieldIds, hasLength(3));
    expect(profile.rows.last.fieldIds, hasLength(1));

    final List<LayoutGroup> rows = _groupsOf(profile, LayoutGroupKind.fieldRow);
    expect(rows, hasLength(1));
    expect(rows.single.fieldIds, hasLength(3));
    expect(rows.single.evidence['fieldCount'], 3);

    // Height is one mode; width has two modes (80 pt x 3, 60 pt x 1).
    expect(profile.heightClusters, hasLength(1));
    expect(profile.heightClusters.single.count, 4);
    expect(profile.heightClusters.single.median, closeTo(18, 0.5));
    expect(profile.widthClusters, hasLength(2));
    final List<int> widthCounts = <int>[
      for (final SizeCluster cluster in profile.widthClusters) cluster.count,
    ];
    expect(widthCounts, containsAll(<int>[1, 3]));

    // Measured margins come from the document extent, not a nominal page.
    expect(profile.marginLeftPt, closeTo(50, 2));
    expect(profile.marginTopPt, closeTo(100, 2));
    expect(profile.marginRightPt, closeTo(245.28, 2));
    expect(profile.marginBottomPt, closeTo(673.89, 2));
  });

  test('2x2 empty-cell grid forms one table group and keeps its cells', () {
    final SyntheticFormPage page = _whitePage()
      ..fillRectPt(50, 100, 100, 30, _white)
      ..fillRectPt(160, 100, 100, 30, _white)
      ..fillRectPt(50, 150, 100, 30, _white)
      ..fillRectPt(160, 150, 100, 30, _white);
    final LayoutProfile profile = _profile(page);

    expect(_candidates(page), hasLength(4));
    final List<LayoutGroup> tables = _groupsOf(profile, LayoutGroupKind.table);
    expect(tables, hasLength(1));
    expect(tables.single.evidence['rows'], 2);
    expect(tables.single.evidence['columns'], 2);
    expect(tables.single.fieldIds, hasLength(4));
    expect(
      tables.single.evidence['medianCellWidthPt'] as double,
      closeTo(100, 1),
    );
    expect(
      _groupsOf(profile, LayoutGroupKind.characterCellRow),
      isEmpty,
      reason: '100 pt cells are not character cells',
    );
    expect(profile.rows, hasLength(2));
    expect(profile.columns, hasLength(2));
  });

  test('character-cell rows classify narrow cells without merging them', () {
    final SyntheticFormPage page = _whitePage();
    for (final double y in <double>[100, 130]) {
      for (final double x in <double>[50, 72, 94, 116]) {
        page.fillRectPt(x, y, 10, 12, _white);
      }
    }
    final LayoutProfile profile = _profile(
      page,
      typography: DocumentTypography.fallback,
    );

    expect(_candidates(page), hasLength(8));
    final List<LayoutGroup> tables = _groupsOf(profile, LayoutGroupKind.table);
    expect(tables, hasLength(1));
    expect(tables.single.evidence['columns'], 4);
    final List<LayoutGroup> characterRows = _groupsOf(
      profile,
      LayoutGroupKind.characterCellRow,
    );
    expect(characterRows, hasLength(2));
    for (final LayoutGroup row in characterRows) {
      expect(row.evidence['cells'], 4);
      expect(row.evidence['medianCellWidthPt'] as double, closeTo(10, 1));
    }
    // Cells stay individual candidates.
    expect(_candidates(page), hasLength(8));
  });

  test('a section printed twice is marked repeated on both sections', () {
    final SyntheticFormPage page = _whitePage()
      ..fillRectPt(50, 100, 100, 18, _white)
      ..fillRectPt(50, 130, 100, 18, _white)
      ..fillRectPt(50, 300, 100, 18, _white)
      ..fillRectPt(50, 330, 100, 18, _white);
    final LayoutProfile profile = _profile(page);

    expect(profile.sections, hasLength(2));
    expect(profile.sections[0].repeated, isTrue);
    expect(profile.sections[1].repeated, isTrue);
    expect(profile.sections[0].rowIndices, <int>[0, 1]);
    expect(profile.sections[1].rowIndices, <int>[2, 3]);
    expect(_groupsOf(profile, LayoutGroupKind.repeatedSection), hasLength(2));
    expect(_groupsOf(profile, LayoutGroupKind.section), hasLength(2));
  });

  test('a single field yields no row, column or table group', () {
    final SyntheticFormPage page = _whitePage()
      ..fillRectPt(190, 148, 300, 18, _white);
    final LayoutProfile profile = _profile(page);

    expect(profile.rows, hasLength(1));
    expect(profile.columns, isEmpty);
    expect(profile.sections, hasLength(1));
    expect(_groupsOf(profile, LayoutGroupKind.fieldRow), isEmpty);
    expect(_groupsOf(profile, LayoutGroupKind.fieldColumn), isEmpty);
    expect(_groupsOf(profile, LayoutGroupKind.table), isEmpty);
    expect(profile.raster, isNull);
    expect(profile.writingLines, isEmpty);
  });

  test('two columns separated by a gutter stay two column groups', () {
    final SyntheticFormPage page = _whitePage();
    for (final double y in <double>[100, 150, 200]) {
      page
        ..fillRectPt(50, y, 100, 18, _white)
        ..fillRectPt(190, y, 100, 18, _white);
    }
    final LayoutProfile profile = _profile(page);

    expect(profile.rows, hasLength(3));
    expect(profile.columns, hasLength(2));
    expect(
      profile.columns.first.fieldIds,
      hasLength(3),
      reason: 'left column keeps its three members',
    );
    expect(_groupsOf(profile, LayoutGroupKind.fieldColumn), hasLength(2));
    expect(
      _groupsOf(profile, LayoutGroupKind.fieldRow),
      isEmpty,
      reason: 'the 40 pt gutter must not be merged into a row group',
    );
    expect(_groupsOf(profile, LayoutGroupKind.table), isEmpty);
  });

  test('page size and margins are diagnostic: no A4 placement', () {
    final SyntheticFormPage page = _whitePage()
      ..fillRectPt(50, 100, 80, 18, _white);
    final LayoutProfile profile = _profile(page);
    final Map<String, Object?> json = profile.toJson();

    expect(profile.pageWidthPt, page.pageWidthPt);
    expect(profile.pageHeightPt, page.pageHeightPt);
    expect(json.containsKey('a4'), isTrue);
    final Map<String, Object?> a4 = json['a4']! as Map<String, Object?>;
    expect(a4.containsKey('widthDeltaPt'), isTrue);
    expect(a4.containsKey('similarity'), isTrue);
    // The field keeps its measured rect; nothing snapped to A4 margins.
    final FormFieldCandidate field = _candidates(page).single;
    expect(field.rect.x, closeTo(50, 2));
    expect(profile.marginLeftPt, closeTo(50, 2));
  });

  test('every emitted rectangle is on the 1/8 pt lattice', () {
    final SyntheticFormPage page = _whitePage()
      ..fillRectPt(50, 100, 100, 30, _white)
      ..fillRectPt(170, 100, 100, 30, _white)
      ..fillRectPt(50, 155, 100, 30, _white)
      ..fillRectPt(170, 155, 100, 30, _white);
    final LayoutProfile profile = _profile(page);

    for (final LayoutGroup group in profile.groups) {
      final DisplayRect bounds = group.bounds;
      expect(_isEighth(bounds.x), isTrue, reason: '${group.id} x');
      expect(_isEighth(bounds.y), isTrue, reason: '${group.id} y');
      expect(_isEighth(bounds.width), isTrue, reason: '${group.id} width');
      expect(_isEighth(bounds.height), isTrue, reason: '${group.id} height');
    }
    final LayoutRaster raster = profile.raster!;
    for (final double edge in <double>[
      ...raster.rowEdges,
      ...raster.columnEdges,
    ]) {
      expect(_isEighth(edge), isTrue);
    }
    for (final DisplayRect cell in raster.cells) {
      expect(_isEighth(cell.x), isTrue);
      expect(_isEighth(cell.y), isTrue);
      expect(_isEighth(cell.width), isTrue);
      expect(_isEighth(cell.height), isTrue);
    }
  });

  test('the profile never mutates a candidate rect', () {
    final SyntheticFormPage page = _whitePage()
      ..fillRectPt(50, 100, 80, 18, _white)
      ..fillRectPt(160, 100, 80, 18, _white);
    final List<FormFieldCandidate> candidates = _candidates(page);
    final List<DisplayRect> before = <DisplayRect>[
      for (final FormFieldCandidate candidate in candidates) candidate.rect,
    ];

    LayoutProfile.measure(
      candidates: candidates,
      pageWidthPt: page.pageWidthPt,
      pageHeightPt: page.pageHeightPt,
    );

    for (int i = 0; i < candidates.length; i++) {
      expect(candidates[i].rect, before[i]);
    }
  });

  test('permuted candidate input produces an identical profile', () {
    final SyntheticFormPage page = _whitePage()
      ..fillRectPt(50, 100, 80, 18, _white)
      ..fillRectPt(160, 100, 80, 18, _white)
      ..fillRectPt(270, 100, 80, 18, _white)
      ..fillRectPt(50, 150, 60, 18, _white);
    final SyntheticFormPage profilePage = page;
    final FormFieldMask mask = _mask(profilePage);
    final List<FormFieldCandidate> forward = _candidates(profilePage);
    final List<FormFieldCandidate> reversed = forward.reversed.toList();
    final LayoutProfile first = LayoutProfile.measure(
      candidates: forward,
      pageWidthPt: profilePage.pageWidthPt,
      pageHeightPt: profilePage.pageHeightPt,
      mask: mask,
    );
    final LayoutProfile second = LayoutProfile.measure(
      candidates: reversed,
      pageWidthPt: profilePage.pageWidthPt,
      pageHeightPt: profilePage.pageHeightPt,
      mask: mask,
    );
    expect(first.toJson().toString(), second.toJson().toString());
  });

  test('resolution does not change the cluster decisions', () {
    final Map<int, LayoutProfile> profiles = <int, LayoutProfile>{};
    for (final int dpi in <int>[150, 300]) {
      final SyntheticFormPage page =
          SyntheticFormPage(dpi: dpi, background: _ocher)
            ..fillRectPt(50, 100, 100, 30, _white)
            ..fillRectPt(160, 100, 100, 30, _white)
            ..fillRectPt(50, 155, 100, 30, _white)
            ..fillRectPt(160, 155, 100, 30, _white);
      profiles[dpi] = _profile(page);
    }
    for (final LayoutProfile profile in profiles.values) {
      final List<LayoutGroup> tables = _groupsOf(
        profile,
        LayoutGroupKind.table,
      );
      expect(tables, hasLength(1));
      expect(
        tables.single.evidence['medianCellWidthPt'] as double,
        closeTo(100, 1),
      );
    }
    expect(profiles[150]!.rows, hasLength(2));
    expect(profiles[300]!.rows, hasLength(2));
    expect(
      profiles[150]!.heightClusters.single.count,
      profiles[300]!.heightClusters.single.count,
    );
  });
}
