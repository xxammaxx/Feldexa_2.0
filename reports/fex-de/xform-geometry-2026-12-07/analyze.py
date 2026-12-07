#!/usr/bin/env python3
"""Cross-form geometry diagnosis for the FEX-DE corpus.

Scores the retained production prediction records against the frozen 38-form
cross-form ground truth with the official field metric (same page, IoU >= 0.5,
greedy by IoU) and classifies every unmatched GT field, every false prediction
and every matched boundary. It also measures the post-OCR recall reconstruction
(recall-off vs recall-on) and a small set of general, prediction-only geometry
prototypes.

The script never feeds ground truth into recognition. GT is read only after the
prediction set is fixed. No product code, scorer or threshold is changed.

Usage (from the repo root):
  python3 reports/fex-de/xform-geometry-2026-12-07/analyze.py \
    --gt-root /path/to/crossform-gt-2026-12-07 \
    --dev-run reports/fex-de/corpus/run-20261206-crossform-fix-on \
    --dev-off-run reports/fex-de/corpus/run-20261206-crossform-fix-off \
    --validation-run reports/fex-de/corpus/run-20261207-crossform-gt-validation \
    --out reports/fex-de/xform-geometry-2026-12-07/diagnosis.json
"""
from __future__ import annotations

import argparse
import collections
import glob
import json
import math
import os
import statistics
from pathlib import Path

FAMILIES = ("wohngeld", "buergergeld", "bafoeg", "rente", "justiz")
TYPE_NORMALIZE = {"radio": "checkbox", "choice": "text"}


def area(box):
    return box[2] * box[3]


def inter_area(a, b):
    x0 = max(a[0], b[0])
    y0 = max(a[1], b[1])
    x1 = min(a[0] + a[2], b[0] + b[2])
    y1 = min(a[1] + a[3], b[1] + b[3])
    return max(0.0, x1 - x0) * max(0.0, y1 - y0)


def iou(a, b):
    inter = inter_area(a, b)
    if inter <= 0:
        return 0.0
    union = area(a) + area(b) - inter
    return inter / union if union > 0 else 0.0


def center(box):
    return box[0] + box[2] / 2, box[1] + box[3] / 2


def family_of(form):
    for prefix in ("bafoeg", "buergergeld", "wohngeld", "rente", "justiz"):
        if form.startswith(prefix):
            return prefix
    return "?"


def prf(tp, fp, fn):
    precision = tp / (tp + fp) if tp + fp else 0.0
    recall = tp / (tp + fn) if tp + fn else 0.0
    f1 = 2 * precision * recall / (precision + recall) if precision + recall else 0.0
    return precision, recall, f1


def rate(numerator, denominator):
    return {"numerator": numerator, "denominator": denominator,
            "value": numerator / denominator if denominator else 0.0}


def match(fields, preds, threshold=0.5):
    candidates = []
    for gi, field in enumerate(fields):
        for pi, pred in enumerate(preds):
            if field["page"] != pred["page"]:
                continue
            value = iou(field["box"], pred["box"])
            if value >= threshold:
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


def gt_fields(document):
    fields = []
    for field in document["fields"]:
        rect = field["rect"]
        fields.append(dict(
            id=field["id"],
            page=field["pageIndex"],
            box=(rect["xPt"], rect["yPt"], rect["widthPt"], rect["heightPt"]),
            type=TYPE_NORMALIZE.get(field["type"], field["type"]),
            orig_type=field["type"],
            label=field.get("label"),
            vector=field.get("vectorEvidence") or {},
            labels=field.get("labels", []),
            source=field.get("source") or {},
        ))
    return fields


def prediction_records(run_dir, form):
    record = json.loads(Path(run_dir, "forms", form + ".json").read_text(encoding="utf-8"))
    preds = []
    for pred in record["content"]["suggestions"]:
        rect = pred["rect"]
        preds.append(dict(
            id=pred["id"],
            page=pred["pageIndex"],
            box=(rect["x"], rect["y"], rect["width"], rect["height"]),
            type=pred["proposedType"],
            label=pred.get("labelText"),
            confidence=pred.get("confidence"),
            cues=tuple(pred.get("evidence", {}).get("cues", [])),
        ))
    return record, preds


def load_dataset(gt_root, dev_run, validation_run, splits=("development", "validation")):
    data = {}
    for split, directory, run in (
        ("development", "development", dev_run),
        ("validation", "validation", validation_run),
    ):
        if split not in splits:
            continue
        for path in sorted(glob.glob(str(Path(gt_root, directory, "*.json")))):
            form = os.path.basename(path)[:-5]
            gt = json.loads(Path(path).read_text(encoding="utf-8"))
            fields = gt_fields(gt)
            record, preds = prediction_records(run, form)
            data[form] = dict(
                form=form, split=split, family=family_of(form), gt=gt,
                fields=fields, preds=preds, pairs=match(fields, preds),
                run=str(run), page_count=len(gt["pages"]),
            )
    return data


def row_mates(data, field, matched_gt):
    y = field["box"][1] + field["box"][3] / 2
    rows = []
    for gi, other in enumerate(data["fields"]):
        if other is field or other["page"] != field["page"]:
            continue
        if abs((other["box"][1] + other["box"][3] / 2) - y) <= 2.0:
            rows.append(gi)
    return len(rows), sum(1 for gi in rows if gi in matched_gt)


def embedded_caption(gt_field):
    vector = gt_field.get("vectorEvidence") or {}
    rect = vector.get("rect")
    if not rect:
        return False
    cell = (rect["xPt"], rect["yPt"], rect["widthPt"], rect["heightPt"])
    for label in gt_field.get("labels", []):
        label_rect = label.get("rect") or {}
        if "xPt" not in label_rect:
            continue
        box = (label_rect["xPt"], label_rect["yPt"],
               label_rect["widthPt"], label_rect["heightPt"])
        if area(box) and inter_area(box, cell) / area(box) >= 0.8:
            return True
    return False


def label_rects(gt_field):
    out = []
    for label in gt_field.get("labels", []):
        rect = label.get("rect") or {}
        if "xPt" in rect:
            out.append((rect["xPt"], rect["yPt"], rect["widthPt"], rect["heightPt"]))
    return out


def missing_taxonomy(data):
    rows = []
    for form, item in data.items():
        matched_gt = {gi for gi, _, _ in item["pairs"]}
        matched_pred_ids = {item["preds"][pi]["id"] for _, pi, _ in item["pairs"]}
        for gi, field in enumerate(item["fields"]):
            if gi in matched_gt:
                continue
            overlaps = []
            for pred in item["preds"]:
                if pred["page"] != field["page"]:
                    continue
                v = iou(field["box"], pred["box"])
                coverage = inter_area(field["box"], pred["box"]) / area(field["box"])
                if v > 0 or coverage > 0:
                    overlaps.append((v, coverage, pred))
            best_iou = max((entry[0] for entry in overlaps), default=0.0)
            union_coverage = 0.0
            if overlaps:
                x, y, w, h = field["box"]
                n = 24
                cells = 0
                for i in range(n):
                    px = x + (i + 0.5) * w / n
                    for j in range(n):
                        py = y + (j + 0.5) * h / n
                        if any(pred["box"][0] <= px <= pred["box"][0] + pred["box"][2]
                               and pred["box"][1] <= py <= pred["box"][1] + pred["box"][3]
                               for _, _, pred in overlaps):
                            cells += 1
                union_coverage = cells / (n * n)
            fragment_count = sum(1 for v, coverage, _ in overlaps
                                 if v >= 0.08 or coverage >= 0.15)
            swallowed = any(pred["id"] in matched_pred_ids and coverage >= 0.30
                            for _, coverage, pred in overlaps)
            best = max(overlaps, key=lambda entry: entry[0]) if overlaps else None
            best_coverage = best[1] if best else 0.0
            best_spill = (1 - best[1] * area(field["box"]) / area(best[2]["box"])
                          if best and area(best[2]["box"]) else 1.0)
            if swallowed:
                category = "merged_into_matched_prediction"
            elif best_iou >= 0.5:
                category = "matched"  # unreachable; a guard against ragged input
            elif best_iou >= 0.3:
                if best_coverage < 0.8 and best_spill < 0.15:
                    category = "inner_box_too_small"
                elif best_coverage >= 0.9 and best_spill >= 0.2:
                    category = "prediction_superset_label"
                else:
                    category = "shifted_boundary"
            elif fragment_count >= 2 and union_coverage >= 0.6:
                category = "fragmented_across_predictions"
            elif best_iou >= 0.1:
                category = "partial_overlap"
            else:
                category = "no_candidate_near"
            mates, matched_mates = row_mates(item, field, matched_gt)
            rows.append(dict(
                form=form, family=item["family"], gt_id=field["id"],
                page=field["page"], type=field["type"], orig_type=field["orig_type"],
                vector=(field.get("vector") or {}).get("kind"),
                best_iou=best_iou, union_coverage=union_coverage,
                fragment_count=fragment_count, category=category,
                row_mates=mates, matched_row_mates=matched_mates,
                embedded_caption=embedded_caption(item["gt"]["fields"][gi]),
                width=field["box"][2], height=field["box"][3],
            ))
    return rows


def false_taxonomy(data):
    rows = []
    for form, item in data.items():
        matched_pred = {pi for _, pi, _ in item["pairs"]}
        matched_gt = {gi for gi, _, _ in item["pairs"]}
        for pi, pred in enumerate(item["preds"]):
            if pi in matched_pred:
                continue
            best_iou = 0.0
            inside_gt = False
            overlap_matched = 0.0
            for gi, field in enumerate(item["fields"]):
                if field["page"] != pred["page"]:
                    continue
                v = iou(field["box"], pred["box"])
                best_iou = max(best_iou, v)
                coverage = inter_area(pred["box"], field["box"]) / area(pred["box"])
                if coverage >= 0.8:
                    inside_gt = True
                if gi in matched_gt:
                    overlap_matched = max(overlap_matched, coverage)
            label_coverage = 0.0
            for gi, field in enumerate(item["fields"]):
                if field["page"] != pred["page"]:
                    continue
                for label_box in label_rects(item["gt"]["fields"][gi]):
                    label_coverage = max(
                        label_coverage,
                        inter_area(pred["box"], label_box) / area(pred["box"]),
                    )
            duplicates = sum(
                1 for q in item["preds"]
                if q is not pred and q["page"] == pred["page"]
                and iou(pred["box"], q["box"]) >= 0.5
            )
            if duplicates:
                category = "duplicate_prediction"
            elif best_iou >= 0.3:
                category = "near_miss_boundary"
            elif inside_gt:
                category = "extra_fragment_inside_gt"
            elif label_coverage >= 0.5:
                category = "printed_label_graphic"
            elif overlap_matched >= 0.5:
                category = "fragment_of_matched_gt"
            elif best_iou >= 0.1:
                category = "partial_gt_overlap"
            else:
                category = "isolated_false"
            rows.append(dict(
                form=form, family=item["family"], pred_id=pred["id"],
                page=pred["page"], type=pred["type"], category=category,
                best_iou=best_iou, label_coverage=label_coverage,
                cues=pred["cues"], label=pred["label"],
                width=pred["box"][2], height=pred["box"][3],
            ))
    return rows


def boundary_rows(data):
    rows = []
    for form, item in data.items():
        for gi, pi, value in item["pairs"]:
            field, pred = item["fields"][gi], item["preds"][pi]
            coverage = inter_area(field["box"], pred["box"]) / area(field["box"])
            spill = 1 - inter_area(field["box"], pred["box"]) / area(pred["box"])
            rows.append(dict(
                form=form, family=item["family"], type=field["type"],
                iou=value, coverage=coverage, spill=spill,
                width_ratio=pred["box"][2] / field["box"][2],
                height_ratio=pred["box"][3] / field["box"][3],
            ))
    return rows


def summarize_counters(counter):
    return {str(key): value for key, value in sorted(counter.items(), key=lambda item: str(item[0]))}


def family_counts(data, rows, key):
    out = {family: collections.Counter() for family in FAMILIES}
    for row in rows:
        out[row["family"]][row[key]] += 1
    return {family: summarize_counters(counter) for family, counter in out.items()}


def metrics_for(data):
    result = {}
    total = collections.Counter()
    for form, item in data.items():
        tp = len(item["pairs"])
        fp = len(item["preds"]) - tp
        fn = len(item["fields"]) - tp
        same_tp = sum(1 for gi, pi, _ in item["pairs"]
                      if item["fields"][gi]["type"] == item["preds"][pi]["type"])
        entry = result.setdefault(item["family"], collections.Counter())
        entry.update(gt=len(item["fields"]), pred=len(item["preds"]),
                     tp=tp, same_tp=same_tp)
        total.update(gt=len(item["fields"]), pred=len(item["preds"]),
                     tp=tp, same_tp=same_tp)
    output = {}
    for family, counter in list(result.items()) + [("ALL", total)]:
        precision, recall, f1 = prf(counter["tp"], counter["pred"] - counter["tp"],
                                    counter["gt"] - counter["tp"])
        same_precision, same_recall, same_f1 = prf(
            counter["same_tp"], counter["pred"] - counter["same_tp"],
            counter["gt"] - counter["same_tp"],
        )
        output[family] = dict(
            forms=sum(1 for item in data.values() if family == "ALL" or item["family"] == family),
            gtFields=counter["gt"], predictions=counter["pred"],
            truePositive=counter["tp"],
            falsePositive=counter["pred"] - counter["tp"],
            falseNegative=counter["gt"] - counter["tp"],
            precision=precision, recall=recall, f1=f1,
            sameTypeTruePositive=counter["same_tp"],
            sameTypePrecision=same_precision, sameTypeRecall=same_recall,
            sameTypeF1=same_f1,
        )
    return output


# ---------------------------------------------------------------------------
# General, prediction-only prototypes.
# ---------------------------------------------------------------------------

def transform(pred, scale_checkbox=1.0, split_gated=False, split_fraction=0.25,
              drop_signature=False, filter_text_label=False):
    """Return the replacement list for one prediction (empty means drop)."""
    box = pred["box"]
    label = (pred["label"] or "")
    cues = pred["cues"]
    if drop_signature and pred["type"] == "signature":
        return []
    if (split_gated and pred["type"] in ("text", "multiline", "date")
            and box[2] >= 240 and box[3] <= 30
            and "datum" in label.lower() and "unterschrift" in label.lower()):
        x = box[0] + box[2] * split_fraction
        left = dict(pred, box=(box[0], box[1], x - box[0], box[3]),
                    id=pred["id"] + "_L", type="text")
        right = dict(pred, box=(x, box[1], box[0] + box[2] - x, box[3]),
                     id=pred["id"] + "_R", type="text")
        return [left, right]
    if pred["type"] == "checkbox" and scale_checkbox != 1.0:
        width, height = box[2] * scale_checkbox, box[3] * scale_checkbox
        return [dict(pred, box=(box[0] - (width - box[2]) / 2,
                                box[1] - (height - box[3]) / 2,
                                width, height))]
    if (filter_text_label and pred["type"] != "checkbox"
            and box[3] <= 13.5 and len(label) >= 30
            and "ocr_alignment_right" in cues):
        return []
    return [pred]


def apply_transform(data, **kwargs):
    transformed = {}
    for form, item in data.items():
        preds = []
        for pred in item["preds"]:
            preds.extend(transform(pred, **kwargs))
        transformed[form] = dict(item, preds=preds, pairs=match(item["fields"], preds))
    return transformed


def artifact_rows(data, rows, key):
    buckets = collections.Counter()
    for row in rows:
        buckets[(row["family"], row[key])] += 1
    return {family: {str(k): v for k, v in sorted(buckets.items()) if k[0] == family}
            for family in FAMILIES}


def reconstruction_effect(gt_root, dev_on, dev_off):
    """Additions are on-predictions with no same-page off-prediction at IoU>=0.99."""
    on = load_dataset(gt_root, dev_on, dev_on, splits=("development",))
    off = load_dataset(gt_root, dev_off, dev_off, splits=("development",))
    output = {"off": metrics_for(off), "on": metrics_for(on), "forms": {}}
    total = collections.Counter()
    for form in sorted(off):
        off_item, on_item = off[form], on[form]
        off_matched = {gi for gi, _, _ in off_item["pairs"]}
        on_matched = {gi for gi, _, _ in on_item["pairs"]}
        additions = []
        for pred in on_item["preds"]:
            if any(q["page"] == pred["page"] and iou(pred["box"], q["box"]) >= 0.99
                   for q in off_item["preds"]):
                continue
            additions.append(pred)
        classified = []
        for pred in additions:
            hits = []
            for gi, field in enumerate(on_item["fields"]):
                if field["page"] != pred["page"]:
                    continue
                v = iou(field["box"], pred["box"])
                coverage = inter_area(field["box"], pred["box"]) / area(field["box"])
                if v >= 0.2 or coverage >= 0.2:
                    hits.append((v, coverage, gi, field))
            hits.sort(reverse=True)
            best = hits[0] if hits else None
            if best and best[0] >= 0.5:
                kind = "duplicate_of_baseline_gt" if best[2] in off_matched else "true_new"
            else:
                kind = "false_addition"
            classified.append(dict(id=pred["id"], type=pred["type"],
                                   kind=kind,
                                   best_iou=best[0] if best else 0.0,
                                   best_gt=best[3]["id"] if best else None,
                                   second_gt_iou=sum(1 for entry in hits
                                                     if entry[0] >= 0.5) - (1 if best and best[0] >= 0.5 else 0)))
        lost = sorted(off_matched - on_matched)
        output["forms"][form] = dict(
            family=on_item["family"],
            additions=len(additions),
            trueNew=sum(1 for item in classified if item["kind"] == "true_new"),
            falseAdditions=sum(1 for item in classified if item["kind"] == "false_addition"),
            duplicateOfBaselineGt=sum(1 for item in classified if item["kind"] == "duplicate_of_baseline_gt"),
            lostFields=len(lost),
            additionRows=classified,
        )
        total.update(additions=len(additions),
                     trueNew=sum(1 for item in classified if item["kind"] == "true_new"),
                     falseAdditions=sum(1 for item in classified if item["kind"] == "false_addition"),
                     duplicateOfBaselineGt=sum(1 for item in classified if item["kind"] == "duplicate_of_baseline_gt"),
                     lostFields=len(lost))
    output["totals"] = dict(total)
    output["byFamily"] = {}
    for family in ("bafoeg", "buergergeld"):
        by = [row for row in output["forms"].values() if row["family"] == family]
        output["byFamily"][family] = {
            key: sum(row[key] for row in by)
            for key in ("additions", "trueNew", "falseAdditions",
                        "duplicateOfBaselineGt", "lostFields")
        }
    return output


def prototype_report(data):
    variants = {
        "base": dict(),
        "checkbox_min_side_6": dict(),  # handled separately below
        "checkbox_scale_1_2": dict(scale_checkbox=1.2),
        "gated_band_split_0_25": dict(split_gated=True),
        "mask_improved": dict(scale_checkbox=1.2, split_gated=True,
                              drop_signature=True, filter_text_label=True),
        "rejected_tall_text_trim": dict(),  # handled separately below
    }
    output = {}
    for name, kwargs in variants.items():
        if name == "checkbox_min_side_6":
            transformed = {}
            for form, item in data.items():
                preds = []
                for pred in item["preds"]:
                    box = pred["box"]
                    if pred["type"] == "checkbox":
                        width, height = max(box[2], 6.0), max(box[3], 6.0)
                        preds.append(dict(pred, box=(box[0] - (width - box[2]) / 2,
                                                     box[1] - (height - box[3]) / 2,
                                                     width, height)))
                    else:
                        preds.append(pred)
                transformed[form] = dict(item, preds=preds,
                                         pairs=match(item["fields"], preds))
            output[name] = metrics_for(transformed)
        elif name == "rejected_tall_text_trim":
            transformed = {}
            for form, item in data.items():
                preds = []
                for pred in item["preds"]:
                    box = pred["box"]
                    if pred["type"] == "text" and box[3] > 34:
                        preds.append(dict(pred, box=(box[0], box[1] + box[3] - 22,
                                                     box[2], 22)))
                    else:
                        preds.append(pred)
                transformed[form] = dict(item, preds=preds,
                                         pairs=match(item["fields"], preds))
            output[name] = metrics_for(transformed)
        else:
            output[name] = metrics_for(apply_transform(data, **kwargs))
    return output


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gt-root", required=True)
    parser.add_argument("--dev-run", required=True)
    parser.add_argument("--dev-off-run", required=True)
    parser.add_argument("--validation-run", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args()

    data = load_dataset(args.gt_root, args.dev_run, args.validation_run)
    missing = missing_taxonomy(data)
    false = false_taxonomy(data)
    boundaries = boundary_rows(data)

    # Boundary aggregates.
    boundary_summary = {}
    for family in FAMILIES:
        rows = [row for row in boundaries if row["family"] == family]
        boundary_summary[family] = dict(
            matched=len(rows),
            iouMedian=statistics.median(row["iou"] for row in rows) if rows else 0.0,
            iouMean=statistics.mean(row["iou"] for row in rows) if rows else 0.0,
            iouBelow06=sum(1 for row in rows if row["iou"] < 0.6),
            coverageBelow08=sum(1 for row in rows if row["coverage"] < 0.8),
            spillAbove02=sum(1 for row in rows if row["spill"] > 0.2),
            widthRatioMedian=statistics.median(row["width_ratio"] for row in rows) if rows else 0.0,
            heightRatioMedian=statistics.median(row["height_ratio"] for row in rows) if rows else 0.0,
        )
    boundary_by_type = {}
    for type_name in ("text", "checkbox", "multiline"):
        rows = [row for row in boundaries if row["type"] == type_name]
        boundary_by_type[type_name] = dict(
            matched=len(rows),
            coverageBelow08=sum(1 for row in rows if row["coverage"] < 0.8),
            spillAbove02=sum(1 for row in rows if row["spill"] > 0.2),
            iouMedian=statistics.median(row["iou"] for row in rows) if rows else 0.0,
        )

    # Missing-rate causes by structural evidence.
    cause_buckets = collections.defaultdict(lambda: [0, 0])
    for form, item in data.items():
        matched_gt = {gi for gi, _, _ in item["pairs"]}
        for gi, field in enumerate(item["fields"]):
            vector = field.get("vector") or {}
            kind, vector_iou = vector.get("kind"), vector.get("iou")
            if kind in ("stroke-rect", "fill-rect"):
                bucket = "strong_vector_iou_ge_0_8" if vector_iou is not None and vector_iou >= 0.8 else "weak_vector_iou_lt_0_8"
            else:
                bucket = "no_vector_or_writing_line"
            cause_buckets[(item["family"], kind or "none")][1] += 1
            cause_buckets[(item["family"], bucket)][1] += 1
            if gi not in matched_gt:
                cause_buckets[(item["family"], kind or "none")][0] += 1
                cause_buckets[(item["family"], bucket)][0] += 1

    cause_output = {}
    for (family, key), (missing_count, total) in sorted(cause_buckets.items()):
        cause_output.setdefault(family, {})[key] = dict(
            missing=missing_count, total=total,
            rate=missing_count / total if total else 0.0,
        )

    embedded = collections.defaultdict(lambda: [0, 0])
    for form, item in data.items():
        matched_gt = {gi for gi, _, _ in item["pairs"]}
        for gi, field in enumerate(item["fields"]):
            flag = embedded_caption(item["gt"]["fields"][gi])
            embedded[(item["family"], flag)][1] += 1
            if gi not in matched_gt:
                embedded[(item["family"], flag)][0] += 1
    embedded_output = {
        family: {str(flag): dict(missing=embedded[(family, flag)][0],
                                 total=embedded[(family, flag)][1],
                                 rate=(embedded[(family, flag)][0] / embedded[(family, flag)][1]
                                       if embedded[(family, flag)][1] else 0.0))
                 for flag in (False, True)}
        for family in FAMILIES
    }

    # Reconstruction effect.
    reconstruction = reconstruction_effect(args.gt_root, args.dev_run, args.dev_off_run)

    output = dict(
        schemaVersion=1,
        kind="fex-de-crossform-geometry-diagnosis",
        task="xform-geometry",
        metricDefinition=("tools/metrics/field_metrics.dart: same page, IoU >= 0.5, "
                          "greedy by IoU; official label normalizer where labels are used"),
        inputs=dict(gtRoot=str(args.gt_root), devRun=str(args.dev_run),
                    devOffRun=str(args.dev_off_run),
                    validationRun=str(args.validation_run)),
        forms=len(data), pages=sum(item["page_count"] for item in data.values()),
        families={family: sum(1 for item in data.values() if item["family"] == family)
                  for family in FAMILIES},
        baseline=metrics_for(data),
        missing=dict(total=len(missing), byFamily=family_counts(data, missing, "category"),
                     byType=family_counts(data, missing, "type"),
                     byVector=family_counts(data, missing, "vector")),
        falsePredictions=dict(total=len(false), byFamily=family_counts(data, false, "category"),
                              byType=family_counts(data, false, "type")),
        boundaries=dict(summary=boundary_summary, byType=boundary_by_type),
        causes=dict(structural=cause_output, embeddedCaption=embedded_output),
        reconstruction=reconstruction,
        prototypes=prototype_report(data),
    )
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    Path(args.out).write_text(json.dumps(output, ensure_ascii=False, indent=1, sort_keys=True) + "\n",
                              encoding="utf-8")
    print(f"wrote {args.out}: forms={output['forms']} gt={output['baseline']['ALL']['gtFields']} "
          f"pred={output['baseline']['ALL']['predictions']} "
          f"matched={output['baseline']['ALL']['truePositive']}")


if __name__ == "__main__":
    main()
