"""Metrics against FEX-DE corpus ground truth.

Production labels are never ground truth. They are measured with the same
metric function on the same field set for an apples-to-apples comparison.
"""
from __future__ import annotations

from typing import Any, Iterable

from rapidfuzz import fuzz

from ..normalization import normalize_label
from ..schema import Box, GtField
from .model import Assignment
from .text import canonical_text


def _rate(numerator: int, denominator: int) -> float | None:
    return round(numerator / denominator, 4) if denominator else None


def _is_correct(
    assignment: Assignment,
    truth: GtField,
    *,
    candidate_texts: Iterable[str] = (),
    candidate_aware: bool = False,
    fuzzy: bool = False,
    normalizer=canonical_text,
) -> bool:
    if assignment.label is None:
        return False
    if truth.label is None and not candidate_aware:
        return False
    produced = normalizer(assignment.label)
    expected = normalizer(truth.label) if truth.label is not None else ""
    if expected and produced == expected:
        return True
    if candidate_aware:
        candidates = {normalizer(candidate) for candidate in candidate_texts}
        if produced in candidates:
            return True
    if fuzzy and expected:
        return fuzz.ratio(produced, expected) >= 92.0
    return False


def _assignment_truth_map(
    assignments: Iterable[Assignment],
    gt_fields: Iterable[GtField],
) -> dict[str, tuple[Assignment, GtField]]:
    truth = {field.id: field for field in gt_fields}
    return {
        assignment.field_id: (assignment, truth[assignment.field_id])
        for assignment in assignments
        if assignment.field_id in truth
    }


def evaluate(
    assignments: Iterable[Assignment],
    gt_fields: Iterable[GtField],
    *,
    field_ids: set[str] | None = None,
    only_text_confirmed: bool = False,
    candidate_labels: dict[str, list[str]] | None = None,
    label: str = "assignments",
    normalizer=canonical_text,
) -> dict[str, Any]:
    """Compute label-assignment metrics for one assignment set."""
    gt_fields = list(gt_fields)
    pairs = _assignment_truth_map(assignments, gt_fields)
    if field_ids is not None:
        pairs = {key: value for key, value in pairs.items() if key in field_ids}
    if only_text_confirmed:
        pairs = {
            key: value
            for key, value in pairs.items()
            if value[1].label_verification in ("text-confirmed", "none")
        }

    required = len(pairs)
    with_truth = sum(1 for _assignment, truth in pairs.values() if truth.label is not None)
    assigned = 0
    correct = 0
    fuzzy_correct = 0
    candidate_correct = 0
    ambiguous_status = 0
    per_type: dict[str, dict[str, int]] = {}
    per_verification: dict[str, dict[str, int]] = {}
    canonical_by_field: dict[str, str] = {}
    gt_by_field: dict[str, str] = {}

    for field_id, (assignment, truth) in pairs.items():
        field_type = truth.field_type if truth.field_type in ("text", "multiline") else "checkbox"
        buckets = [
            per_type.setdefault(field_type, {"required": 0, "withTruth": 0, "assigned": 0, "correct": 0}),
            per_verification.setdefault(
                truth.label_verification,
                {"required": 0, "withTruth": 0, "assigned": 0, "correct": 0},
            ),
        ]
        for bucket in buckets:
            bucket["required"] += 1
            if truth.label is not None:
                bucket["withTruth"] += 1
        if assignment.label is not None:
            assigned += 1
            for bucket in buckets:
                bucket["assigned"] += 1
            canonical_by_field[field_id] = normalizer(assignment.label)
        if truth.label is not None:
            gt_by_field[field_id] = normalizer(truth.label)
        if assignment.status == "ambiguous":
            ambiguous_status += 1
        candidates = (candidate_labels or {}).get(field_id, [])
        if _is_correct(assignment, truth, normalizer=normalizer):
            correct += 1
            for bucket in buckets:
                bucket["correct"] += 1
        if _is_correct(assignment, truth, fuzzy=True, normalizer=normalizer):
            fuzzy_correct += 1
        if _is_correct(assignment, truth, candidate_texts=candidates,
                       candidate_aware=True, normalizer=normalizer):
            candidate_correct += 1

    duplicate_fields: set[str] = set()
    by_label: dict[str, list[str]] = {}
    for field_id, value in canonical_by_field.items():
        if value:
            by_label.setdefault(value, []).append(field_id)
    for _value, members in by_label.items():
        if len(members) < 2:
            continue
        for index, first in enumerate(members):
            for second in members[index + 1:]:
                if gt_by_field.get(first) != gt_by_field.get(second):
                    duplicate_fields.update((first, second))

    precision = _rate(correct, assigned)
    recall = _rate(correct, with_truth)
    f1 = None
    if precision is not None and recall is not None and precision + recall > 0:
        f1 = round(2 * precision * recall / (precision + recall), 4)

    def finalize(bucket: dict[str, int]) -> dict[str, Any]:
        return {
            **bucket,
            "labelAccuracy": _rate(bucket["correct"], bucket["withTruth"]),
            "coverage": _rate(bucket["assigned"], bucket["required"]),
        }

    return {
        "label": label,
        "normalizer": getattr(normalizer, "__name__", str(normalizer)),
        "fields": required,
        "labelRequired": required,
        "withTruth": with_truth,
        "assigned": assigned,
        "correct": correct,
        "fuzzyCorrect": fuzzy_correct,
        "candidateAwareCorrect": candidate_correct,
        "labelAccuracy": _rate(correct, with_truth),
        "fuzzyAccuracy": _rate(fuzzy_correct, with_truth),
        "candidateAwareAccuracy": _rate(candidate_correct, with_truth),
        "coverage": _rate(assigned, required),
        "e2eRecall": _rate(correct, required),
        "precision": precision,
        "recall": recall,
        "f1": f1,
        "unresolved": _rate(required - assigned, required),
        "wrong": _rate(assigned - correct, assigned),
        "duplicate": len(duplicate_fields),
        "ambiguousStatus": ambiguous_status,
        "byType": {key: finalize(value) for key, value in sorted(per_type.items())},
        "byVerification": {
            key: finalize(value) for key, value in sorted(per_verification.items())
        },
    }


def production_assignments(
    gt_fields: Iterable[GtField],
    matched: Iterable[tuple[int, int, float]],
    suggestions: list[dict[str, Any]],
) -> tuple[list[Assignment], set[str]]:
    """Wrap matched production suggestions as assignments for the same metrics."""
    gt_fields = list(gt_fields)
    assignments: list[Assignment] = []
    matched_ids: set[str] = set()
    for gt_index, suggestion_index, _iou in matched:
        truth = gt_fields[gt_index]
        suggestion = suggestions[suggestion_index]
        rect = suggestion["rect"]
        text = suggestion.get("labelText")
        assignments.append(
            Assignment(
                field_id=truth.id,
                page_index=truth.page_index,
                field_type=truth.field_type,
                box=truth.box,
                status="assigned" if text else "unresolved",
                label=text,
                canonical_label=canonical_text(text),
                cost=None,
                margin=None,
                evidence={"source": "production", "suggestionId": suggestion["id"]},
            )
        )
        matched_ids.add(truth.id)
    return assignments, matched_ids


def match_production(
    gt_fields: Iterable[GtField],
    suggestions: list[dict[str, Any]],
    threshold: float = 0.5,
) -> list[tuple[int, int, float]]:
    """Deterministic 1:1 IoU matching of production suggestions to GT fields."""
    gts = list(gt_fields)
    candidates: list[tuple[float, int, int, float]] = []
    for gt_index, truth in enumerate(gts):
        for suggestion_index, suggestion in enumerate(suggestions):
            if int(suggestion.get("pageIndex", -1)) != truth.page_index:
                continue
            rect = suggestion["rect"]
            suggestion_box = Box(
                float(rect["x"]), float(rect["y"]),
                float(rect["width"]), float(rect["height"]),
            )
            score = truth.box.iou(suggestion_box)
            if score >= threshold:
                candidates.append((-score, gt_index, suggestion_index, score))
    candidates.sort()
    used_gt: set[int] = set()
    used_suggestion: set[int] = set()
    matched: list[tuple[int, int, float]] = []
    for _neg, gt_index, suggestion_index, score in candidates:
        if gt_index in used_gt or suggestion_index in used_suggestion:
            continue
        used_gt.add(gt_index)
        used_suggestion.add(suggestion_index)
        matched.append((gt_index, suggestion_index, score))
    return matched
