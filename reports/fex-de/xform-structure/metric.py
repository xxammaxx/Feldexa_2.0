"""Official FEX-DE field-metric reproduction (host-only evidence tool).

Mirrors tools/metrics/field_metrics.dart: same-page IoU >= 0.5 greedy matching,
greedy order by IoU desc / GT order / prediction order, the official
whitespace + umlaut + non-alphanumeric label normalizer, and the metric
families used by this task. This file is evidence tooling, not product code.
"""
from __future__ import annotations

import re
import unicodedata

GT_TYPE = {"radio": "checkbox", "choice": "text"}


def ws(value: str) -> str:
    return re.sub(r"\s+", " ", value).strip()


def norm_label(value: str) -> str:
    text = ws(value).lower()
    text = (text.replace("ä", "ae").replace("ö", "oe")
                .replace("ü", "ue").replace("ß", "ss"))
    kept = []
    for char in text:
        category = unicodedata.category(char)
        kept.append(char if category[0] in ("L", "N") else " ")
    return re.sub(r"\s+", " ", "".join(kept)).strip()


def rect_of_gt(field: dict) -> tuple[float, float, float, float]:
    r = field["rect"]
    return (float(r["xPt"]), float(r["yPt"]),
            float(r["widthPt"]), float(r["heightPt"]))


def rect_of_pred(pred: dict) -> tuple[float, float, float, float]:
    r = pred["rect"]
    return (float(r["x"]), float(r["y"]),
            float(r["width"]), float(r["height"]))


def iou(a, b) -> float:
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    ix = max(0.0, min(ax + aw, bx + bw) - max(ax, bx))
    iy = max(0.0, min(ay + ah, by + bh) - max(ay, by))
    inter = ix * iy
    union = aw * ah + bw * bh - inter
    return inter / union if union > 0 else 0.0


def gt_fields(doc: dict) -> list[dict]:
    fields = []
    for field in doc["fields"]:
        fields.append({
            "id": field["id"],
            "pageIndex": field["pageIndex"],
            "rect": rect_of_gt(field),
            "type": GT_TYPE.get(field["type"], field["type"]),
            "label": ws(field["label"]) if field.get("label") else None,
            "labelRequired": bool(field.get("labelRequired")),
            "raw": field,
        })
    return fields


def pred_fields(record: dict) -> list[dict]:
    preds = []
    for suggestion in record["content"]["suggestions"]:
        label = suggestion.get("labelText")
        preds.append({
            "id": suggestion["id"],
            "pageIndex": suggestion["pageIndex"],
            "rect": rect_of_pred(suggestion),
            "type": suggestion.get("proposedType"),
            "label": ws(label) if label else None,
            "raw": suggestion,
        })
    return preds


def match(fields: list[dict], preds: list[dict]) -> list[tuple[int, int, float]]:
    candidates = []
    for gi, field in enumerate(fields):
        for pi, pred in enumerate(preds):
            if field["pageIndex"] != pred["pageIndex"]:
                continue
            value = iou(field["rect"], pred["rect"])
            if value >= 0.5:
                candidates.append((value, gi, pi))
    candidates.sort(key=lambda item: (-item[0], item[1], item[2]))
    used_gt, used_pred, pairs = set(), set(), []
    for value, gi, pi in candidates:
        if gi in used_gt or pi in used_pred:
            continue
        used_gt.add(gi)
        used_pred.add(pi)
        pairs.append((gi, pi, value))
    pairs.sort()
    return pairs


def score(fields: list[dict], preds: list[dict]) -> dict:
    pairs = match(fields, preds)
    accuracy = denominator = exact = normalized = verifiable = 0
    coverage = coverage_denominator = recall = label_required = 0
    claims = 0
    same_type = 0
    fully_correct = 0
    for pred in preds:
        if pred["label"]:
            claims += 1
    for field in fields:
        if field["labelRequired"]:
            label_required += 1
    for gi, pi, value in pairs:
        field, pred = fields[gi], preds[pi]
        claim, truth = pred["label"], field["label"]
        has_truth = bool(truth)
        correct = bool(claim and has_truth and
                       norm_label(claim) == norm_label(truth))
        if has_truth:
            denominator += 1
            accuracy += int(correct)
        if claim and has_truth:
            verifiable += 1
            exact += int(claim == truth)
            normalized += int(correct)
        if field["labelRequired"]:
            coverage += int(bool(claim))
            coverage_denominator += 1
            recall += int(correct)
        if field["type"] == pred["type"]:
            same_type += 1
            if (not field["labelRequired"]) or correct:
                fully_correct += 1
    matched = len(pairs)
    return {
        "gtFields": len(fields), "predictions": len(preds),
        "matched": matched, "unmatchedGt": len(fields) - matched,
        "falsePredictions": len(preds) - matched,
        "labelAccuracy": [accuracy, denominator],
        "coverage": [coverage, coverage_denominator],
        "endToEndRecall": [recall, label_required],
        "precision": [accuracy, claims],
        "exactMatch": [exact, verifiable],
        "normalizedMatch": [normalized, verifiable],
        "sameType": same_type, "fullyCorrect": fully_correct,
    }


def rate(pair) -> float:
    return pair[0] / pair[1] if pair[1] else 0.0


def aggregate(rows: list[dict]) -> dict:
    keys = ("gtFields", "predictions", "matched", "unmatchedGt",
            "falsePredictions", "sameType", "fullyCorrect")
    total = {key: 0 for key in keys}
    pairs = {name: [0, 0] for name in
             ("labelAccuracy", "coverage", "endToEndRecall", "precision",
              "exactMatch", "normalizedMatch")}
    for row in rows:
        for key in keys:
            total[key] += row[key]
        for name, (num, den) in pairs.items():
            row_num, row_den = row[name]
            pairs[name][0] += row_num
            pairs[name][1] += row_den
    total.update(pairs)
    total["detectionPrecision"] = [total["matched"], total["predictions"]]
    total["detectionRecall"] = [total["matched"], total["gtFields"]]
    total["detectionF1"] = (
        total["matched"], total["predictions"] + total["gtFields"] - total["matched"])
    total["sameTypePrecision"] = [total["sameType"], total["predictions"]]
    total["sameTypeRecall"] = [total["sameType"], total["gtFields"]]
    return total
