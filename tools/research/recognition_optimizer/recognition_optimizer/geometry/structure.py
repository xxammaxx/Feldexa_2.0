"""Structural classification of GT fields and unmatched candidates.

The classifier uses only primary document geometry: the GT field rectangle
(measured from the AcroForm widget by the corpus extractor, never from a
product prediction) and the PDF's printed rules and words. It answers "which
printed structure surrounds this field", not "why did one product build fail".

Causes are deliberately general layout classes; no form id, page coordinate or
fixture constant is used.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Iterable, Sequence

from .pdf_geometry import PageGeometry, PdfGeometry, Rule, Word

__all__ = [
    "Box",
    "FieldFeatures",
    "FieldClassification",
    "CAUSES",
    "features_for_field",
    "classify_field",
    "classify_fields",
    "cause_counts",
    "iou",
    "intersection_over",
    "overlap_1d",
]

# Layout tolerances in points. These describe print structure, not a fixture.
SIDE_TOLERANCE_PT = 3.0
SIDE_COVERAGE = 0.40
UNDERLINE_TOLERANCE_PT = 4.0
UNDERLINE_COVERAGE = 0.50
ROW_TOLERANCE_PT = 3.0
COLUMN_TOLERANCE_PT = 3.0
NEIGHBOUR_DISTANCE_PT = 90.0
CLUSTER_RADIUS_PT = 45.0
TEXT_INSIDE_RATIO = 0.35
TALL_MULTILINE_PT = 34.0
WIDE_MULTILINE_PT = 120.0

CAUSES: tuple[str, ...] = (
    "checkbox_option_group",
    "checkbox_standalone_square",
    "table_cell_caption_band",
    "table_cell_writing_line",
    "table_cell_open_frame",
    "multiline_area",
    "shaded_writing_band",
    "writing_line",
    "borderless_whitespace",
    "printed_glyph_inside",
    "overlapping_or_merged_component",
    "typographic_structure",
)


@dataclass(frozen=True)
class Box:
    """Axis-aligned box in display points, top-left origin."""

    x: float
    y: float
    w: float
    h: float

    @property
    def x1(self) -> float:
        return self.x + self.w

    @property
    def y1(self) -> float:
        return self.y + self.h

    def as_tuple(self) -> tuple[float, float, float, float]:
        return (self.x, self.y, self.w, self.h)


def overlap_1d(a0: float, a1: float, b0: float, b1: float) -> float:
    return max(0.0, min(a1, b1) - max(a0, b0))


def iou(a: Box | tuple[float, float, float, float], b: Box | tuple[float, float, float, float]) -> float:
    ax, ay, aw, ah = a.as_tuple() if isinstance(a, Box) else a
    bx, by, bw, bh = b.as_tuple() if isinstance(b, Box) else b
    ix = overlap_1d(ax, ax + aw, bx, bx + bw)
    iy = overlap_1d(ay, ay + ah, by, by + bh)
    inter = ix * iy
    union = aw * ah + bw * bh - inter
    return inter / union if union > 0 else 0.0


def intersection_over(a: Box, b: Box) -> float:
    """Share of ``b`` covered by ``a``."""
    ix = overlap_1d(a.x, a.x1, b.x, b.x1)
    iy = overlap_1d(a.y, a.y1, b.y, b.y1)
    return (ix * iy) / (b.w * b.h) if b.w * b.h > 0 else 0.0


@dataclass
class FieldFeatures:
    """Measured printed structure around one field."""

    box: Box
    page_index: int
    field_type: str
    sides: tuple[bool, bool, bool, bool] = (False, False, False, False)
    side_coverage: tuple[float, float, float, float] = (0.0, 0.0, 0.0, 0.0)
    underline_coverage: float = 0.0
    square_iou: float = 0.0
    square_offset_pt: float | None = None
    text_inside_count: int = 0
    compact_text_inside_count: int = 0
    row_neighbours: int = 0
    column_neighbours: int = 0
    cluster_neighbours: int = 0
    same_kind_cluster: int = 0
    edge_gaps: tuple[float | None, float | None, float | None, float | None] = (None, None, None, None)
    overlap_count: int = 0
    shaded_band: bool = False
    shaded_containment: float = 0.0

    @property
    def side_count(self) -> int:
        return sum(self.sides)


@dataclass
class FieldClassification:
    """One GT field plus its measured structure and cause."""

    field_id: str
    page_index: int
    field_type: str
    cause: str
    features: FieldFeatures
    evidence: dict[str, object] = field(default_factory=dict)


def _field_box(field: dict) -> Box:
    rect = field["rect"]
    return Box(
        float(rect["xPt"]),
        float(rect["yPt"]),
        float(rect["widthPt"]),
        float(rect["heightPt"]),
    )


def _best_square(page: PageGeometry, box: Box) -> tuple[float, Rule | None, float | None]:
    best_iou = 0.0
    best_rule: Rule | None = None
    best_offset: float | None = None
    cx, cy = box.x + box.w / 2, box.y + box.h / 2
    for rule in page.stroke_squares():
        score = iou(box, rule.as_tuple())
        offset = abs((rule.x0 + rule.x1) / 2 - cx) + abs((rule.y0 + rule.y1) / 2 - cy)
        if score > best_iou:
            best_iou, best_rule, best_offset = score, rule, offset
    return best_iou, best_rule, best_offset


def _side_features(page: PageGeometry, box: Box) -> tuple[tuple[bool, bool, bool, bool], tuple[float, float, float, float]]:
    coverage = [0.0, 0.0, 0.0, 0.0]  # left, right, top, bottom
    for rule in page.rules:
        if rule.is_vertical:
            cx = (rule.x0 + rule.x1) / 2
            overlap = overlap_1d(rule.y0, rule.y1, box.y, box.y1)
            if abs(cx - box.x) <= SIDE_TOLERANCE_PT:
                coverage[0] = max(coverage[0], overlap / max(box.h, 1e-9))
            if abs(cx - box.x1) <= SIDE_TOLERANCE_PT:
                coverage[1] = max(coverage[1], overlap / max(box.h, 1e-9))
        elif rule.is_horizontal:
            cy = (rule.y0 + rule.y1) / 2
            overlap = overlap_1d(rule.x0, rule.x1, box.x, box.x1)
            if abs(cy - box.y) <= SIDE_TOLERANCE_PT:
                coverage[2] = max(coverage[2], overlap / max(box.w, 1e-9))
            if abs(cy - box.y1) <= SIDE_TOLERANCE_PT:
                coverage[3] = max(coverage[3], overlap / max(box.w, 1e-9))
    sides = tuple(value >= SIDE_COVERAGE for value in coverage)
    return sides, tuple(coverage)  # type: ignore[return-value]


def _underline_coverage(page: PageGeometry, box: Box) -> float:
    best = 0.0
    for rule in page.horizontal_rules():
        cy = (rule.y0 + rule.y1) / 2
        gap = cy - box.y1
        if 0.0 <= gap <= UNDERLINE_TOLERANCE_PT:
            best = max(best, overlap_1d(rule.x0, rule.x1, box.x, box.x1) / max(box.w, 1e-9))
    return best


def _text_inside(page: PageGeometry, box: Box) -> tuple[int, int]:
    count = 0
    compact = 0
    for word in page.words:
        word_box = Box(word.x0, word.y0, word.x1 - word.x0, word.y1 - word.y0)
        share = intersection_over(box, word_box)
        if share >= TEXT_INSIDE_RATIO:
            count += 1
            if word_box.h <= box.h * 0.5 and word_box.w <= box.w * 0.5 and len(word.text) <= 16:
                compact += 1
    return count, compact


def _neighbour_counts(
    fields: Sequence[dict],
    field: dict,
    box: Box,
) -> tuple[int, int, int]:
    row = column = cluster = same_kind = 0
    page_index = field["pageIndex"]
    for other in fields:
        if other["id"] == field["id"] or other["pageIndex"] != page_index:
            continue
        ob = _field_box(other)
        if abs((ob.y + ob.h / 2) - (box.y + box.h / 2)) <= max(box.h, ob.h) / 2 + ROW_TOLERANCE_PT:
            gap = max(ob.x - box.x1, box.x - ob.x1)
            if -1.0 <= gap <= NEIGHBOUR_DISTANCE_PT:
                row += 1
        if abs((ob.x + ob.w / 2) - (box.x + box.w / 2)) <= max(box.w, ob.w) / 2 + COLUMN_TOLERANCE_PT:
            gap = max(ob.y - box.y1, box.y - ob.y1)
            if -1.0 <= gap <= NEIGHBOUR_DISTANCE_PT:
                column += 1
        if (
            abs((ob.x + ob.w / 2) - (box.x + box.w / 2)) <= CLUSTER_RADIUS_PT
            and abs((ob.y + ob.h / 2) - (box.y + box.h / 2)) <= CLUSTER_RADIUS_PT
        ):
            cluster += 1
            if other["type"] == field["type"]:
                same_kind += 1
    return row, column, cluster, same_kind


def _edge_gaps(page: PageGeometry, box: Box) -> tuple[float | None, float | None, float | None, float | None]:
    left = right = top = bottom = None
    cx, cy = box.x + box.w / 2, box.y + box.h / 2
    for rule in page.rules:
        if rule.is_vertical and rule.y0 - 2 <= cy <= rule.y1 + 2:
            if rule.x0 <= box.x + 1 and (left is None or rule.x0 > left):
                left = rule.x0
            if rule.x1 >= box.x1 - 1 and (right is None or rule.x1 < right):
                right = rule.x1
        elif rule.is_horizontal and rule.x0 - 2 <= cx <= rule.x1 + 2:
            if rule.y0 <= box.y + 1 and (top is None or rule.y0 > top):
                top = rule.y0
            if rule.y1 >= box.y1 - 1 and (bottom is None or rule.y1 < bottom):
                bottom = rule.y1
    return (
        None if left is None else box.x - left,
        None if right is None else right - box.x1,
        None if top is None else box.y - top,
        None if bottom is None else bottom - box.y1,
    )


def _shaded_containment(page: PageGeometry, box: Box) -> float:
    best = 0.0
    for rule in page.rules:
        if not rule.light:
            continue
        rule_box = Box(rule.x0, rule.y0, rule.x1 - rule.x0, rule.y1 - rule.y0)
        if rule_box.w < 12 or rule_box.h < 6:
            continue
        best = max(best, intersection_over(rule_box, box))
    return best


def features_for_field(field: dict, page: PageGeometry, fields: Sequence[dict]) -> FieldFeatures:
    box = _field_box(field)
    sides, coverage = _side_features(page, box)
    square_iou, _rule, square_offset = _best_square(page, box)
    row, column, cluster, same_kind = _neighbour_counts(fields, field, box)
    text_inside, compact_inside = _text_inside(page, box)
    overlaps = 0
    for other in fields:
        if other["id"] == field["id"] or other["pageIndex"] != field["pageIndex"]:
            continue
        if intersection_over(box, _field_box(other)) >= 0.10:
            overlaps += 1
    return FieldFeatures(
        box=box,
        page_index=int(field["pageIndex"]),
        field_type=str(field["type"]),
        sides=sides,
        side_coverage=coverage,
        underline_coverage=_underline_coverage(page, box),
        square_iou=square_iou,
        square_offset_pt=square_offset,
        text_inside_count=text_inside,
        compact_text_inside_count=compact_inside,
        row_neighbours=row,
        column_neighbours=column,
        cluster_neighbours=cluster,
        same_kind_cluster=same_kind,
        edge_gaps=_edge_gaps(page, box),
        overlap_count=overlaps,
        shaded_containment=_shaded_containment(page, box),
        shaded_band=_shaded_containment(page, box) >= 0.80,
    )


def classify_field(features: FieldFeatures) -> tuple[str, dict[str, object]]:
    """Assign one structural cause, first matching rule wins."""
    f = features
    if f.overlap_count > 0:
        return "overlapping_or_merged_component", {"overlaps": f.overlap_count}
    if f.field_type == "text" and f.compact_text_inside_count > 0 and f.column_neighbours == 0:
        return "printed_glyph_inside", {"words_inside": f.text_inside_count}
    if f.field_type in ("text", "multiline") and f.shaded_band:
        return "shaded_writing_band", {"containment": round(f.shaded_containment, 2)}
    if f.field_type == "multiline":
        return "multiline_area", {"tall": f.box.h >= TALL_MULTILINE_PT}
    if f.field_type == "text" and f.box.h >= TALL_MULTILINE_PT and f.box.w >= WIDE_MULTILINE_PT and f.side_count <= 2:
        return "multiline_area", {"height_pt": round(f.box.h, 2)}
    if f.field_type in ("checkbox", "radio"):
        grouped = f.same_kind_cluster >= 1
        if grouped:
            return "checkbox_option_group", {
                "cluster": f.cluster_neighbours,
                "row": f.row_neighbours,
                "column": f.column_neighbours,
                "printed_square_iou": round(f.square_iou, 3),
            }
        return "checkbox_standalone_square", {"printed_square_iou": round(f.square_iou, 3)}
    # Text-like fields from here on.
    in_table = f.column_neighbours >= 1
    if in_table:
        if f.underline_coverage >= UNDERLINE_COVERAGE and f.side_count <= 2:
            return "table_cell_writing_line", {
                "underline": round(f.underline_coverage, 2),
                "sides": f.side_count,
            }
        if f.side_count >= 3:
            return "table_cell_caption_band", {"sides": f.side_count}
        if f.side_count == 2:
            return "table_cell_open_frame", {"sides": f.side_count}
        return "table_cell_caption_band", {"sides": f.side_count}
    if f.underline_coverage >= UNDERLINE_COVERAGE:
        return "writing_line", {"underline": round(f.underline_coverage, 2)}
    if f.side_count <= 1:
        return "borderless_whitespace", {"sides": f.side_count}
    if f.side_count in (2, 3):
        return "table_cell_open_frame", {"sides": f.side_count, "open_sides": 4 - f.side_count}
    return "typographic_structure", {"sides": f.side_count}


def classify_fields(fields: Sequence[dict], geometry: PdfGeometry) -> list[FieldClassification]:
    """Classify every GT field of one form."""
    results: list[FieldClassification] = []
    for field in fields:
        page_index = int(field["pageIndex"])
        page = geometry.pages[page_index]
        features = features_for_field(field, page, fields)
        cause, evidence = classify_field(features)
        results.append(
            FieldClassification(
                field_id=str(field["id"]),
                page_index=page_index,
                field_type=str(field["type"]),
                cause=cause,
                features=features,
                evidence=evidence,
            )
        )
    return results


def cause_counts(classes: Iterable[FieldClassification]) -> dict[str, int]:
    counts: dict[str, int] = {}
    for item in classes:
        counts[item.cause] = counts.get(item.cause, 0) + 1
    return dict(sorted(counts.items(), key=lambda kv: (-kv[1], kv[0])))
