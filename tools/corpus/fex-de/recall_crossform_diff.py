#!/usr/bin/env python3
"""Structural diff of two FEX-DE corpus runs (recall OFF vs ON).

This tool is evidence-only: it reads the retained per-form records of two
`tools/android/fex_corpus_drive.sh` evidence directories and compares the
suggestion inventories. It does not score against ground truth (the pilot
corpus has none) and it does not change product code.

What it checks, per form:

* append-only: every baseline suggestion is present with an identical page,
  exact rectangle, proposed type and label; no baseline suggestion disappears.
  Suggestion ids are assigned after the assembly sorts by geometry, so a new
  field above an original shifts every id below it; the tool matches by exact
  page+rectangle and reports the id shifts separately;
* additions: suggestions that exist only in the ON run, their page, type,
  label, geometry and per-page distribution;
* structural risk: unlabeled additions, additions that overlap an existing
  suggestion or another addition (IoU / containment), additions that contain a
  detected checkbox, very small or very tall bands;
* printed-text overlap (optional, needs `pdftotext` and the host PDFs): words
  of the PDF text layer inside the added band (a blank writing band should not
  cover printed text), and the nearest caption line above the band used to
  judge whether the suggestion label is local or borrowed;
* ground-truth metrics (optional `--gt-dir`): field precision/recall/F1, type
  and label accuracy for both runs, and a three-way classification of every
  addition: a new true field (matched GT field the OFF run missed), a duplicate
  of a GT field the OFF run already had, or a false addition.

Usage:
  python3 tools/corpus/fex-de/recall_crossform_diff.py \
    --baseline reports/fex-de/corpus/<off> \
    --candidate reports/fex-de/corpus/<on> \
    --corpus-root ../../corpus/fex-de \
    --output reports/fex-de/corpus/<diff>/crossform-diff.json
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

ID_PATTERN = re.compile(r"^s_p(\d+)_(\d+)$")
UNIT_TOKENS = {
    "€",
    "eur",
    "euro",
    "m²",
    "m2",
    "%",
    "uhr",
    "tag",
    "monat",
    "jahr",
}
EPS = 1e-6


def rect_of(suggestion: dict[str, Any]) -> dict[str, float]:
    rect = suggestion.get("rect") or {}
    return {
        "x": float(rect.get("x", 0.0)),
        "y": float(rect.get("y", 0.0)),
        "width": float(rect.get("width", 0.0)),
        "height": float(rect.get("height", 0.0)),
    }


def right(rect: dict[str, float]) -> float:
    return rect["x"] + rect["width"]


def bottom(rect: dict[str, float]) -> float:
    return rect["y"] + rect["height"]


def area(rect: dict[str, float]) -> float:
    return max(0.0, rect["width"]) * max(0.0, rect["height"])


def intersection(a: dict[str, float], b: dict[str, float]) -> float:
    width = min(right(a), right(b)) - max(a["x"], b["x"])
    height = min(bottom(a), bottom(b)) - max(a["y"], b["y"])
    if width <= 0 or height <= 0:
        return 0.0
    return width * height


def iou(a: dict[str, float], b: dict[str, float]) -> float:
    inter = intersection(a, b)
    union = area(a) + area(b) - inter
    return inter / union if union > 0 else 0.0


def containment(inner: dict[str, float], outer: dict[str, float]) -> float:
    inner_area = area(inner)
    return intersection(inner, outer) / inner_area if inner_area > 0 else 0.0


def load_form(evidence_dir: Path, form_id: str) -> dict[str, Any]:
    path = evidence_dir / "forms" / f"{form_id}.json"
    with path.open(encoding="utf-8") as handle:
        return json.load(handle)


def suggestion_map(record: dict[str, Any]) -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}
    for suggestion in record["content"]["suggestions"]:
        result[suggestion["id"]] = suggestion
    return result


def page_geometry(record: dict[str, Any]) -> dict[int, dict[str, float]]:
    geometry: dict[int, dict[str, float]] = {}
    for page in record["content"]["pages"]:
        media = page["geometry"]["mediaBox"]
        geometry[int(page["index"])] = {
            "width": float(media["width"]),
            "height": float(media["height"]),
            "rotation": float(page["geometry"].get("rotation", 0)),
        }
    return geometry


def normalize_text(value: str | None) -> str:
    if not value:
        return ""
    return " ".join(
        value.lower()
        .replace("ä", "ae")
        .replace("ö", "oe")
        .replace("ü", "ue")
        .replace("ß", "ss")
        .replace("–", "-")
        .split()
    )


def token_overlap(label: str, text: str) -> float:
    label_tokens = [token for token in re.split(r"[^a-z0-9]+", normalize_text(label)) if token]
    if not label_tokens:
        return 0.0
    text_norm = normalize_text(text)
    hits = sum(1 for token in label_tokens if token in text_norm)
    return hits / len(label_tokens)


def label_words(label: str | None) -> int:
    return len([word for word in re.split(r"\s+", (label or "").strip()) if word])


def _local_name(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def parse_bbox_xml(xml_text: str) -> list[dict[str, Any]]:
    # pdftotext -bbox-layout writes XHTML with a namespace; match by local name.
    # Scanned forms carry control characters in their text layer, which XML 1.0
    # forbids; replace them before parsing (word text only loses the control).
    xml_text = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f]", " ", xml_text)
    root = ET.fromstring(xml_text)
    pages: list[dict[str, Any]] = []
    for page in root.iter():
        if _local_name(page.tag) != "page":
            continue
        words = []
        for word in page.iter():
            if _local_name(word.tag) != "word":
                continue
            text = "".join(word.itertext()).strip()
            if not text:
                continue
            words.append(
                {
                    "text": text,
                    "x0": float(word.attrib["xMin"]),
                    "y0": float(word.attrib["yMin"]),
                    "x1": float(word.attrib["xMax"]),
                    "y1": float(word.attrib["yMax"]),
                }
            )
        pages.append(
            {
                "width": float(page.attrib.get("width", 0.0)),
                "height": float(page.attrib.get("height", 0.0)),
                "words": words,
            }
        )
    return pages


def pdf_text_pages(pdf: Path, page_count: int) -> list[dict[str, Any]] | None:
    """Extracts word boxes per page, in PDF points, or None if unavailable."""
    if not pdf.is_file():
        return None

    pages: list[dict[str, Any]] = []
    for page_index in range(page_count):
        completed = subprocess.run(
            [
                "pdftotext",
                "-bbox-layout",
                "-f",
                str(page_index + 1),
                "-l",
                str(page_index + 1),
                str(pdf),
                "-",
            ],
            capture_output=True,
            text=True,
        )
        if completed.returncode != 0:
            return None
        parsed = parse_bbox_xml(completed.stdout)
        if len(parsed) != 1:
            return None
        pages.append(parsed[0])
    return pages


def to_display(
    word: dict[str, Any], pdf_page: dict[str, Any], geometry: dict[str, float]
) -> dict[str, Any]:
    sx = geometry["width"] / pdf_page["width"] if pdf_page["width"] else 1.0
    sy = geometry["height"] / pdf_page["height"] if pdf_page["height"] else 1.0
    # pdftotext -bbox already emits page-display coordinates with a top-left
    # origin, the same frame as the run rectangles; only scale them.
    return {
        "text": word["text"],
        "x0": word["x0"] * sx,
        "x1": word["x1"] * sx,
        "y0": word["y0"] * sy,
        "y1": word["y1"] * sy,
    }


def words_inside(words: list[dict[str, Any]], band: dict[str, float]) -> list[str]:
    result = []
    inset_x = min(1.0, band["width"] / 8)
    inset_y = min(1.0, band["height"] / 8)
    inner = {
        "x": band["x"] + inset_x,
        "y": band["y"] + inset_y,
        "width": max(0.0, band["width"] - 2 * inset_x),
        "height": max(0.0, band["height"] - 2 * inset_y),
    }
    for word in words:
        wrect = {
            "x": word["x0"],
            "y": word["y0"],
            "width": word["x1"] - word["x0"],
            "height": word["y1"] - word["y0"],
        }
        if intersection(inner, wrect) > 0.35 * area(wrect):
            result.append(word["text"])
    return result


def caption_lines(
    words: list[dict[str, Any]], band: dict[str, float]
) -> list[dict[str, Any]]:
    """Text lines above or below the band that horizontally overlap it."""
    above = []
    below = []
    for word in words:
        overlap = min(right(band), word["x1"]) - max(band["x"], word["x0"])
        if overlap <= 2.0:
            continue
        # An in-cell caption may touch or slightly overlap the writing band.
        gap_above = band["y"] - word["y1"]
        if -4.0 <= gap_above <= 40.0:
            above.append((gap_above, word))
        gap_below = word["y0"] - bottom(band)
        if -4.0 <= gap_below <= 40.0:
            below.append((gap_below, word))

    lines: list[dict[str, Any]] = []
    for side, candidates in (("above", above), ("below", below)):
        candidates.sort(key=lambda item: (item[0], item[1]["x0"]))
        index = 0
        while index < len(candidates):
            gap, first = candidates[index]
            group = [first]
            index += 1
            while index < len(candidates):
                next_gap, word = candidates[index]
                if abs(next_gap - gap) > 3.0:
                    break
                group.append(word)
                index += 1
            group.sort(key=lambda word: word["x0"])
            lines.append(
                {
                    "side": side,
                    "gap": gap,
                    "text": " ".join(word["text"] for word in group),
                    "words": group,
                }
            )
    return lines


def nearest_caption(
    words: list[dict[str, Any]], band: dict[str, float]
) -> tuple[str, float, str] | None:
    lines = caption_lines(words, band)
    if not lines:
        return None
    nearest = min(lines, key=lambda line: line["gap"])
    return nearest["text"], nearest["gap"], nearest["side"]


def label_is_local(
    label: str, words: list[dict[str, Any]], band: dict[str, float]
) -> bool:
    """Whether the label text appears in a nearby caption line or word."""
    if not label.strip():
        return False
    for line in caption_lines(words, band):
        if token_overlap(label, line["text"]) >= 0.5:
            return True
    # Inline labels (left/right of the band) are single words in this text
    # layer; require vertical overlap so a distant row cannot lend its text.
    for word in words:
        vertical = min(bottom(band), word["y1"]) - max(band["y"], word["y0"])
        smaller = min(band["height"], word["y1"] - word["y0"])
        if smaller <= 0 or vertical / smaller < 0.5:
            continue
        horizontal_gap = max(
            word["x0"] - right(band), band["x"] - word["x1"], 0.0
        )
        if horizontal_gap > 60.0:
            continue
        if token_overlap(label, word["text"]) >= 0.5:
            return True
    return False


def structural_flags(
    addition: dict[str, Any],
    additions: list[dict[str, Any]],
    baseline: list[dict[str, Any]],
    words: list[dict[str, Any]] | None,
) -> dict[str, Any]:
    rect = rect_of(addition)
    flags: list[str] = []
    label = addition.get("labelText")
    label = label if isinstance(label, str) else ""

    duplicates = []
    for other in baseline:
        other_rect = rect_of(other)
        if other["id"] == addition["id"]:
            continue
        if other["pageIndex"] != addition["pageIndex"]:
            continue
        overlap = iou(rect, other_rect)
        nested = containment(rect, other_rect)
        if overlap >= 0.5 or nested >= 0.8:
            duplicates.append(
                {
                    "against": other["id"],
                    "iou": round(overlap, 4),
                    "containment": round(nested, 4),
                }
            )
    for other in additions:
        if other["id"] == addition["id"] or other["pageIndex"] != addition["pageIndex"]:
            continue
        other_rect = rect_of(other)
        overlap = iou(rect, other_rect)
        nested = containment(rect, other_rect)
        if overlap >= 0.5 or nested >= 0.8:
            duplicates.append(
                {
                    "against": other["id"],
                    "iou": round(overlap, 4),
                    "containment": round(nested, 4),
                }
            )
    if duplicates:
        flags.append("overlaps-existing")

    checkbox_overlap = []
    for other in baseline:
        if other.get("proposedType") != "checkbox":
            continue
        if other["pageIndex"] != addition["pageIndex"]:
            continue
        if containment(rect_of(other), rect) >= 0.8:
            checkbox_overlap.append(other["id"])
    if checkbox_overlap:
        flags.append("contains-checkbox")

    if not label.strip():
        flags.append("unlabeled")
    if rect["width"] <= 0 or rect["height"] <= 0:
        flags.append("empty-rect")
    if rect["height"] < 6:
        flags.append("tiny-height")
    if label_words(label) > 8:
        flags.append("long-label")

    inside: list[str] = []
    caption: str | None = None
    caption_gap: float | None = None
    caption_side: str | None = None
    label_overlap: float | None = None
    label_local: bool | None = None
    if words is not None:
        inside = words_inside(words, rect)
        significant = [
            word
            for word in inside
            if normalize_text(word) not in UNIT_TOKENS and len(word) > 1
        ]
        if significant:
            flags.append("printed-text-inside")
        nearest = nearest_caption(words, rect)
        if nearest is not None:
            caption, caption_gap, caption_side = nearest
            label_overlap = round(token_overlap(label, caption), 3)
        label_local = label_is_local(label, words, rect) if label else False
        if label and not label_local:
            flags.append("label-not-local")
    return {
        "flags": flags,
        "duplicates": duplicates,
        "checkboxContained": checkbox_overlap,
        "printedTextInside": inside,
        "nearestCaption": caption,
        "nearestCaptionGapPt": None if caption_gap is None else round(caption_gap, 2),
        "nearestCaptionSide": caption_side,
        "labelTokenOverlapWithCaption": label_overlap,
        "labelLocal": label_local,
    }


GT_TYPE_MAP = {
    "radio": "checkbox",
    "choice": "text",
}


def gt_rect(field: dict[str, Any]) -> dict[str, float]:
    rect = field["rect"]
    return {
        "x": float(rect["xPt"]),
        "y": float(rect["yPt"]),
        "width": float(rect["widthPt"]),
        "height": float(rect["heightPt"]),
    }


def gt_type(field: dict[str, Any]) -> str:
    field_type = str(field.get("type", "text"))
    return GT_TYPE_MAP.get(field_type, field_type)


def metric_label(value: str | None) -> str:
    normalized = " ".join(str(value or "").split()).lower()
    for source, target in (("ä", "ae"), ("ö", "oe"), ("ü", "ue"), ("ß", "ss")):
        normalized = normalized.replace(source, target)
    normalized = re.sub(r"[^0-9a-z]+", " ", normalized)
    return " ".join(normalized.split())


def match_pairs(
    gt_fields: list[dict[str, Any]], predictions: list[dict[str, Any]]
) -> list[dict[str, Any]]:
    """Greedy one-to-one IoU>=0.5 matching, highest IoU first."""
    candidates = []
    for gt_index, gt_field in enumerate(gt_fields):
        gt_box = gt_rect(gt_field)
        for pred_index, prediction in enumerate(predictions):
            if int(prediction["pageIndex"]) != int(gt_field["pageIndex"]):
                continue
            overlap = iou(gt_box, rect_of(prediction))
            if overlap >= 0.5:
                candidates.append((overlap, gt_index, pred_index))
    candidates.sort(key=lambda item: (-item[0], item[1], item[2]))
    used_gt: set[int] = set()
    used_pred: set[int] = set()
    pairs = []
    for overlap, gt_index, pred_index in candidates:
        if gt_index in used_gt or pred_index in used_pred:
            continue
        used_gt.add(gt_index)
        used_pred.add(pred_index)
        pairs.append({"gtIndex": gt_index, "predIndex": pred_index, "iou": overlap})
    return pairs


def score_predictions(
    gt_fields: list[dict[str, Any]], predictions: list[dict[str, Any]]
) -> dict[str, Any]:
    pairs = match_pairs(gt_fields, predictions)
    true_positive = len(pairs)
    false_positive = len(predictions) - true_positive
    false_negative = len(gt_fields) - true_positive
    precision = true_positive / (true_positive + false_positive) if true_positive + false_positive else 0.0
    recall = true_positive / (true_positive + false_negative) if true_positive + false_negative else 0.0
    f1 = 2 * precision * recall / (precision + recall) if precision + recall else 0.0
    type_correct = 0
    label_claims = 0
    label_correct = 0
    fully_correct = 0
    matched_label_required = 0
    matched_label_required_claim = 0
    for pair in pairs:
        gt_field = gt_fields[pair["gtIndex"]]
        prediction = predictions[pair["predIndex"]]
        type_ok = gt_type(gt_field) == prediction.get("proposedType")
        type_correct += 1 if type_ok else 0
        gt_label = str(gt_field.get("label") or "").strip()
        pred_label = str(prediction.get("labelText") or "").strip()
        label_ok = False
        if gt_label:
            label_claims += 1
            label_ok = metric_label(gt_label) == metric_label(pred_label)
            label_correct += 1 if label_ok else 0
        if bool(gt_field.get("labelRequired")):
            matched_label_required += 1
            matched_label_required_claim += 1 if pred_label else 0
        if type_ok and (not gt_label or label_ok):
            fully_correct += 1
    return {
        "gtFields": len(gt_fields),
        "predictions": len(predictions),
        "truePositive": true_positive,
        "falsePositive": false_positive,
        "falseNegative": false_negative,
        "precision": round(precision, 4),
        "recall": round(recall, 4),
        "f1": round(f1, 4),
        "typeAccuracy": round(type_correct / true_positive, 4) if true_positive else 0.0,
        "labelAccuracy": round(label_correct / label_claims, 4) if label_claims else 0.0,
        "labelClaims": label_claims,
        "labelCorrect": label_correct,
        "labelCoverage": round(
            matched_label_required_claim / matched_label_required, 4
        )
        if matched_label_required
        else 0.0,
        "matchedLabelRequired": matched_label_required,
        "fullyCorrect": fully_correct,
        "pairs": pairs,
    }


def assess_additions(
    gt_fields: list[dict[str, Any]],
    baseline: list[dict[str, Any]],
    candidate: list[dict[str, Any]],
    addition_ids: set[str],
) -> dict[str, Any]:
    candidate_pairs = match_pairs(gt_fields, candidate)
    baseline_gt = {pair["gtIndex"] for pair in match_pairs(gt_fields, baseline)}
    true_new = []
    duplicates = []
    false = []
    true_new_type_correct = 0
    true_new_label_correct = 0
    true_new_label_claims = 0
    for pair in candidate_pairs:
        suggestion = candidate[pair["predIndex"]]
        if suggestion["id"] not in addition_ids:
            continue
        gt_field = gt_fields[pair["gtIndex"]]
        row = {
            "id": suggestion["id"],
            "pageIndex": suggestion["pageIndex"],
            "proposedType": suggestion.get("proposedType"),
            "gtType": gt_type(gt_field),
            "labelText": suggestion.get("labelText"),
            "gtLabel": gt_field.get("label"),
            "iou": round(pair["iou"], 4),
        }
        if pair["gtIndex"] in baseline_gt:
            duplicates.append(row)
            continue
        true_new.append(row)
        if gt_type(gt_field) == suggestion.get("proposedType"):
            true_new_type_correct += 1
        gt_label = str(gt_field.get("label") or "").strip()
        if gt_label:
            true_new_label_claims += 1
            if metric_label(gt_label) == metric_label(str(suggestion.get("labelText") or "")):
                true_new_label_correct += 1
    matched_addition_ids = {
        candidate[pair["predIndex"]]["id"]
        for pair in candidate_pairs
        if candidate[pair["predIndex"]]["id"] in addition_ids
    }
    for addition in candidate:
        if addition["id"] in addition_ids and addition["id"] not in matched_addition_ids:
            false.append(
                {
                    "id": addition["id"],
                    "pageIndex": addition["pageIndex"],
                    "proposedType": addition.get("proposedType"),
                    "labelText": addition.get("labelText"),
                }
            )
    return {
        "trueNew": len(true_new),
        "duplicateOfBaselineGt": len(duplicates),
        "falseAddition": len(false),
        "trueNewTypeCorrect": true_new_type_correct,
        "trueNewLabelCorrect": true_new_label_correct,
        "trueNewLabelClaims": true_new_label_claims,
        "trueNewDetails": true_new,
        "duplicateDetails": duplicates,
        "falseDetails": false,
    }


def load_gt(gt_dir: Path | None, split: str, form_id: str) -> dict[str, Any] | None:
    if gt_dir is None:
        return None
    path = gt_dir / split / f"{form_id}.json"
    if not path.is_file():
        return None
    with path.open(encoding="utf-8") as handle:
        return json.load(handle)


def exact_key(suggestion: dict[str, Any]) -> tuple[int, float, float, float, float]:
    rect = rect_of(suggestion)
    return (
        int(suggestion["pageIndex"]),
        round(rect["x"], 3),
        round(rect["y"], 3),
        round(rect["width"], 3),
        round(rect["height"], 3),
    )


def match_exact(
    baseline: list[dict[str, Any]], candidate: list[dict[str, Any]]
) -> tuple[list[tuple[int, int]], list[int], list[int]]:
    """Pairs suggestions with an identical page and rectangle.

    Suggestion ids are assigned after the assembly sorts by page/geometry, so an
    addition above an original shifts every id below it. The frozen inventory is
    therefore matched by exact geometry, not by id; a new field is an unmatched
    candidate, and an original that changed type/label is still a change.
    """
    by_key: dict[tuple[int, float, float, float, float], list[int]] = {}
    for index, item in enumerate(candidate):
        by_key.setdefault(exact_key(item), []).append(index)
    used_candidate: set[int] = set()
    pairs: list[tuple[int, int]] = []
    matched_baseline: set[int] = set()
    for baseline_index, item in enumerate(baseline):
        for candidate_index in by_key.get(exact_key(item), []):
            if candidate_index in used_candidate:
                continue
            used_candidate.add(candidate_index)
            matched_baseline.add(baseline_index)
            pairs.append((baseline_index, candidate_index))
            break
    unmatched_candidate = [
        index for index in range(len(candidate)) if index not in used_candidate
    ]
    unmatched_baseline = [
        index for index in range(len(baseline)) if index not in matched_baseline
    ]
    return pairs, unmatched_baseline, unmatched_candidate


def compare_form(
    form: dict[str, Any],
    baseline_record: dict[str, Any],
    candidate_record: dict[str, Any],
    corpus_root: Path | None,
    ground_truth: dict[str, Any] | None = None,
) -> dict[str, Any]:
    baseline = baseline_record["content"]["suggestions"]
    candidate = candidate_record["content"]["suggestions"]
    pairs, unmatched_baseline, unmatched_candidate = match_exact(baseline, candidate)

    removed = [baseline[index]["id"] for index in unmatched_baseline]
    changed = []
    id_changes = []
    for baseline_index, candidate_index in pairs:
        before = baseline[baseline_index]
        after = candidate[candidate_index]
        differences = []
        if before.get("proposedType") != after.get("proposedType"):
            differences.append("proposedType")
        if (before.get("labelText") or None) != (after.get("labelText") or None):
            differences.append("labelText")
        if differences:
            changed.append(
                {
                    "id": before["id"],
                    "candidateId": after["id"],
                    "fields": differences,
                }
            )
        if before["id"] != after["id"]:
            id_changes.append({"baselineId": before["id"], "candidateId": after["id"]})

    additions = [candidate[index] for index in unmatched_candidate]
    geometry = page_geometry(candidate_record)
    form_id = form["id"]
    pdf_pages = None
    if corpus_root is not None:
        local = form.get("localPath") or form.get("sourcePath")
        if local:
            pdf_path = corpus_root / local
            pdf_pages = pdf_text_pages(pdf_path, int(form.get("pageCount", 0) or 0))

    addition_rows = []
    for addition in additions:
        page_index = int(addition["pageIndex"])
        words = None
        if pdf_pages is not None and page_index < len(pdf_pages):
            pdf_page = pdf_pages[page_index]
            geo = geometry.get(page_index)
            if geo is not None and geo["rotation"] == 0 and pdf_page["width"]:
                words = [to_display(word, pdf_page, geo) for word in pdf_page["words"]]
        flags = structural_flags(addition, additions, baseline, words)
        rect = rect_of(addition)
        addition_rows.append(
            {
                "id": addition["id"],
                "pageIndex": page_index,
                "rect": {key: round(value, 3) for key, value in rect.items()},
                "proposedType": addition.get("proposedType"),
                "labelText": addition.get("labelText"),
                "confidence": addition.get("confidence"),
                "cues": (addition.get("evidence") or {}).get("cues", []),
                **flags,
            }
        )

    page_counts: dict[str, dict[str, int]] = {}
    for page_index, geo in sorted(geometry.items()):
        page_counts[str(page_index)] = {
            "baseline": sum(1 for item in baseline if item["pageIndex"] == page_index),
            "candidate": sum(1 for item in candidate if item["pageIndex"] == page_index),
            "additions": sum(1 for item in additions if item["pageIndex"] == page_index),
        }

    type_counts: dict[str, int] = {}
    for addition in additions:
        field_type = str(addition.get("proposedType"))
        type_counts[field_type] = type_counts.get(field_type, 0) + 1

    flagged = [row for row in addition_rows if row["flags"]]
    gt_result = None
    if ground_truth is not None:
        gt_fields = list(ground_truth.get("fields", []))
        addition_ids = {item["id"] for item in additions}
        gt_result = {
            "fields": len(gt_fields),
            "baseline": _drop_pairs(score_predictions(gt_fields, baseline)),
            "candidate": _drop_pairs(score_predictions(gt_fields, candidate)),
            "additions": assess_additions(
                gt_fields, baseline, candidate, addition_ids
            ),
        }
    return {
        "id": form_id,
        "family": form.get("family"),
        "split": form.get("split"),
        "pageCount": int(form.get("pageCount", 0) or 0),
        "baselineSuggestions": len(baseline),
        "candidateSuggestions": len(candidate),
        "additions": len(additions),
        "removed": removed,
        "changed": changed,
        "idChanges": len(id_changes),
        "idChangeSamples": id_changes[:5],
        "labeledAdditions": sum(1 for item in additions if (item.get("labelText") or "").strip()),
        "additionTypeCounts": type_counts,
        "perPage": page_counts,
        "flaggedAdditions": flagged,
        "additionRows": addition_rows,
        "appendOnly": not removed and not changed,
        "pdfTextChecked": pdf_pages is not None,
        "groundTruth": gt_result,
    }


def _drop_pairs(score: dict[str, Any]) -> dict[str, Any]:
    return {key: value for key, value in score.items() if key != "pairs"}


def _sum_scores(scores: list[dict[str, Any]]) -> dict[str, Any]:
    true_positive = sum(score["truePositive"] for score in scores)
    false_positive = sum(score["falsePositive"] for score in scores)
    false_negative = sum(score["falseNegative"] for score in scores)
    precision = (
        true_positive / (true_positive + false_positive)
        if true_positive + false_positive
        else 0.0
    )
    recall = (
        true_positive / (true_positive + false_negative)
        if true_positive + false_negative
        else 0.0
    )
    label_claims = sum(score["labelClaims"] for score in scores)
    label_correct = sum(score["labelCorrect"] for score in scores)
    matched_label_required = sum(score["matchedLabelRequired"] for score in scores)
    return {
        "gtFields": sum(score["gtFields"] for score in scores),
        "predictions": sum(score["predictions"] for score in scores),
        "truePositive": true_positive,
        "falsePositive": false_positive,
        "falseNegative": false_negative,
        "precision": round(precision, 4),
        "recall": round(recall, 4),
        "f1": round(
            2 * precision * recall / (precision + recall)
            if precision + recall
            else 0.0,
            4,
        ),
        "typeAccuracy": round(
            sum(score["typeAccuracy"] * score["truePositive"] for score in scores)
            / true_positive,
            4,
        )
        if true_positive
        else 0.0,
        "labelAccuracy": round(label_correct / label_claims, 4) if label_claims else 0.0,
        "labelClaims": label_claims,
        "labelCorrect": label_correct,
        "matchedLabelRequired": matched_label_required,
        "fullyCorrect": sum(score["fullyCorrect"] for score in scores),
    }


def aggregate(forms: list[dict[str, Any]]) -> dict[str, Any]:
    def total(key: str) -> int:
        return sum(int(form[key]) for form in forms)

    families: dict[str, dict[str, int]] = {}
    for form in forms:
        family = str(form["family"])
        bucket = families.setdefault(
            family,
            {
                "forms": 0,
                "baselineSuggestions": 0,
                "candidateSuggestions": 0,
                "additions": 0,
                "labeledAdditions": 0,
                "flaggedAdditions": 0,
                "formsWithAdditions": 0,
            },
        )
        bucket["forms"] += 1
        bucket["baselineSuggestions"] += form["baselineSuggestions"]
        bucket["candidateSuggestions"] += form["candidateSuggestions"]
        bucket["additions"] += form["additions"]
        bucket["labeledAdditions"] += form["labeledAdditions"]
        bucket["flaggedAdditions"] += len(form["flaggedAdditions"])
        bucket["formsWithAdditions"] += 1 if form["additions"] else 0
    return {
        "forms": len(forms),
        "baselineSuggestions": total("baselineSuggestions"),
        "candidateSuggestions": total("candidateSuggestions"),
        "additions": total("additions"),
        "labeledAdditions": total("labeledAdditions"),
        "appendOnlyForms": sum(1 for form in forms if form["appendOnly"]),
        "formsWithAdditions": sum(1 for form in forms if form["additions"]),
        "flagCounts": _flag_counts(forms),
        "families": families,
    }


def _flag_counts(forms: list[dict[str, Any]]) -> dict[str, int]:
    counts: dict[str, int] = {}
    for form in forms:
        for row in form["flaggedAdditions"]:
            for flag in row["flags"]:
                counts[flag] = counts.get(flag, 0) + 1
    return dict(sorted(counts.items()))


def load_manifest(evidence_dir: Path) -> dict[str, Any]:
    with (evidence_dir / "staged-manifest.json").open(encoding="utf-8") as handle:
        return json.load(handle)


def run(args: argparse.Namespace) -> dict[str, Any]:
    baseline_dir = Path(args.baseline)
    candidate_dir = Path(args.candidate)
    baseline_manifest = load_manifest(baseline_dir)
    candidate_manifest = load_manifest(candidate_dir)
    baseline_ids = [form["id"] for form in baseline_manifest["forms"]]
    candidate_ids = [form["id"] for form in candidate_manifest["forms"]]
    if baseline_ids != candidate_ids:
        raise SystemExit("baseline and candidate staged different form sets/order")

    corpus_root = Path(args.corpus_root) if args.corpus_root else None
    gt_dir = Path(args.gt_dir) if args.gt_dir else None
    forms = []
    for form in candidate_manifest["forms"]:
        baseline_record = load_form(baseline_dir, form["id"])
        candidate_record = load_form(candidate_dir, form["id"])
        ground_truth = load_gt(gt_dir, form["split"], form["id"])
        forms.append(
            compare_form(
                form,
                baseline_record,
                candidate_record,
                corpus_root,
                ground_truth,
            )
        )
    reports = [form for form in forms if form["groundTruth"] is not None]
    gt_totals = None
    if reports:
        gt_totals = {
            "forms": [form["id"] for form in reports],
            "baseline": _sum_scores(
                [form["groundTruth"]["baseline"] for form in reports]
            ),
            "candidate": _sum_scores(
                [form["groundTruth"]["candidate"] for form in reports]
            ),
            "additions": {
                "trueNew": sum(
                    form["groundTruth"]["additions"]["trueNew"] for form in reports
                ),
                "duplicateOfBaselineGt": sum(
                    form["groundTruth"]["additions"]["duplicateOfBaselineGt"]
                    for form in reports
                ),
                "falseAddition": sum(
                    form["groundTruth"]["additions"]["falseAddition"]
                    for form in reports
                ),
                "trueNewTypeCorrect": sum(
                    form["groundTruth"]["additions"]["trueNewTypeCorrect"]
                    for form in reports
                ),
                "trueNewLabelCorrect": sum(
                    form["groundTruth"]["additions"]["trueNewLabelCorrect"]
                    for form in reports
                ),
                "trueNewLabelClaims": sum(
                    form["groundTruth"]["additions"]["trueNewLabelClaims"]
                    for form in reports
                ),
            },
        }
    return {
        "schemaVersion": 1,
        "kind": "fex-de-recall-crossform-diff",
        "task": "FEX-DE-CROSSFORM-RECALL",
        "baseline": str(baseline_dir),
        "candidate": str(candidate_dir),
        "totals": aggregate(forms),
        "groundTruthTotals": gt_totals,
        "forms": forms,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", required=True)
    parser.add_argument("--candidate", required=True)
    parser.add_argument("--corpus-root")
    parser.add_argument(
        "--gt-dir",
        help="optional field-GT artifact root (split/<form-id>.json)",
    )
    parser.add_argument("--output", required=True)
    args = parser.parse_args(argv)
    report = run(args)
    output = Path(args.output)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
    totals = report["totals"]
    print(
        "recall crossform diff: "
        f"forms={totals['forms']} baseline={totals['baselineSuggestions']} "
        f"candidate={totals['candidateSuggestions']} additions={totals['additions']} "
        f"labeled={totals['labeledAdditions']} appendOnly={totals['appendOnlyForms']} "
        f"flags={totals['flagCounts']}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
