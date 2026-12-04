"""Field metrics with the official FEX-DE semantics.

This is a reference re-implementation of ``tools/metrics/field_metrics.dart``
for the Python lab. The arithmetic (matching, rates, geometry, OCR pairing,
transition cells) follows the official tool; the emitted JSON keeps the same
block names and adds no timestamps or input paths.

Documented differences from the Dart tool:

* the GT object is already parsed by :mod:`recognition_optimizer.benchmark.runs`,
  which validates the parts of the schema the lab needs and rejects embedded
  product output; the Dart tool additionally validates every closed key set;
* rates carry a value rounded to six decimals next to the exact numerator and
  denominator, so lab reports are byte-stable across platforms;
* ``types.confusionMatrix`` and label groups are emitted in the same order as
  the Dart tool, but a group's ``fieldIds`` follow GT order (the Dart tool
  sorts the indexes, which yields the same order for valid GT).
"""
from __future__ import annotations

import math
import unicodedata
from typing import Any, Sequence

from ..schema import GtField, OcrLine, Suggestion
from .runs import FieldGroundTruth, TextLine

RATE_DECIMALS = 6
TYPE_ORDER = ("text", "number", "date", "checkbox", "multiline", "signature")
TRANSITION_CELLS = (
    "correct->correct", "correct->wrong", "correct->missing",
    "wrong->correct", "wrong->wrong", "wrong->missing",
    "missing->correct", "missing->wrong", "missing->missing",
)


def _round(value: float) -> float:
    return round(float(value) + 0.0, RATE_DECIMALS)


def rate(numerator: int, denominator: int) -> dict[str, Any]:
    return {
        "value": _round(numerator / denominator) if denominator else 0.0,
        "numerator": int(numerator),
        "denominator": int(denominator),
    }


def whitespace(value: str) -> str:
    return " ".join(value.split())


def normalize_label(value: str) -> str:
    """Dart ``_normalizeLabel``: collapse, lowercase, fold umlauts, keep L/N."""
    text = whitespace(value).lower()
    for source, target in (("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")):
        text = text.replace(source, target)
    out: list[str] = []
    pending_space = False
    for char in text:
        category = unicodedata.category(char)
        if category.startswith("L") or category.startswith("N"):
            if pending_space and out:
                out.append(" ")
            pending_space = False
            out.append(char)
        else:
            pending_space = True
    return "".join(out).strip()


def normalized_equal(left: str, right: str) -> bool:
    return normalize_label(left) == normalize_label(right)


def claim(prediction: Suggestion) -> str | None:
    if prediction.label_text is None:
        return None
    collapsed = whitespace(prediction.label_text)
    return collapsed or None


def gt_label(field: GtField) -> str | None:
    if field.label is None:
        return None
    collapsed = whitespace(field.label)
    return collapsed or None


def match_pairs(fields: Sequence[GtField], predictions: Sequence[Suggestion]
                ) -> list[tuple[int, int, float]]:
    """Same-page IoU >= 0.5, sorted by IoU desc then GT/prediction order."""
    candidates: list[tuple[float, int, int]] = []
    for gi, field in enumerate(fields):
        for pi, prediction in enumerate(predictions):
            if field.page_index != prediction.page_index:
                continue
            iou = field.box.iou(prediction.box)
            if iou >= 0.5:
                candidates.append((-iou, gi, pi))
    candidates.sort()
    used_gt: set[int] = set()
    used_prediction: set[int] = set()
    pairs: list[tuple[int, int, float]] = []
    for neg_iou, gi, pi in candidates:
        if gi in used_gt or pi in used_prediction:
            continue
        used_gt.add(gi)
        used_prediction.add(pi)
        pairs.append((gi, pi, -neg_iou))
    pairs.sort(key=lambda item: item[0])
    return pairs


def _median(values: list[float]) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    middle = len(ordered) // 2
    if len(ordered) % 2:
        return ordered[middle]
    return (ordered[middle - 1] + ordered[middle]) / 2


def _stats(values: list[float]) -> dict[str, Any]:
    if not values:
        return {"samples": 0, "mean": None, "median": None}
    return {
        "samples": len(values),
        "mean": _round(sum(values) / len(values)),
        "median": _round(_median(values) or 0.0),
    }


def _find(parent: list[int], index: int) -> int:
    root = index
    while parent[root] != root:
        root = parent[root]
    while parent[index] != root:
        parent[index], index = root, parent[index]
    return root


def _union(parent: list[int], left: int, right: int) -> None:
    root_left = _find(parent, left)
    root_right = _find(parent, right)
    if root_left != root_right:
        parent[root_right] = root_left


def row_groups(fields: Sequence[GtField]) -> list[str]:
    """Explicit rowGroup or same-page vertical-overlap connected component."""
    parent = list(range(len(fields)))
    for i, left in enumerate(fields):
        for j in range(i + 1, len(fields)):
            right = fields[j]
            if left.page_index != right.page_index:
                continue
            overlap = min(left.box.y1, right.box.y1) - max(left.box.y, right.box.y)
            shorter = min(left.box.height, right.box.height)
            if shorter > 0 and overlap >= 0.5 * shorter:
                _union(parent, i, j)
    lowest: dict[int, int] = {}
    for index in range(len(fields)):
        root = _find(parent, index)
        lowest[root] = min(lowest.get(root, index), index)
    names: list[str] = []
    for index, field in enumerate(fields):
        explicit = getattr(field, "group", None)
        names.append(explicit or f"auto:p{field.page_index}:g{lowest[_find(parent, index)]}")
    return names


def _label_metrics(fields: Sequence[GtField], predictions: Sequence[Suggestion],
                   pairs: Sequence[tuple[int, int, float]]) -> dict[str, Any]:
    labeled_matches = 0
    verifiable_claims = 0
    accurate = 0
    exact_matches = 0
    normalized_matches = 0
    coverage_numerator = 0
    coverage_denominator = 0
    recall_numerator = 0
    recall_denominator = 0
    claim_count = 0
    groups = row_groups(fields)
    claims_by_group: dict[str, dict[str, list[int]]] = {}

    for prediction in predictions:
        if claim(prediction) is not None:
            claim_count += 1
    for field in fields:
        if field.label_required:
            recall_denominator += 1

    for gi, pi, _iou in pairs:
        field = fields[gi]
        prediction = predictions[pi]
        text_claim = claim(prediction)
        label = gt_label(field)
        has_label = label is not None
        correct = text_claim is not None and has_label and normalized_equal(text_claim, label)
        if has_label:
            labeled_matches += 1
            if correct:
                accurate += 1
        if text_claim is not None and has_label:
            verifiable_claims += 1
            if whitespace(prediction.label_text or "") == label:
                exact_matches += 1
            if correct:
                normalized_matches += 1
        if text_claim is not None:
            group_key = f"{field.page_index}|{groups[gi]}"
            normalized = normalize_label(text_claim)
            if normalized:
                claims_by_group.setdefault(group_key, {}).setdefault(normalized, []).append(gi)
        if field.label_required:
            coverage_denominator += 1
            if text_claim is not None:
                coverage_numerator += 1
                if correct:
                    recall_numerator += 1

    ambiguous_groups: list[dict[str, Any]] = []
    ambiguous_count = 0
    for group_key in sorted(claims_by_group):
        page_text, row_group = group_key.split("|", 1)
        for label in sorted(claims_by_group[group_key]):
            indexes = sorted(claims_by_group[group_key][label])
            if len(indexes) <= 1:
                continue
            ambiguous_count += len(indexes) - 1
            ambiguous_groups.append({
                "pageIndex": int(page_text),
                "rowGroup": row_group,
                "label": label,
                "fieldIds": [fields[index].id for index in indexes],
            })

    precision = rate(accurate, claim_count)
    recall = rate(recall_numerator, recall_denominator)
    precision_value = accurate / claim_count if claim_count else 0.0
    recall_value = recall_numerator / recall_denominator if recall_denominator else 0.0
    f1 = 0.0 if precision_value + recall_value == 0 else (
        2 * precision_value * recall_value / (precision_value + recall_value))
    return {
        "accuracy": rate(accurate, labeled_matches),
        "coverage": rate(coverage_numerator, coverage_denominator),
        "endToEndRecall": recall,
        "precision": precision,
        "f1": _round(f1),
        "exactMatch": rate(exact_matches, verifiable_claims),
        "normalizedMatch": rate(normalized_matches, verifiable_claims),
        "ambiguousClaims": {"count": ambiguous_count, "groups": ambiguous_groups},
    }


def _detection(fields: Sequence[GtField], predictions: Sequence[Suggestion],
               pairs: Sequence[tuple[int, int, float]], same_type: bool) -> dict[str, Any]:
    if same_type:
        true_positive = sum(
            1 for gi, pi, _ in pairs
            if fields[gi].field_type == predictions[pi].field_type)
    else:
        true_positive = len(pairs)
    false_positive = len(predictions) - true_positive
    false_negative = len(fields) - true_positive
    precision = rate(true_positive, true_positive + false_positive)
    recall = rate(true_positive, true_positive + false_negative)
    precision_denominator = true_positive + false_positive
    recall_denominator = true_positive + false_negative
    precision_value = (true_positive / precision_denominator
                       if precision_denominator else 0.0)
    recall_value = true_positive / recall_denominator if recall_denominator else 0.0
    f1 = 0.0 if precision_value + recall_value == 0 else (
        2 * precision_value * recall_value / (precision_value + recall_value))
    return {
        "tp": true_positive, "fp": false_positive, "fn": false_negative,
        "precision": precision, "recall": recall, "f1": _round(f1),
    }


def _max_corner_distance(left: GtField, right: Suggestion) -> float:
    a = left.box
    b = right.box
    best = 0.0
    for ax, ay, bx, by in (
        (a.x, a.y, b.x, b.y),
        (a.x1, a.y, b.x1, b.y),
        (a.x1, a.y1, b.x1, b.y1),
        (a.x, a.y1, b.x, b.y1),
    ):
        best = max(best, math.hypot(ax - bx, ay - by))
    return best


def _geometry(fields: Sequence[GtField], predictions: Sequence[Suggestion],
              pairs: Sequence[tuple[int, int, float]]) -> dict[str, Any]:
    ious: list[float] = []
    dxs: list[float] = []
    dys: list[float] = []
    corners: list[float] = []
    widths: list[float] = []
    heights: list[float] = []
    for gi, pi, iou in pairs:
        field = fields[gi]
        prediction = predictions[pi]
        ious.append(iou)
        dxs.append(abs(field.box.cx - prediction.box.cx))
        dys.append(abs(field.box.cy - prediction.box.cy))
        corners.append(_max_corner_distance(field, prediction))
        widths.append(abs(field.box.width - prediction.box.width))
        heights.append(abs(field.box.height - prediction.box.height))
    return {
        "matchedPairs": len(pairs),
        "iou": _stats(ious), "dx": _stats(dxs), "dy": _stats(dys),
        "cornerDistance": _stats(corners),
        "widthDeviation": _stats(widths), "heightDeviation": _stats(heights),
    }


def _types(fields: Sequence[GtField], predictions: Sequence[Suggestion],
           pairs: Sequence[tuple[int, int, float]]) -> dict[str, Any]:
    counts: dict[str, dict[str, int]] = {}
    correct = 0
    for gi, pi, _ in pairs:
        gt_type = fields[gi].field_type
        predicted_type = predictions[pi].field_type
        counts.setdefault(gt_type, {})
        counts[gt_type][predicted_type] = counts[gt_type].get(predicted_type, 0) + 1
        if gt_type == predicted_type:
            correct += 1
    ordered_gt = [item for item in TYPE_ORDER if item in counts]
    ordered_gt += sorted(item for item in counts if item not in TYPE_ORDER)
    matrix: list[dict[str, Any]] = []
    for gt_type in ordered_gt:
        predicted_types = [item for item in TYPE_ORDER if item in counts[gt_type]]
        predicted_types += sorted(item for item in counts[gt_type] if item not in TYPE_ORDER)
        for predicted_type in predicted_types:
            matrix.append({"gtType": gt_type, "predictedType": predicted_type,
                           "count": counts[gt_type][predicted_type]})
    return {
        "matchedPairs": len(pairs), "correct": correct,
        "accuracy": rate(correct, len(pairs)), "confusionMatrix": matrix,
    }


def _is_fully_correct(field: GtField, prediction: Suggestion) -> bool:
    if field.field_type != prediction.field_type:
        return False
    if not field.label_required:
        return True
    text_claim = claim(prediction)
    label = gt_label(field)
    return text_claim is not None and label is not None and normalized_equal(text_claim, label)


def _duplicates(fields: Sequence[GtField], predictions: Sequence[Suggestion]
                ) -> dict[str, Any]:
    gt_candidates: dict[int, list[int]] = {}
    prediction_candidates: dict[int, list[int]] = {}
    for gi, field in enumerate(fields):
        for pi, prediction in enumerate(predictions):
            if field.page_index != prediction.page_index:
                continue
            if field.box.iou(prediction.box) >= 0.5:
                gt_candidates.setdefault(gi, []).append(pi)
                prediction_candidates.setdefault(pi, []).append(gi)
    gt_multiplicity = [
        {"gtId": fields[gi].id,
         "predictionIds": [predictions[pi].id for pi in gt_candidates[gi]]}
        for gi in range(len(fields)) if len(gt_candidates.get(gi, [])) > 1
    ]
    prediction_multiplicity = [
        {"predictionId": predictions[pi].id,
         "gtIds": [fields[gi].id for gi in prediction_candidates[pi]]}
        for pi in range(len(predictions)) if len(prediction_candidates.get(pi, [])) > 1
    ]
    return {
        "gtFieldsWithMultiplePredictions": len(gt_multiplicity),
        "predictionsMatchingMultipleFields": len(prediction_multiplicity),
        "gtMultiplicity": gt_multiplicity,
        "predictionMultiplicity": prediction_multiplicity,
    }


def _transition(fields: Sequence[GtField], predictions: Sequence[Suggestion],
                pairs: Sequence[tuple[int, int, float]],
                baseline: Sequence[Suggestion] | None) -> dict[str, Any]:
    if baseline is None:
        return {
            "status": "NOT_RUN", "missingInput": "--baseline",
            "baselinePredictions": None, "baselineMatched": None,
            "unmatched": {"count": None, "denominator": None},
            "universe": None, "fields": [], "cells": {},
        }
    baseline_pairs = match_pairs(fields, baseline)
    baseline_by_gt = {gi: pair for pair in baseline_pairs for gi in (pair[0],)}
    current_by_gt = {gi: pair for pair in pairs for gi in (pair[0],)}
    cells = {name: 0 for name in TRANSITION_CELLS}
    field_states: list[dict[str, Any]] = []
    for gi, field in enumerate(fields):
        def state(pair_by_gt: dict[int, tuple[int, int, float]],
                  prediction_list: Sequence[Suggestion]) -> str:
            pair = pair_by_gt.get(gi)
            if pair is None:
                return "missing"
            return "correct" if _is_fully_correct(field, prediction_list[pair[1]]) else "wrong"
        before = state(baseline_by_gt, baseline)
        after = state(current_by_gt, predictions)
        cells[f"{before}->{after}"] += 1
        field_states.append({"id": field.id, "pageIndex": field.page_index,
                             "before": before, "after": after})
    return {
        "status": "RUN", "missingInput": None,
        "baselinePredictions": len(baseline), "baselineMatched": len(baseline_pairs),
        "unmatched": {"count": len(baseline) - len(baseline_pairs),
                      "denominator": len(baseline)},
        "universe": len(fields), "fields": field_states, "cells": cells,
    }


def _align(left: Sequence[Any], right: Sequence[Any]) -> int:
    if not left:
        return len(right)
    if not right:
        return len(left)
    previous = list(range(len(right) + 1))
    for i, left_item in enumerate(left, start=1):
        current = [i] + [0] * len(right)
        for j, right_item in enumerate(right, start=1):
            cost = 0 if left_item == right_item else 1
            current[j] = min(previous[j] + 1, current[j - 1] + 1,
                             previous[j - 1] + cost)
        previous = current
    return previous[-1]


def words(text: str) -> list[str]:
    return [token for token in text.strip().split() if token]


def _shares_row(left: OcrLine | TextLine, right: OcrLine | TextLine) -> bool:
    overlap = min(left.box.y1, right.box.y1) - max(left.box.y, right.box.y)
    shorter = min(left.box.height, right.box.height)
    return shorter > 0 and overlap >= 0.5 * shorter


def _shares_column(left: OcrLine | TextLine, right: OcrLine | TextLine) -> bool:
    return min(left.box.x1, right.box.x1) - max(left.box.x, right.box.x) > 0


def ocr_metrics(text_lines: Sequence[TextLine], ocr_page_index: int | None,
                ocr_lines: Sequence[OcrLine]) -> dict[str, Any]:
    if not text_lines:
        return {"status": "NOT_RUN", "missingInput": "gt.textLines",
                "lines": {"gt": 0, "ocr": len(ocr_lines)},
                "cer": None, "wer": None, "pairing": None}
    if ocr_page_index is None or not ocr_lines:
        return {"status": "NOT_RUN", "missingInput": "run.ocrControl",
                "lines": {"gt": 0, "ocr": 0},
                "cer": None, "wer": None, "pairing": None}
    gt_lines = [line for line in text_lines if line.page_index == ocr_page_index]
    if not gt_lines:
        return {"status": "NOT_RUN",
                "missingInput": "gt.textLines for ocrControl.pageIndex",
                "lines": {"gt": 0, "ocr": len(ocr_lines)},
                "cer": None, "wer": None, "pairing": None}
    gt_count = len(gt_lines)
    ocr_count = len(ocr_lines)
    parent = list(range(gt_count + ocr_count))
    for oi, ocr_line in enumerate(ocr_lines):
        for gi, gt_line in enumerate(gt_lines):
            if _shares_row(ocr_line, gt_line) and _shares_column(ocr_line, gt_line):
                _union(parent, gi, gt_count + oi)
    gt_components: dict[int, list[int]] = {}
    for gi in range(gt_count):
        gt_components.setdefault(_find(parent, gi), []).append(gi)
    ocr_components: dict[int, list[int]] = {}
    for oi in range(ocr_count):
        ocr_components.setdefault(_find(parent, gt_count + oi), []).append(oi)

    gt_codepoints = sum(len(line.text) for line in gt_lines)
    gt_words = sum(len(words(line.text)) for line in gt_lines)
    cer_edits = 0
    wer_edits = 0
    for root, indexes in gt_components.items():
        matched = ocr_components.get(root, [])
        gt_text = " ".join(gt_lines[gi].text for gi in indexes)
        if not matched:
            cer_edits += len(gt_text)
            wer_edits += len(words(gt_text))
            continue
        ocr_text = " ".join(ocr_lines[oi].text for oi in matched)
        cer_edits += _align(list(gt_text), list(ocr_text))
        wer_edits += _align(words(gt_text), words(ocr_text))
    for root, indexes in ocr_components.items():
        if root in gt_components:
            continue
        for oi in indexes:
            cer_edits += len(ocr_lines[oi].text)
            wer_edits += len(words(ocr_lines[oi].text))

    matched_components = split_components = merged_components = mixed_components = 0
    gap_gt_lines = 0
    for root, indexes in gt_components.items():
        matched = ocr_components.get(root, [])
        gt_in = len(indexes)
        ocr_in = len(matched)
        if ocr_in == 0:
            gap_gt_lines += gt_in
        elif gt_in == 1 and ocr_in == 1:
            matched_components += 1
        elif gt_in == 1:
            split_components += 1
        elif ocr_in == 1:
            merged_components += 1
        else:
            mixed_components += 1
    extra_ocr_lines = sum(len(indexes) for root, indexes in ocr_components.items()
                          if root not in gt_components)
    return {
        "status": "RUN", "missingInput": None,
        "lines": {"gt": gt_count, "ocr": ocr_count},
        "cer": {"value": _round(cer_edits / max(1, gt_codepoints)),
                "edits": cer_edits, "denominator": max(1, gt_codepoints)},
        "wer": {"value": _round(wer_edits / max(1, gt_words)),
                "edits": wer_edits, "denominator": max(1, gt_words)},
        "pairing": {
            "gtLines": gt_count, "ocrLines": ocr_count,
            "matched": matched_components, "split": split_components,
            "merged": merged_components, "mixed": mixed_components,
            "gapGtLines": gap_gt_lines, "extraOcrLines": extra_ocr_lines,
        },
    }


def describe_gt(gt: FieldGroundTruth, adapted_from: str | None = None) -> dict[str, Any]:
    verified = sum(1 for field in gt.gt_fields if field.verification != "unverified")
    unverified = len(gt.gt_fields) - verified
    return {
        "schemaVersion": 1,
        "suiteId": gt.document.suite_id,
        "document": {
            "family": gt.document.family,
            "split": gt.document.split,
            "sourceSha256": gt.document.source_sha256,
            **({"note": gt.document_note} if gt.document_note else {}),
        },
        "provenance": {"kind": gt.provenance_kind,
                       **({"note": gt.note} if gt.note else {})},
        "pageCount": len(gt.document.pages),
        "fieldCount": len(gt.gt_fields),
        "labelRequiredCount": sum(1 for field in gt.gt_fields if field.label_required),
        "verification": {"verified": verified, "unverified": unverified},
        "adaptedFrom": adapted_from,
    }


def compute_metrics(gt: FieldGroundTruth, predictions: Sequence[Suggestion], *,
                    ocr_page_index: int | None = None,
                    ocr_lines: Sequence[OcrLine] = (),
                    baseline: Sequence[Suggestion] | None = None,
                    adapted_from: str | None = None) -> dict[str, Any]:
    fields = gt.gt_fields
    pairs = match_pairs(fields, predictions)
    pair_by_gt = {pair[0]: pair for pair in pairs}
    labels = _label_metrics(fields, predictions, pairs)
    type_agnostic = _detection(fields, predictions, pairs, same_type=False)
    same_type = _detection(fields, predictions, pairs, same_type=True)
    geometry = _geometry(fields, predictions, pairs)
    types = _types(fields, predictions, pairs)
    fully_correct = sum(
        1 for gi, field in enumerate(fields)
        if gi in pair_by_gt
        and _is_fully_correct(field, predictions[pair_by_gt[gi][1]])
    )
    missing = len(fields) - len(pairs)
    missing_label_required = sum(
        1 for gi, field in enumerate(fields)
        if field.label_required and gi not in pair_by_gt)
    false_predictions = len(predictions) - len(pairs)
    duplicates = _duplicates(fields, predictions)
    prediction_claims = sum(1 for prediction in predictions if claim(prediction) is not None)
    matched_claims = sum(1 for gi, pi, _ in pairs if claim(predictions[pi]) is not None)
    return {
        "metricsSchemaVersion": 1,
        "suiteId": gt.document.suite_id,
        "gt": describe_gt(gt, adapted_from),
        "predictions": {
            "count": len(predictions), "labeled": prediction_claims,
            "pages": len({prediction.page_index for prediction in predictions}),
        },
        "matching": {
            "iouThreshold": 0.5, "gtFields": len(fields),
            "predictions": len(predictions), "matchedPairs": len(pairs),
            "unmatchedGt": missing, "unmatchedPredictions": false_predictions,
            "duplicateAssociations": duplicates,
        },
        "labels": labels,
        "detection": {"iouThreshold": 0.5, "typeAgnostic": type_agnostic,
                      "sameType": same_type},
        "geometry": geometry,
        "types": types,
        "counts": {
            "gtFields": len(fields),
            "gtLabelRequired": sum(1 for field in fields if field.label_required),
            "gtMissing": rate(missing, len(fields)),
            "gtMissingLabelRequired": rate(
                missing_label_required,
                sum(1 for field in fields if field.label_required)),
            "falsePredictions": rate(false_predictions, len(predictions)),
            "ambiguousLabelClaims": rate(
                labels["ambiguousClaims"]["count"], matched_claims),
            "fullyCorrect": {"count": fully_correct, "denominator": len(fields),
                             "rate": rate(fully_correct, len(fields))},
        },
        "ocr": ocr_metrics(gt.text_lines, ocr_page_index, ocr_lines),
        "transition": _transition(fields, predictions, pairs, baseline),
    }
