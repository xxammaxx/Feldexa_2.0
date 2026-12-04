"""Detection metrics for the raster field-geometry prototype.

Two matching contracts are reported, never mixed:

* ``strict``  - one-to-one IoU >= 0.5, the benchmark's field-matching rule;
* ``envelope`` - a candidate contains the GT centre, covers at least 85 % of
  the GT box, and its area is at most three times the GT area. This measures
  whether the detected *place* is the field's place even when a printed table
  cell is legitimately larger than the AcroForm widget rectangle.

Both are greedy one-to-one matches scored by IoU, so a single candidate can
never account for two fields.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from typing import Iterable, Sequence

from .raster import DetectedField
from .structure import Box, intersection_over, iou

__all__ = [
    "Match",
    "Metrics",
    "match_candidates",
    "evaluate",
    "cause_recall",
]

_GT_KINDS = {
    "text": ("text", "multiline"),
    "checkbox": ("checkbox", "radio"),
}


@dataclass
class Match:
    candidate_index: int
    field_index: int
    iou: float
    coverage: float
    center_distance: float


@dataclass
class Metrics:
    candidates: int
    fields: int
    true_positive: int
    precision: float
    recall: float
    f1: float
    mean_iou: float
    mean_coverage: float
    mean_center_distance_pt: float
    matches: list[Match] = field(default_factory=list)
    unmatched_candidates: list[int] = field(default_factory=list)
    unmatched_fields: list[int] = field(default_factory=list)


def _gt_box(field: dict) -> Box:
    rect = field["rect"]
    return Box(rect["xPt"], rect["yPt"], rect["widthPt"], rect["heightPt"])


def _center_distance(a: tuple[float, float, float, float], b: Box) -> float:
    ax, ay = a[0] + a[2] / 2, a[1] + a[3] / 2
    bx, by = b.x + b.w / 2, b.y + b.h / 2
    return ((ax - bx) ** 2 + (ay - by) ** 2) ** 0.5


def match_candidates(
    candidates: Sequence[DetectedField],
    fields: Sequence[dict],
    mode: str = "strict",
) -> list[Match]:
    """Greedy one-to-one matching, kind-compatible and page-local."""
    scored: list[tuple[float, int, int, float, float]] = []
    for ci, candidate in enumerate(candidates):
        allowed = _GT_KINDS[candidate.kind]
        for fi, field in enumerate(fields):
            if field["pageIndex"] != candidate.page_index or field["type"] not in allowed:
                continue
            box = _gt_box(field)
            score = iou(candidate.as_tuple(), box.as_tuple())
            coverage = intersection_over(box, Box(*candidate.as_tuple()))
            if mode == "envelope":
                cx_inside = box.x <= candidate.x + candidate.w / 2 <= box.x1
                cy_inside = box.y <= candidate.y + candidate.h / 2 <= box.y1
                area_ratio = (candidate.w * candidate.h) / max(1e-9, box.w * box.h)
                if score < 0.5 and not (cx_inside and cy_inside and coverage >= 0.85 and area_ratio <= 3.0):
                    continue
            elif score < 0.5:
                continue
            scored.append((score, ci, fi, coverage, _center_distance(candidate.as_tuple(), box)))
    scored.sort(key=lambda row: (-row[0], row[1], row[2]))
    used_candidates: set[int] = set()
    used_fields: set[int] = set()
    matches: list[Match] = []
    for score, ci, fi, coverage, distance in scored:
        if ci in used_candidates or fi in used_fields:
            continue
        used_candidates.add(ci)
        used_fields.add(fi)
        matches.append(
            Match(
                candidate_index=ci,
                field_index=fi,
                iou=score,
                coverage=coverage,
                center_distance=distance,
            )
        )
    return matches


def evaluate(
    candidates: Sequence[DetectedField],
    fields: Sequence[dict],
    mode: str = "strict",
) -> Metrics:
    matches = match_candidates(candidates, fields, mode)
    true_positive = len(matches)
    precision = true_positive / len(candidates) if candidates else 0.0
    recall = true_positive / len(fields) if fields else 0.0
    f1 = (2 * precision * recall / (precision + recall)) if precision + recall else 0.0
    matched_candidates = {match.candidate_index for match in matches}
    matched_fields = {match.field_index for match in matches}
    return Metrics(
        candidates=len(candidates),
        fields=len(fields),
        true_positive=true_positive,
        precision=round(precision, 4),
        recall=round(recall, 4),
        f1=round(f1, 4),
        mean_iou=round(sum(m.iou for m in matches) / true_positive, 4) if true_positive else 0.0,
        mean_coverage=round(sum(m.coverage for m in matches) / true_positive, 4) if true_positive else 0.0,
        mean_center_distance_pt=round(sum(m.center_distance for m in matches) / true_positive, 2) if true_positive else 0.0,
        matches=matches,
        unmatched_candidates=[i for i in range(len(candidates)) if i not in matched_candidates],
        unmatched_fields=[i for i in range(len(fields)) if i not in matched_fields],
    )


def cause_recall(
    classes: Sequence,
    fields: Sequence[dict],
    matches: Sequence[Match],
    cause: str,
) -> tuple[int, int]:
    """Matched / total fields of one structural cause."""
    matched_ids = {fields[match.field_index]["id"] for match in matches}
    total = [item for item in classes if item.cause == cause]
    hit = [item for item in total if item.field_id in matched_ids]
    return len(hit), len(total)
