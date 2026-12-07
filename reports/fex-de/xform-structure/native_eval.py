"""Native / mask / merged inventory evaluation (evidence tool).

The native rectangles are the PDF's own AcroForm widget rectangles, extracted
from the document with qpdf (document-bound structure, not GT and not the text
layer). They are filtered by the general paper-field rules: pushbutton,
hidden annotation flag, calculation action and zero size are not paper fields.
"""
from __future__ import annotations

import argparse
import json
from collections import defaultdict
from pathlib import Path

import metric

GT_TYPE = {"radio": "checkbox", "choice": "text"}


def load_json(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def gt_documents(gt_root):
    documents = {}
    for split in ("development", "validation"):
        for path in sorted((Path(gt_root) / split).glob("*.json")):
            document = load_json(path)
            document["_split"] = split
            documents[document["form"]["id"]] = document
    return documents


def pred_fields(record):
    return metric.pred_fields(record)


def native_fields(entry):
    result = []
    for index, widget in enumerate(entry["rects"]):
        x, y, w, h = widget["rect"]
        if w < 0:
            x, w = x + w, -w
        if h < 0:
            y, h = y + h, -h
        result.append({
            "id": f"native-{index}",
            "pageIndex": widget["pageIndex"],
            "rect": (float(x), float(y), float(w), float(h)),
            "type": GT_TYPE.get(widget["type"], widget["type"]),
            "label": None,
        })
    return result


def merge(mask, native):
    result = list(mask)
    for item in native:
        if any(item["pageIndex"] == other["pageIndex"]
               and metric.iou(item["rect"], other["rect"]) >= 0.5
               for other in mask):
            continue
        result.append(item)
    return result


def detection(row):
    gt = row["gtFields"]; pred = row["predictions"]; tp = row["matched"]
    precision = tp / pred if pred else 0.0
    recall = tp / gt if gt else 0.0
    f1 = 2 * precision * recall / (precision + recall) if precision + recall else 0.0
    return {"precision": precision, "recall": recall, "f1": f1}


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--gt-root", required=True)
    parser.add_argument("--native", required=True)
    parser.add_argument("--dev-run", required=True)
    parser.add_argument("--validation-run", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args(argv)
    documents = gt_documents(args.gt_root)
    native = load_json(args.native)
    per_form = []
    for fid, doc in sorted(documents.items()):
        run = args.dev_run if doc["_split"] == "development" else args.validation_run
        record = load_json(Path(run) / "forms" / f"{fid}.json")
        mask = pred_fields(record)
        nat = native_fields(native[fid])
        merged = merge(mask, nat)
        truth = metric.gt_fields(doc)
        row = {"id": fid, "family": doc["form"]["family"],
               "split": doc["_split"], "scenarios": {}}
        for name, fields in (("mask", mask), ("native", nat), ("merged", merged)):
            scored = metric.score(truth, fields)
            scored["detection"] = detection(scored)
            row["scenarios"][name] = scored
        per_form.append(row)
    families = defaultdict(list)
    for row in per_form:
        families[row["family"]].append(row)
    output = {"forms": per_form, "families": {}, "total": {}}
    for family, rows in sorted(families.items()):
        output["families"][family] = {
            name: metric.aggregate([row["scenarios"][name] for row in rows])
            for name in ("mask", "native", "merged")}
        for name in ("mask", "native", "merged"):
            output["families"][family][name]["detection"] = detection(
                output["families"][family][name])
    for name in ("mask", "native", "merged"):
        output["total"][name] = metric.aggregate(
            [row["scenarios"][name] for row in per_form])
        output["total"][name]["detection"] = detection(output["total"][name])
    Path(args.out).write_text(json.dumps(output, indent=1, sort_keys=True) + "\n",
                              encoding="utf-8")
    print(f"forms={len(per_form)} wrote {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
